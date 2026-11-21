import Foundation

// MARK: - Classifier

/// Classifies directories as rebuildable developer caches using manifest-gating safety rules.
public enum DevCacheClassifier {
    public static func classify(url: URL, fileManager: FileManager = .default) -> DevCacheKind? {
        let standardized = url.standardizedFileURL
        let name = standardized.lastPathComponent
        let parent = standardized.deletingLastPathComponent()
        let parentPath = parent.path

        switch name {
        case ".zig-cache":
            return .zigCache
        case "zig-out":
            return .zigOut
        case "node_modules":
            return .nodeModules
        case ".elixir_ls":
            return .elixirLS
        case "cargo-target":
            return .cargoTarget
        case _ where name.hasPrefix("cargo-target-"):
            return .cargoTarget
        case "target":
            let hasManifest = fileManager.fileExists(atPath: parent.appendingPathComponent("Cargo.toml").path)
            let inLocalState = parentPath.contains("/.local/state/") || parentPath.hasSuffix("/.local/state")
            return (hasManifest || inLocalState) ? .cargoTarget : nil
        case "_build":
            let hasManifest = fileManager.fileExists(atPath: parent.appendingPathComponent("mix.exs").path)
            return hasManifest ? .mixBuild : nil
        case "deps":
            let hasManifest = fileManager.fileExists(atPath: parent.appendingPathComponent("mix.exs").path)
            return hasManifest ? .mixDeps : nil
        case "scratchpad":
            // `/private/tmp/claude-<uid>/<session>/scratchpad`
            let grandParent = parent.deletingLastPathComponent()
            let greatGrandParent = grandParent.deletingLastPathComponent().path
            let isTmp = greatGrandParent == "/private/tmp" || greatGrandParent == "/tmp"
            if isTmp && grandParent.lastPathComponent.hasPrefix("claude-") {
                return .claudeScratchpad
            }
            return nil
        default:
            if parentPath == "/private/tmp" || parentPath == "/tmp" {
                if name.hasSuffix("-zig-cache") { return .zigCache }
                if name.hasSuffix("-cache") { return .tmpCache }
            }
            return nil
        }
    }
}

// MARK: - Dev cache provider

