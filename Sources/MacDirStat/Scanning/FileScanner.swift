import Foundation
import os

enum ScanEvent: Sendable {
    case progress(fileCount: Int, byteCount: Int64, currentPath: String)
    case completed(root: FileNode)
    case error(String)
}

struct FileScanner: Sendable {
    let rootPath: String
    var maximumConcurrentDirectories: Int = max(8, ProcessInfo.processInfo.activeProcessorCount)
    var enumerationMode: DirectoryEnumerationMode = .automatic

    func scan() -> AsyncStream<ScanEvent> {
        let path = rootPath
        let limit = max(1, maximumConcurrentDirectories)
        let mode = enumerationMode
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            // The app cannot show its treemap until this requested scan finishes.
            // Keep directory concurrency bounded while prioritizing its results.
            let task = Task.detached(priority: .userInitiated) {
                await performScan(rootPath: path, limit: limit, mode: mode, continuation: continuation)
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}

// The policy is thread-local. The body must be synchronous so Swift cannot resume
// it on another thread. Restore the previous policy before returning to the pool.
// Apple TN3150: even stat can materialize intermediate directories in a path.
func withoutDatalessMaterialization<T>(_ body: () throws -> T) throws -> T {
    let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
    let scope = IOPOL_SCOPE_THREAD
    let previous = getiopolicy_np(type, scope)
    guard previous >= 0,
          setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
        throw ScanFailure(message: "Cannot disable cloud downloads; scan stopped for safety.")
    }
    defer { setiopolicy_np(type, scope, previous) }
    return try body()
}

private struct ScanFailure: Error {
    let message: String
}

private final class ScanState: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: State())
    let rootDevice: dev_t

    private struct State {
        var fileCount = 0
        var byteCount: Int64 = 0
        var seenInodes = Set<UInt64>()
        var seenClones = Set<UInt64>()
        var lastProgress = ContinuousClock.now
    }

    init(rootDevice: dev_t) {
        self.rootDevice = rootDevice
    }

    func recordRoot(_ metadata: Darwin.stat) {
        lock.withLock { state in
            _ = state.seenInodes.insert(UInt64(metadata.st_ino))
            state.byteCount += Int64(metadata.st_blocks) * 512
        }
    }

    /// Deduplicates inodes for directories and multi-link files (`st_nlink != 1`),
    /// and deduplicates APFS clone block accounting when `cloneID` is present.
    func recordShared(_ metadata: Darwin.stat, cloneID: UInt64?, checkInode: Bool) -> Darwin.stat? {
        lock.withLock { state in
            if checkInode {
                guard state.seenInodes.insert(UInt64(metadata.st_ino)).inserted else { return nil }
            }
            var counted = metadata
            if let cloneID, !state.seenClones.insert(cloneID).inserted {
                counted.st_blocks = 0
            }
            return counted
        }
    }

    func addBatch(files: Int, bytes: Int64, path: String, force: Bool = false) -> ScanEvent? {
        lock.withLock { state in
            state.fileCount += files
            state.byteCount += bytes
            let now = ContinuousClock.now
            guard force || now - state.lastProgress >= .milliseconds(100) else { return nil }
            state.lastProgress = now
            return .progress(fileCount: state.fileCount, byteCount: state.byteCount, currentPath: path)
        }
    }

    func progress(path: String, force: Bool = false) -> ScanEvent? {
        lock.withLock { state in
            let now = ContinuousClock.now
            guard force || now - state.lastProgress >= .milliseconds(100) else { return nil }
            state.lastProgress = now
            return .progress(fileCount: state.fileCount, byteCount: state.byteCount, currentPath: path)
        }
    }
}

private struct DirectoryJob: Sendable {
    let path: String
    let node: FileNode
}

