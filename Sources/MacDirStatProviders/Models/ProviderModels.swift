import Foundation

public enum ProviderKind: String, Sendable, Codable, CaseIterable, Hashable {
    case appleContainer
    case colimaDocker
    case vmStorage
    case devCaches
    case gitWorktrees
    case apfsSnapshots

    public var displayName: String {
        switch self {
        case .appleContainer: "Apple container"
        case .colimaDocker: "Colima / Docker"
        case .vmStorage: "VMs & sandboxes"
        case .devCaches: "Dev caches"
        case .gitWorktrees: "Git worktrees"
        case .apfsSnapshots: "APFS snapshots"
        }
    }
}

/// A cleanup the user confirms before it runs. Executors stay dry-run by default.
public enum CleanupAction: Sendable, Codable, Hashable {
    /// Move the path to the Trash with `FileManager.trashItem`.
    case trashPath(String)
    /// Run one command. `executable` is an absolute path or a name resolved on PATH.
    case shellCommand(executable: String, arguments: [String], environment: [String: String], summary: String)

    /// One line a human can read before confirming.
    public var preview: String {
        switch self {
        case .trashPath(let path):
            "Move to Trash: \(path)"
        case .shellCommand(let executable, let arguments, let environment, _):
            (environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" } + [executable] + arguments)
                .joined(separator: " ")
        }
    }
}

/// One thing a provider found: an image, a VM disk, a cache directory, a worktree, a snapshot.
public struct StorageItem: Sendable, Codable, Hashable, Identifiable {
    /// Stable within a provider, e.g. an image digest or an absolute path.
    public var id: String
    public var provider: ProviderKind
    public var name: String
    public var detail: String
    public var allocatedBytes: Int64
    public var apparentBytes: Int64
    public var reclaimableBytes: Int64
    /// In use: a running container, a dirty worktree, a mounted disk.
    public var isActive: Bool
    public var isSafeToClean: Bool
    public var cleanupAction: CleanupAction?

    public init(
        id: String,
        provider: ProviderKind,
        name: String,
        detail: String = "",
        allocatedBytes: Int64,
        apparentBytes: Int64,
        reclaimableBytes: Int64 = 0,
        isActive: Bool = false,
        isSafeToClean: Bool = false,
        cleanupAction: CleanupAction? = nil
    ) {
        self.id = id
        self.provider = provider
        self.name = name
        self.detail = detail
        self.allocatedBytes = allocatedBytes
        self.apparentBytes = apparentBytes
        self.reclaimableBytes = reclaimableBytes
        self.isActive = isActive
        self.isSafeToClean = isSafeToClean
        self.cleanupAction = cleanupAction
    }
}

public struct ProviderReport: Sendable, Codable, Hashable, Identifiable {
    public var id: ProviderKind { provider }
    public var provider: ProviderKind
    public var title: String
    public var summary: String
    public var totalBytes: Int64
    public var reclaimableBytes: Int64
    public var items: [StorageItem]
    /// False when the tool is missing or its service is stopped; `note` says why.
    public var isAvailable: Bool
    public var note: String?

    public init(
        provider: ProviderKind,
        title: String,
        summary: String,
        totalBytes: Int64,
        reclaimableBytes: Int64,
        items: [StorageItem],
        isAvailable: Bool = true,
        note: String? = nil
    ) {
        self.provider = provider
        self.title = title
        self.summary = summary
        self.totalBytes = totalBytes
        self.reclaimableBytes = reclaimableBytes
        self.items = items
        self.isAvailable = isAvailable
        self.note = note
    }

    public static func unavailable(_ provider: ProviderKind, note: String) -> ProviderReport {
        ProviderReport(
            provider: provider, title: provider.displayName, summary: "Unavailable",
            totalBytes: 0, reclaimableBytes: 0, items: [], isAvailable: false, note: note
        )
    }
}

public struct CommandResult: Sendable, Codable, Hashable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { exitCode == 0 }
}
