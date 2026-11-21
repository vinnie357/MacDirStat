import Foundation

/// Inspects APFS local snapshots (`tmutil listlocalsnapshots /`) and volume capacity/purgeable space.
public struct APFSSnapshotProvider: StorageProviding, Sendable {
    public let kind: ProviderKind = .apfsSnapshots
    public var runner: any CommandRunning
    public var volumeReader: @Sendable () -> VolumeInfo?

    public init(
        runner: any CommandRunning = ProcessCommandRunner(),
        volumeReader: @escaping @Sendable () -> VolumeInfo? = {
            APFSSnapshotProvider.readVolume(at: URL(fileURLWithPath: "/System/Volumes/Data"))
                ?? APFSSnapshotProvider.readVolume(at: URL(fileURLWithPath: "/"))
        }
    ) {
        self.runner = runner
        self.volumeReader = volumeReader
    }

    public static func readVolume(at url: URL) -> VolumeInfo? {
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityForOpportunisticUsageKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity else {
            return nil
        }
        let totalBytes = Int64(total)
        let availableBytes = Int64(values.volumeAvailableCapacity ?? 0)
        let importantBytes = values.volumeAvailableCapacityForImportantUsage ?? availableBytes
        let opportunisticBytes = values.volumeAvailableCapacityForOpportunisticUsage ?? availableBytes
        let usedBytes = max(0, totalBytes - availableBytes)
        return VolumeInfo(
            mountPoint: url.path,
            totalBytes: totalBytes,
            availableBytes: availableBytes,
            importantAvailableBytes: importantBytes,
            opportunisticAvailableBytes: opportunisticBytes,
            usedBytes: usedBytes,
            snapshots: []
        )
    }

    public static func parseSnapshots(_ stdout: String) -> [String] {
        stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Snapshots for ") }
    }

    /// Returns live `VolumeInfo` populated with current local snapshots (convenient for UI header badges).
    public func volumeInfo() async -> VolumeInfo? {
        guard var info = volumeReader() else { return nil }
        if let result = try? await runner.run(executable: "tmutil", arguments: ["listlocalsnapshots", "/"], environment: [:]),
           result.succeeded {
            info.snapshots = Self.parseSnapshots(result.stdout)
        }
        return info
    }

    public func scan() async -> ProviderReport {
        let baseVolume = volumeReader()
        var snapshots: [String] = []
        var note: String?

        do {
            let result = try await runner.run(executable: "tmutil", arguments: ["listlocalsnapshots", "/"], environment: [:])
            if result.succeeded {
                snapshots = Self.parseSnapshots(result.stdout)
            } else {
                let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                note = "tmutil listlocalsnapshots failed (\(err.isEmpty ? "exit \(result.exitCode)" : err))."
            }
        } catch {
            note = "tmutil unavailable: \(error)."
        }

        if baseVolume == nil && snapshots.isEmpty && note != nil {
            return .unavailable(.apfsSnapshots, note: note ?? "Unable to inspect APFS volume or snapshots.")
        }

        var items: [StorageItem] = []
        var totalBytes: Int64 = 0
        var reclaimableBytes: Int64 = 0

        if let vol = baseVolume {
            totalBytes = vol.usedBytes
            reclaimableBytes = vol.purgeableBytes
            let detail = "\(ByteParsing.format(vol.usedBytes)) used, \(ByteParsing.format(vol.availableBytes)) free, \(ByteParsing.format(vol.purgeableBytes)) purgeable of \(ByteParsing.format(vol.totalBytes))"
            items.append(StorageItem(
                id: "volume:\(vol.mountPoint)",
                provider: .apfsSnapshots,
                name: vol.mountPoint,
                detail: detail,
                allocatedBytes: vol.usedBytes,
                apparentBytes: vol.totalBytes,
                reclaimableBytes: vol.purgeableBytes,
                isActive: true,
                isSafeToClean: false,
                cleanupAction: nil
            ))
        }

        for snap in snapshots {
            let action = Self.cleanupAction(forSnapshot: snap)
            let isOSUpdate = snap.hasPrefix("com.apple.os.update")
            let detail = isOSUpdate
                ? "macOS system update snapshot (managed by macOS)"
                : (action != nil ? "Time Machine local snapshot" : "APFS local snapshot")
            items.append(StorageItem(
                id: "snapshot:\(snap)",
                provider: .apfsSnapshots,
                name: snap,
                detail: detail,
                allocatedBytes: 0,
                apparentBytes: 0,
                reclaimableBytes: 0,
                isActive: false,
                isSafeToClean: false,
                cleanupAction: action
            ))
        }

        let summary: String
        if let vol = baseVolume {
            summary = "\(snapshots.count) local snapshots • \(ByteParsing.format(vol.purgeableBytes)) purgeable"
        } else {
            summary = "\(snapshots.count) local snapshots"
        }

        return ProviderReport(
            provider: .apfsSnapshots,
            title: ProviderKind.apfsSnapshots.displayName,
            summary: summary,
            totalBytes: totalBytes,
            reclaimableBytes: reclaimableBytes,
            items: items,
            isAvailable: true,
            note: note
        )
    }

    private static func cleanupAction(forSnapshot name: String) -> CleanupAction? {
        let prefix = "com.apple.TimeMachine."
        guard name.hasPrefix(prefix) else { return nil }
        var stamp = String(name.dropFirst(prefix.count))
        if stamp.hasSuffix(".local") {
            stamp = String(stamp.dropLast(".local".count))
        }
        guard stamp.range(of: #"^\d{4}-\d{2}-\d{2}-\d{6}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return .shellCommand(
            executable: "tmutil",
            arguments: ["deletelocalsnapshots", stamp],
            environment: [:],
            summary: "Delete Time Machine local snapshot \(stamp)"
        )
    }
}