private final class DirectoryWorkQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
    private var pending: [DirectoryJob]
    private var activeWorkers = 0
    private var runningThreads = 0
    private var cancelled = false
    private var failure: Error?
    private var completionContinuation: CheckedContinuation<Void, Error>?

    init(initialJobs: [DirectoryJob]) {
        self.pending = initialJobs
    }

    var isCancelled: Bool {
        cancelledFlag.withLock { $0 }
    }

    func cancel() {
        cancelledFlag.withLock { $0 = true }
        condition.lock()
        cancelled = true
        pending.removeAll(keepingCapacity: false)
        condition.broadcast()
        condition.unlock()
    }

    func start(
        workerCount: Int,
        mode: DirectoryEnumerationMode,
        state: ScanState,
        continuation: AsyncStream<ScanEvent>.Continuation,
        completion: CheckedContinuation<Void, Error>
    ) {
        condition.lock()
        if cancelled {
            condition.unlock()
            completion.resume(throwing: CancellationError())
            return
        }
        self.runningThreads = workerCount
        self.completionContinuation = completion
        condition.unlock()

        for _ in 0..<workerCount {
            let thread = Thread {
                self.runWorker(mode: mode, state: state, continuation: continuation)
            }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    private func runWorker(
        mode: DirectoryEnumerationMode,
        state: ScanState,
        continuation: AsyncStream<ScanEvent>.Continuation
    ) {
        defer { workerThreadDidExit() }
        do {
            try withoutDatalessMaterialization {
                var reader = BulkDirectoryReader()
                while let job = popJob() {
                    do {
                        let subdirs = try scanDirectory(
                            job,
                            mode: mode,
                            reader: &reader,
                            state: state,
                            isCancelled: { self.isCancelled },
                            continuation: continuation
                        )
                        completeJob(newJobs: subdirs)
                    } catch {
                        failJob(error)
                        return
                    }
                }
            }
        } catch {
            recordThreadFailure(error)
        }
    }

    private func popJob() -> DirectoryJob? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if cancelled || failure != nil {
                return nil
            }
            if let job = pending.popLast() {
                activeWorkers += 1
                return job
            }
            if activeWorkers == 0 {
                return nil
            }
            condition.wait()
        }
    }

    private func completeJob(newJobs: [DirectoryJob]) {
        condition.lock()
        if !cancelled && failure == nil && !newJobs.isEmpty {
            pending.append(contentsOf: newJobs)
        }
        activeWorkers -= 1
        if cancelled || failure != nil || !pending.isEmpty || activeWorkers == 0 {
            condition.broadcast()
        }
        condition.unlock()
    }

    private func failJob(_ error: Error) {
        cancelledFlag.withLock { $0 = true }
        condition.lock()
        activeWorkers -= 1
        if error is CancellationError {
            cancelled = true
        } else if failure == nil {
            failure = error
        }
        pending.removeAll(keepingCapacity: false)
        condition.broadcast()
        condition.unlock()
    }

    private func recordThreadFailure(_ error: Error) {
        cancelledFlag.withLock { $0 = true }
        condition.lock()
        if error is CancellationError {
            cancelled = true
        } else if failure == nil {
            failure = error
        }
        pending.removeAll(keepingCapacity: false)
        condition.broadcast()
        condition.unlock()
    }

    private func workerThreadDidExit() {
        var continuationToResume: CheckedContinuation<Void, Error>?
        var result: Result<Void, Error> = .success(())
        condition.lock()
        runningThreads -= 1
        if runningThreads == 0 {
            continuationToResume = completionContinuation
            completionContinuation = nil
            if let failure {
                result = .failure(failure)
            } else if cancelled {
                result = .failure(CancellationError())
            }
        }
        condition.unlock()
        continuationToResume?.resume(with: result)
    }
}

