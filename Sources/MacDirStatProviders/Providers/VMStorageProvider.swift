import Foundation

/// Scans known macOS VM and container sandbox storage paths, reporting allocated vs apparent sparse sizes.
public struct VMStorageProvider: StorageProviding, Sendable {
    public let kind: ProviderKind = .vmStorage
    public var home: URL

    private struct KnownLocation: Sendable {
        var displayName: String
        var relativePath: String
        var label: String
    }

    private static let knownLocations: [KnownLocation] = [
        KnownLocation(
            displayName: "~/Library/Application Support/com.docker.sandboxes",
            relativePath: "Library/Application Support/com.docker.sandboxes",
            label: "Docker Sandboxes"
        ),
        KnownLocation(
            displayName: "~/.colima/_lima",
            relativePath: ".colima/_lima",
            label: "Colima / Lima VMs"
        ),
        KnownLocation(
            displayName: "~/Library/Containers/com.utmapp.UTM",
            relativePath: "Library/Containers/com.utmapp.UTM",
            label: "UTM Virtual Machines"
        ),
        KnownLocation(
            displayName: "~/Library/Caches/lima",
            relativePath: "Library/Caches/lima",
            label: "Lima Cache"
        ),
        KnownLocation(
            displayName: "~/Parallels",
            relativePath: "Parallels",
            label: "Parallels Desktop"
        ),
        KnownLocation(
            displayName: "~/.orbstack",
            relativePath: ".orbstack",
            label: "OrbStack"
        ),
    ]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    public func scan() async -> ProviderReport {
        let fm = FileManager.default
        var items: [StorageItem] = []

        for location in Self.knownLocations {
            let url = home.appendingPathComponent(location.relativePath)
            guard fm.fileExists(atPath: url.path) else { continue }
            let totals = DiskSizing.size(of: url, fileManager: fm)
            let sparseNote: String
            if totals.apparentBytes > totals.allocatedBytes {
                sparseNote = "\(location.label) • sparse (\(ByteParsing.format(totals.allocatedBytes)) allocated / \(ByteParsing.format(totals.apparentBytes)) apparent)"
            } else {
                sparseNote = "\(location.label) • \(totals.fileCount) files"
            }
            items.append(StorageItem(
                id: "vm:\(url.path)",
                provider: .vmStorage,
                name: location.displayName,
                detail: sparseNote,
                allocatedBytes: totals.allocatedBytes,
                apparentBytes: totals.apparentBytes,
                reclaimableBytes: 0,
                isActive: false,
                isSafeToClean: false,
                cleanupAction: nil
            ))
        }

        items.sort {
            if $0.allocatedBytes != $1.allocatedBytes { return $0.allocatedBytes > $1.allocatedBytes }
            return $0.name < $1.name
        }

        let totalAllocated = items.reduce(0) { $0 + $1.allocatedBytes }
        let totalApparent = items.reduce(0) { $0 + $1.apparentBytes }
        let summary = items.isEmpty
            ? "No VM or sandbox storage directories found"
            : "\(items.count) locations • \(ByteParsing.format(totalAllocated)) allocated / \(ByteParsing.format(totalApparent)) apparent"

        return ProviderReport(
            provider: .vmStorage,
            title: ProviderKind.vmStorage.displayName,
            summary: summary,
            totalBytes: totalAllocated,
            reclaimableBytes: 0,
            items: items,
            isAvailable: true
        )
    }
}