/// Scans configured roots for rebuildable build caches using `DevCacheClassifier`.
public struct DevCacheProvider: StorageProviding, Sendable {
    public let kind: ProviderKind = .devCaches
    public var roots: [URL]
    public var minBytes: Int64
    public var maxDepth: Int
    public var includeTmp: Bool

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        minBytes: Int64 = 10 * 1024 * 1024,
        maxDepth: Int = 3,
        includeTmp: Bool = true
    ) {
        self.roots = [
            home.appendingPathComponent("github/worktrees"),
            home.appendingPathComponent(".local/state/awman"),
            home.appendingPathComponent(".local/state/altana"),
        ]
        self.minBytes = minBytes
        self.maxDepth = maxDepth
        self.includeTmp = includeTmp
    }

    public init(
        roots: [URL],
        minBytes: Int64 = 10 * 1024 * 1024,
        maxDepth: Int = 4,
        includeTmp: Bool = true
    ) {
        self.roots = roots
        self.minBytes = minBytes
        self.maxDepth = maxDepth
        self.includeTmp = includeTmp
    }

    public func scan() async -> ProviderReport {
        let fm = FileManager.default
        var discovered: [(url: URL, kind: DevCacheKind)] = []
        var seenPaths = Set<String>()

        for root in roots where fm.fileExists(atPath: root.path) {
            let resolvedRoot = root.resolvingSymlinksInPath()
            walk(directory: resolvedRoot, depth: 0, fileManager: fm, seen: &seenPaths, into: &discovered)
        }

        if includeTmp {
            let tmpDir = URL(fileURLWithPath: "/private/tmp")
            if let children = try? fm.contentsOfDirectory(
                at: tmpDir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) {
                for child in children {
                    guard let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                          vals.isDirectory == true,
                          vals.isSymbolicLink != true else { continue }
                    if let cacheKind = DevCacheClassifier.classify(url: child, fileManager: fm),
                       cacheKind != .claudeScratchpad {
                        let canonical = child.standardizedFileURL.path
                        if seenPaths.insert(canonical).inserted {
                            discovered.append((child.standardizedFileURL, cacheKind))
                        }
                    }
                }
            }
        }

        let minBytes = self.minBytes
        var items: [StorageItem] = await withTaskGroup(of: StorageItem?.self) { group in
            var iterator = discovered.makeIterator()
            let maxConcurrency = 8
            for _ in 0..<maxConcurrency {
                guard let match = iterator.next() else { break }
                group.addTask {
                    Self.buildCacheItem(match: match, minBytes: minBytes)
                }
            }
            var collected: [StorageItem] = []
            while let result = await group.next() {
                if let item = result {
                    collected.append(item)
                }
                if let match = iterator.next() {
                    group.addTask {
                        Self.buildCacheItem(match: match, minBytes: minBytes)
                    }
                }
            }
            return collected
        }

        items.sort {
            if $0.allocatedBytes != $1.allocatedBytes { return $0.allocatedBytes > $1.allocatedBytes }
            return $0.name < $1.name
        }

        let totalBytes = items.reduce(0) { $0 + $1.allocatedBytes }
        let reclaimableBytes = items.reduce(0) { $0 + $1.reclaimableBytes }
        let summary = "\(items.count) rebuildable caches"

        return ProviderReport(
            provider: .devCaches,
            title: ProviderKind.devCaches.displayName,
            summary: summary,
            totalBytes: totalBytes,
            reclaimableBytes: reclaimableBytes,
            items: items,
            isAvailable: true
        )
    }

    private static func buildCacheItem(match: (url: URL, kind: DevCacheKind), minBytes: Int64) -> StorageItem? {
        let sizes = DiskSizing.size(of: match.url)
        guard sizes.allocatedBytes >= minBytes else { return nil }
        let isSafe = match.kind != .claudeScratchpad
        return StorageItem(
            id: match.url.path,
            provider: .devCaches,
            name: match.url.path,
            detail: "\(match.kind.label) • \(sizes.fileCount) files",
            allocatedBytes: sizes.allocatedBytes,
            apparentBytes: sizes.apparentBytes,
            reclaimableBytes: isSafe ? sizes.allocatedBytes : 0,
            isActive: !isSafe,
            isSafeToClean: isSafe,
            cleanupAction: isSafe ? .trashPath(match.url.path) : nil
        )
    }

    private func walk(
        directory: URL,
        depth: Int,
        fileManager: FileManager,
        seen: inout Set<String>,
        into matches: inout [(url: URL, kind: DevCacheKind)]
    ) {
        if depth > 0, let cacheKind = DevCacheClassifier.classify(url: directory, fileManager: fileManager) {
            let canonical = directory.standardizedFileURL.path
            if seen.insert(canonical).inserted {
                matches.append((directory.standardizedFileURL, cacheKind))
            }
            // Prune descent so nested caches (e.g. node_modules inside node_modules) are not double-counted.
            return
        }
        guard depth < maxDepth else { return }
        guard let children = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else { return }

        for child in children {
            let name = child.lastPathComponent
            if name == ".git" { continue }
            guard let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  vals.isDirectory == true,
                  vals.isSymbolicLink != true else { continue }
            walk(directory: child, depth: depth + 1, fileManager: fileManager, seen: &seen, into: &matches)
        }
    }
}

// MARK: - Git worktrees provider

/// Discovers git worktrees in both `~/github/worktrees/*` and `~/github/*/.worktrees/*` (read-only).
public struct GitWorktreeProvider: StorageProviding, Sendable {
    public let kind: ProviderKind = .gitWorktrees
    public var runner: any CommandRunning
    public var home: URL