private func performScan(
    rootPath: String,
    limit: Int,
    mode: DirectoryEnumerationMode,
    continuation: AsyncStream<ScanEvent>.Continuation
) async {
    defer { continuation.finish() }
    do {
        try Task.checkCancellation()
        // Normalize before lstat so relative roots and trailing separators refer
        // to the same path used for directory opens and Finder actions.
        let path = URL(fileURLWithPath: rootPath).path
        let rootStat = try withoutDatalessMaterialization {
            var metadata = Darwin.stat()
            guard lstat(path, &metadata) == 0 else {
                throw ScanFailure(message: "Cannot inspect the scan folder: \(String(cString: strerror(errno))). Cloud-only parent folders are not downloaded.")
            }
            guard metadata.st_mode & S_IFMT == S_IFDIR else {
                throw ScanFailure(message: "The scan path must be a directory, not a file or symbolic link.")
            }
            return metadata
        }
        let state = ScanState(rootDevice: rootStat.st_dev)
        state.recordRoot(rootStat)
        let root = FileNode(name: path, metadata: rootStat)
        let rootJob = DirectoryJob(path: path, node: root)

        if limit == 1 {
            try withoutDatalessMaterialization {
                var reader = BulkDirectoryReader()
                var pending = [rootJob]
                while let job = pending.popLast() {
                    try Task.checkCancellation()
                    let subdirs = try scanDirectory(
                        job,
                        mode: mode,
                        reader: &reader,
                        state: state,
                        isCancelled: { Task.isCancelled },
                        continuation: continuation
                    )
                    pending.append(contentsOf: subdirs)
                }
            }
        } else {
            let initialSubdirectories = try withoutDatalessMaterialization {
                var reader = BulkDirectoryReader()
                return try scanDirectory(
                    rootJob,
                    mode: mode,
                    reader: &reader,
                    state: state,
                    isCancelled: { Task.isCancelled },
                    continuation: continuation
                )
            }
            if !initialSubdirectories.isEmpty {
                let queue = DirectoryWorkQueue(initialJobs: initialSubdirectories)
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { completion in
                        queue.start(
                            workerCount: limit,
                            mode: mode,
                            state: state,
                            continuation: continuation,
                            completion: completion
                        )
                    }
                } onCancel: {
                    queue.cancel()
                }
            }
        }

        try Task.checkCancellation()
        root.computeAggregates()
        root.sortChildrenBySize(metric: .allocatedSize)
        try Task.checkCancellation()
        if let progress = state.progress(path: path, force: true) { continuation.yield(progress) }
        continuation.yield(.completed(root: root))
    } catch is CancellationError {
        // Cancellation is terminal: never publish a partial tree as completed.
    } catch let error as ScanFailure {
        continuation.yield(.error(error.message))
    } catch {
        continuation.yield(.error(error.localizedDescription))
    }
}

