import Foundation

/// Space on one APFS volume. Purgeable space is what macOS can free on demand.
public struct VolumeInfo: Sendable, Codable, Hashable {
    public var mountPoint: String
    public var totalBytes: Int64
    /// `volumeAvailableCapacityKey`: free right now.
    public var availableBytes: Int64
    /// `volumeAvailableCapacityForImportantUsageKey`: free plus purgeable.
    public var importantAvailableBytes: Int64
    /// `volumeAvailableCapacityForOpportunisticUsageKey`.
    public var opportunisticAvailableBytes: Int64
    public var usedBytes: Int64
    /// Local snapshot names, e.g. "com.apple.TimeMachine.2026-11-20-101500.local".
    public var snapshots: [String]

    public init(
        mountPoint: String,
        totalBytes: Int64,
        availableBytes: Int64,
        importantAvailableBytes: Int64,
        opportunisticAvailableBytes: Int64,
        usedBytes: Int64,
        snapshots: [String] = []
    ) {
        self.mountPoint = mountPoint
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.importantAvailableBytes = importantAvailableBytes
        self.opportunisticAvailableBytes = opportunisticAvailableBytes
        self.usedBytes = usedBytes
        self.snapshots = snapshots
    }

    public var purgeableBytes: Int64 { max(0, importantAvailableBytes - availableBytes) }
}