    public init(
        runner: any CommandRunning = ProcessCommandRunner(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.runner = runner
        self.home = home
    }

    public static func discover(home: URL, fileManager: FileManager = .default) -> [URL] {
        let githubDir = home.appendingPathComponent("github")
        guard fileManager.fileExists(atPath: githubDir.path) else { return [] }

        var found: [URL] = []
        var seen = Set<String>()

        func collect(from parent: URL) {
            guard let children = try? fileManager.contentsOfDirectory(
                at: parent,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            for child in children {
                guard let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      vals.isDirectory == true,
                      vals.isSymbolicLink != true else { continue }
                let gitMarker = child.appendingPathComponent(".git")
                guard fileManager.fileExists(atPath: gitMarker.path) else { continue }
                let canonical = child.standardizedFileURL.path
                if seen.insert(canonical).inserted {
                    found.append(child.standardizedFileURL)
                }
            }
        }

        // Layout 1: ~/github/worktrees/*
        let sharedWorktrees = githubDir.appendingPathComponent("worktrees")
        if fileManager.fileExists(atPath: sharedWorktrees.path) {
            collect(from: sharedWorktrees)
        }

        // Layout 2: ~/github/*/.worktrees/*
        if let repos = try? fileManager.contentsOfDirectory(
            at: githubDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for repo in repos {
                guard repo.lastPathComponent != "worktrees",
                      let vals = try? repo.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      vals.isDirectory == true,
                      vals.isSymbolicLink != true else { continue }
                let nested = repo.appendingPathComponent(".worktrees")
                if fileManager.fileExists(atPath: nested.path) {
                    collect(from: nested)
                }
            }
        }

        return found.sorted { $0.path < $1.path }
    }

    public func scan() async -> ProviderReport {
        let worktrees = Self.discover(home: home)
        guard !worktrees.isEmpty else {
            return ProviderReport(
                provider: .gitWorktrees,
                title: ProviderKind.gitWorktrees.displayName,
                summary: "0 worktrees found",
                totalBytes: 0,
                reclaimableBytes: 0,
                items: [],
                isAvailable: true
            )
        }

        let items: [StorageItem] = await withTaskGroup(of: StorageItem.self) { group in
            var iterator = worktrees.makeIterator()
            let maxConcurrency = 8
            for _ in 0..<maxConcurrency {
                guard let wt = iterator.next() else { break }
                group.addTask {
                    await inspect(worktree: wt)
                }
            }
            var collected: [StorageItem] = []
            while let item = await group.next() {
                collected.append(item)
                if let wt = iterator.next() {
                    group.addTask {
                        await inspect(worktree: wt)
                    }
                }
            }
            return collected.sorted {
                if $0.allocatedBytes != $1.allocatedBytes { return $0.allocatedBytes > $1.allocatedBytes }
                return $0.name < $1.name
            }
        }

        let totalBytes = items.reduce(0) { $0 + $1.allocatedBytes }
        let dirtyCount = items.filter(\.isActive).count
        let summary = "\(items.count) worktrees (\(dirtyCount) dirty/active)"

        return ProviderReport(
            provider: .gitWorktrees,
            title: ProviderKind.gitWorktrees.displayName,
            summary: summary,
            totalBytes: totalBytes,
            reclaimableBytes: 0,
            items: items,
            isAvailable: true,
            note: "Read-only audit: verify PR merge into default branch before removing a worktree."
        )
    }

    private func inspect(worktree: URL) async -> StorageItem {
        let sizes = DiskSizing.size(of: worktree)
        let branchRes = try? await runner.run(
            executable: "git",
            arguments: ["-C", worktree.path, "rev-parse", "--abbrev-ref", "HEAD"],
            environment: [:]
        )
        let statusRes = try? await runner.run(
            executable: "git",
            arguments: ["-C", worktree.path, "status", "--porcelain"],
            environment: [:]
        )

        let branch: String
        let statusSummary: String
        let isActive: Bool

        if let bRes = branchRes, bRes.succeeded, let sRes = statusRes, sRes.succeeded {
            let b = bRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            branch = b.isEmpty ? "HEAD" : b
            let changedLines = sRes.stdout
                .split(whereSeparator: \.isNewline)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if changedLines.isEmpty {
                statusSummary = "clean"
                isActive = false
            } else {
                statusSummary = "\(changedLines.count) changed"
                isActive = true
            }
        } else {
            branch = "unknown"
            statusSummary = "git status unknown"
            isActive = true
        }

        let displayName = worktree.path.replacingOccurrences(of: home.path, with: "~")
        return StorageItem(
            id: worktree.path,
            provider: .gitWorktrees,
            name: displayName,
            detail: "branch \(branch) • \(statusSummary)",
            allocatedBytes: sizes.allocatedBytes,
            apparentBytes: sizes.apparentBytes,
            reclaimableBytes: 0,
            isActive: isActive,
            isSafeToClean: false,
            cleanupAction: nil
        )
    }
}