private func scanDirectory(
    _ job: DirectoryJob,
    mode: DirectoryEnumerationMode,
    reader: inout BulkDirectoryReader,
    state: ScanState,
    isCancelled: () -> Bool,
    continuation: AsyncStream<ScanEvent>.Continuation
) throws -> [DirectoryJob] {
    if isCancelled() { throw CancellationError() }
    if let progress = state.progress(path: job.path) { continuation.yield(progress) }

    // Cloud-only directories have no locally enumerated children. Opening
    // them could fetch a remote listing, so retain a visible placeholder.
    guard !job.node.isDataless else {
        job.node.scanIssue = "Cloud-only folder: contents were not downloaded or scanned."
        return []
    }
    // Do not follow a directory replaced with a symlink after enumeration.
    let fd = open(job.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else {
        job.node.scanIssue = directoryError(errno)
        return []
    }
    defer { close(fd) }
    var currentStat = Darwin.stat()
    guard fstat(fd, &currentStat) == 0,
          currentStat.st_dev == state.rootDevice,
          UInt64(currentStat.st_ino) == job.node.id else {
        job.node.scanIssue = "Folder changed during the scan; rescan to measure its contents."
        return []
    }

    var subdirectories: [DirectoryJob] = []
    var unavailableEntries = 0
    var batchFiles = 0
    var batchBytes: Int64 = 0

    func flushBatch() {
        guard batchFiles > 0 || batchBytes > 0 else { return }
        if let progress = state.addBatch(files: batchFiles, bytes: batchBytes, path: job.path) {
            continuation.yield(progress)
        }
        batchFiles = 0
        batchBytes = 0
    }
    defer {
        job.node.unavailableEntryCount = unavailableEntries
        flushBatch()
    }

    func append(name: String, metadata: Darwin.stat, cloneID: UInt64? = nil) {
        guard metadata.st_dev == state.rootDevice else { return }
        let type = metadata.st_mode & S_IFMT
        guard type == S_IFDIR || type == S_IFREG else { return }
        let isDirectory = type == S_IFDIR
        let counted: Darwin.stat
        if !isDirectory && metadata.st_nlink == 1 && cloneID == nil {
            counted = metadata
        } else {
            let checkInode = isDirectory || metadata.st_nlink != 1
            guard let recorded = state.recordShared(metadata, cloneID: cloneID, checkInode: checkInode) else {
                return
            }
            counted = recorded
        }
        if !isDirectory {
            batchFiles += 1
        }
        batchBytes += Int64(counted.st_blocks) * 512
        let child = FileNode(name: name, metadata: counted)
        job.node.addChild(child)
        if isDirectory {
            let childPath = job.path == "/" ? "/" + name : job.path + "/" + name
            subdirectories.append(DirectoryJob(path: childPath, node: child))
        }
    }

    if mode == .automatic {
        reader.reset()
        bulk: while true {
            if isCancelled() { throw CancellationError() }
            switch try reader.next(fd: fd) {
            case .entries(let entries, let unavailable):
                unavailableEntries += unavailable
                if job.node.children.isEmpty && entries.count > 16 {
                    job.node.children.reserveCapacity(entries.count)
                }
                for entry in entries {
                    append(name: entry.name, metadata: entry.metadata, cloneID: entry.cloneID)
                }
                flushBatch()
            case .end:
                return subdirectories
            case .failure(let code):
                job.node.scanIssue = directoryError(code)
                return subdirectories
            case .unsupported:
                break bulk
            }
        }
    }
    // Never mix getattrlistbulk and readdir on one open file description.
    // A fresh descriptor also lets unsupported filesystems use POSIX safely.
    let enumerationFD = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard enumerationFD >= 0 else {
        job.node.scanIssue = directoryError(errno)
        return subdirectories
    }
    guard let dir = fdopendir(enumerationFD) else {
        let error = errno
        close(enumerationFD)
        job.node.scanIssue = directoryError(error)
        return subdirectories
    }
    defer { closedir(dir) }
    var entries = 0
    while true {
        if isCancelled() { throw CancellationError() }
        errno = 0
        guard let entry = readdir(dir) else {
            if errno != 0 { job.node.scanIssue = directoryError(errno) }
            break
        }
        entries += 1
        if entries % 256 == 0 {
            flushBatch()
            if let progress = state.progress(path: job.path) {
                continuation.yield(progress)
            }
        }
        if entry.pointee.d_name.0 == 0x2E {
            let second = entry.pointee.d_name.1
            if second == 0 || (second == 0x2E && entry.pointee.d_name.2 == 0) { continue }
        }
        let type = entry.pointee.d_type
        if type != DT_DIR && type != DT_REG && type != DT_UNKNOWN { continue }

        var metadata = Darwin.stat()
        var nameBytes = entry.pointee.d_name
        let statOK = withUnsafeBytes(of: &nameBytes) { bytes in
            fstatat(fd, bytes.baseAddress!.assumingMemoryBound(to: CChar.self),
                    &metadata, AT_SYMLINK_NOFOLLOW) == 0
        }
        guard statOK else {
            unavailableEntries += 1
            continue
        }
        let name = withUnsafeBytes(of: &nameBytes) { bytes in
            String(cString: bytes.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
        append(name: name, metadata: metadata)
    }
    return subdirectories
}

private func directoryError(_ code: Int32) -> String {
    if code == EDEADLK {
        return "Cloud folder needs a download to enumerate; contents were not scanned."
    }
    return "Folder contents could not be scanned: \(String(cString: strerror(code)))."
}
