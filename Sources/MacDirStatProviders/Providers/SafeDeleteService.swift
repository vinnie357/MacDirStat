import Foundation

/// Abstraction over `FileManager.trashItem` so tests never touch the user's real Trash.
public protocol Trashing: Sendable {
    func trash(_ url: URL) throws -> URL?
}

public struct FileManagerTrasher: Trashing, Sendable {
    public init() {}

    public func trash(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }
}

public enum SafeDeleteOutcome: Sendable, Equatable, Codable {
    case dryRun(String)
    case trashed(path: String, trashedTo: String?)
    case executed(String, exitCode: Int32)
    case refused(reason: String)
    case failed(String, reason: String)
}

/// Safe deletion and targeted cleanup executor.
/// - Dry-run by default (`dryRun = true`).
/// - Moves filesystem paths to Trash via `FileManager.trashItem` (never `rm -rf`).
/// - Refuses protected macOS and user root paths.
/// - Allow-lists only targeted non-wildcard CLI actions.
/// - Appends every applied action with ISO-8601 timestamp to `~/.local/state/mac-dirstat/actions.log`.
public struct SafeDeleteService: Sendable {
    public var dryRun: Bool
    public var home: URL
    public var logURL: URL
    public var trasher: any Trashing
    public var runner: any CommandRunning
    public var clock: @Sendable () -> Date

    public init(
        dryRun: Bool = true,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        logURL: URL? = nil,
        trasher: any Trashing = FileManagerTrasher(),
        runner: any CommandRunning = ProcessCommandRunner(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.dryRun = dryRun
        self.home = home.standardizedFileURL
        self.logURL = logURL ?? home.standardizedFileURL
            .appendingPathComponent(".local/state/mac-dirstat/actions.log")
        self.trasher = trasher
        self.runner = runner
        self.clock = clock
    }

    public func trash(url: URL) -> SafeDeleteOutcome {
        trash(path: url.path)
    }

    public func trash(path: String) -> SafeDeleteOutcome {
        if let reason = refusalReason(forPath: path) {
            return .refused(reason: reason)
        }
        let normalized = normalizePath(path)
        let preview = CleanupAction.trashPath(normalized).preview
        if dryRun {
            return .dryRun(preview)
        }
        guard FileManager.default.fileExists(atPath: normalized) else {
            return .failed(normalized, reason: "path does not exist")
        }
        do {
            let trashedURL = try trasher.trash(URL(fileURLWithPath: normalized))
            appendLog("trash \(normalized) -> \(trashedURL?.path ?? "Trash")")
            return .trashed(path: normalized, trashedTo: trashedURL?.path)
        } catch {
            return .failed(normalized, reason: error.localizedDescription)
        }
    }

    public func perform(_ action: CleanupAction) async -> SafeDeleteOutcome {
        switch action {
        case .trashPath(let path):
            return trash(path: path)
        case .shellCommand(let executable, let arguments, let environment, _):
            if let reason = refusalReason(forExecutable: executable, arguments: arguments) {
                return .refused(reason: reason)
            }
            let preview = action.preview
            if dryRun {
                return .dryRun(preview)
            }
            do {
                let result = try await runner.run(executable: executable, arguments: arguments, environment: environment)
                appendLog("exec exit=\(result.exitCode) \(preview)")
                if result.succeeded {
                    return .executed(preview, exitCode: result.exitCode)
                }
                let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let reason = err.isEmpty ? "exit \(result.exitCode)" : "exit \(result.exitCode): \(err)"
                return .failed(preview, reason: reason)
            } catch {
                appendLog("exec error \(preview): \(error.localizedDescription)")
                return .failed(preview, reason: error.localizedDescription)
            }
        }
    }

    /// Returns a refusal explanation if `rawPath` is invalid or protected, or `nil` if allowed.
    public func refusalReason(forPath rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Refused: empty path."
        }
        guard trimmed.hasPrefix("/") else {
            return "Refused: path must be absolute (\(trimmed))."
        }
        if trimmed.split(separator: "/").contains("..") {
            return "Refused: path must not contain '..' traversal components."
        }

        let normalized = normalizePath(trimmed)
        let homePath = normalizePath(home.path)

        let protectedExact: Set<String> = [
            "/",
            "/System",
            "/Library",
            "/Applications",
            "/Users",
            "/private",
            "/private/tmp",
            "/tmp",
            "/private/var",
            "/var",
            "/usr",
            "/bin",
            "/sbin",
            "/etc",
            "/private/etc",
            "/opt",
            "/Volumes",
            "/cores",
            "/dev",
            homePath,
            "\(homePath)/Library",
            "\(homePath)/Desktop",
            "\(homePath)/Documents",
            "\(homePath)/Downloads",
            "\(homePath)/Applications",
        ]

        if protectedExact.contains(normalized) {
            return "Refused: \(normalized) is a protected system or home path."
        }

        let protectedPrefixes = [
            "/System/",
            "/usr/",
            "/bin/",
            "/sbin/",
            "/dev/",
            "/private/etc/",
        ]
        for prefix in protectedPrefixes where normalized.hasPrefix(prefix) {
            return "Refused: \(normalized) is inside protected system path \(prefix)."
        }

        return nil
    }

    /// Allow-list for shell cleanup commands; rejects wildcards, `--all`, `rm`, shells, and volume prunes.
    public func refusalReason(forExecutable executable: String, arguments: [String]) -> String? {
        let baseName = URL(fileURLWithPath: executable).lastPathComponent
        switch baseName {
        case "container":
            // Only `container image rm <ref>` or `container rm <id>`, never `--all`, `-a`, or `prune`.
            if arguments.count == 3,
               arguments[0] == "image",
               arguments[1] == "rm",
               !arguments[2].isEmpty,
               !arguments[2].hasPrefix("-") {
                return nil
            }
            if arguments.count == 2,
               arguments[0] == "rm",
               !arguments[1].isEmpty,
               !arguments[1].hasPrefix("-") {
                return nil
            }
            return "Refused: only targeted `container image rm <ref>` or `container rm <id>` are allowed."

        case "docker":
            let allowed: [[String]] = [
                ["image", "prune", "-a", "-f"],
                ["container", "prune", "-f"],
                ["builder", "prune", "-f"],
            ]
            if allowed.contains(arguments) {
                return nil
            }
            return "Refused: only non-volume Docker image/container/builder prunes are allowed."

        case "tmutil":
            if arguments.count == 2,
               arguments[0] == "deletelocalsnapshots",
               arguments[1].range(of: #"^\d{4}-\d{2}-\d{2}-\d{6}$"#, options: .regularExpression) != nil {
                return nil
            }
            return "Refused: tmutil only permits `deletelocalsnapshots <YYYY-MM-DD-HHMMSS>`."

        default:
            return "Refused: executable `\(executable)` is not on the cleanup allow-list."
        }
    }

    private func normalizePath(_ raw: String) -> String {
        var path = URL(fileURLWithPath: raw).standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private func appendLog(_ message: String) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let stamp = formatter.string(from: clock())
        let line = "\(stamp) \(message)\n"
        let fm = FileManager.default
        let parent = logURL.deletingLastPathComponent()
        try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: logURL.path) {
            fm.createFile(atPath: logURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        if let data = line.data(using: .utf8) {
            try? handle.write(contentsOf: data)
        }
    }
}
