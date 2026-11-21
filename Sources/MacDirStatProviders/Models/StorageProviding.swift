import Foundation

/// One source of storage facts (containers, VMs, caches, worktrees, snapshots).
/// `scan()` never throws: failures become `ProviderReport.unavailable(_:note:)`.
public protocol StorageProviding: Sendable {
    var kind: ProviderKind { get }
    func scan() async -> ProviderReport
}
