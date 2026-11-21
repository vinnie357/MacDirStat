import Foundation

/// Runs one external command. Inject a fake in tests; production wires `ProcessCommandRunner`.
public protocol CommandRunning: Sendable {
    func run(executable: String, arguments: [String], environment: [String: String]) async throws -> CommandResult
}

extension CommandRunning {
    public func run(_ executable: String, _ arguments: String...) async throws -> CommandResult {
        try await run(executable: executable, arguments: arguments, environment: [:])
    }
}

public enum CommandError: Error, Sendable, Equatable, CustomStringConvertible {
    case executableNotFound(String)
    case launchFailed(String, reason: String)

    public var description: String {
        switch self {
        case .executableNotFound(let name): "\(name) not found on PATH; install it or pass an absolute path"
        case .launchFailed(let name, let reason): "\(name) failed to launch: \(reason)"
        }
    }
}

/// Real adapter over `Foundation.Process`.
/// `environment` is merged over the current process environment.
/// A bare name is resolved on the merged PATH plus `extraSearchPaths`.
public struct ProcessCommandRunner: CommandRunning {
    public var extraSearchPaths: [String]

    public init(extraSearchPaths: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]) {
        self.extraSearchPaths = extraSearchPaths
    }

    public func run(executable: String, arguments: [String], environment: [String: String]) async throws -> CommandResult {
        let env = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        guard let path = resolve(executable, env: env) else {
            throw CommandError.executableNotFound(executable)
        }
        return try await withCheckedThrowingContinuation { continuation in
            // Use dedicated OS threads rather than nested DispatchQueue.global blocks so high
            // concurrency (>64 simultaneous subprocesses) can never starve the GCD thread pool.
            Thread.detachNewThread {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.environment = env
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: CommandError.launchFailed(executable, reason: error.localizedDescription))
                    return
                }
                let errBox = DataBox()
                let errDone = DispatchSemaphore(value: 0)
                Thread.detachNewThread {
                    errBox.data = err.fileHandleForReading.readDataToEndOfFile()
                    errDone.signal()
                }
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                errDone.wait()
                process.waitUntilExit()
                continuation.resume(returning: CommandResult(
                    exitCode: process.terminationStatus,
                    stdout: String(decoding: outData, as: UTF8.self),
                    stderr: String(decoding: errBox.data, as: UTF8.self)
                ))
            }
        }
    }

    func resolve(_ executable: String, env: [String: String]) -> String? {
        let fm = FileManager.default
        if executable.contains("/") {
            let expanded = (executable as NSString).expandingTildeInPath
            return fm.isExecutableFile(atPath: expanded) ? expanded : nil
        }
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init) + extraSearchPaths
        for dir in dirs {
            let candidate = (dir as NSString).appendingPathComponent(executable)
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
