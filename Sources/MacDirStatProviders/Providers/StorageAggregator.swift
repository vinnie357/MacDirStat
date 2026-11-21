import Darwin
import Foundation

// MARK: - Byte parsing and formatting

public enum ByteParsing {
    /// Parses sizes like `"12.83GB"`, `"160.95 GB (99%)"`, `"495.7MB"`, `"1GiB"`, `"0B"`.
    public static func parse(_ raw: String) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let beforeParen = trimmed.split(separator: "(", maxSplits: 1).first.map(String.init) ?? trimmed
        let cleaned = beforeParen.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        var numEnd = cleaned.startIndex
        while numEnd < cleaned.endIndex {
            let ch = cleaned[numEnd]
            if ch.isNumber || ch == "." {
                numEnd = cleaned.index(after: numEnd)
            } else {
                break
            }
        }
        guard numEnd > cleaned.startIndex, numEnd < cleaned.endIndex else { return nil }
        guard let value = Double(cleaned[..<numEnd]) else { return nil }

        let unit = cleaned[numEnd...].trimmingCharacters(in: .whitespacesAndNewlines)
        let multiplier: Double
        switch unit.lowercased() {
        case "b":
            multiplier = 1
        case "kb", "k":
            multiplier = 1_000
        case "mb", "m":
            multiplier = 1_000_000
        case "gb", "g":
            multiplier = 1_000_000_000
        case "tb", "t":
            multiplier = 1_000_000_000_000
        case "pb", "p":
            multiplier = 1_000_000_000_000_000
        case "kib", "ki":
            multiplier = 1_024
        case "mib", "mi":
            multiplier = 1_048_576
        case "gib", "gi":
            multiplier = 1_073_741_824
        case "tib", "ti":
            multiplier = 1_099_511_627_776
        case "pib", "pi":
            multiplier = 1_125_899_906_842_624
        default:
            return nil
        }
        return Int64((value * multiplier).rounded())
    }

    /// Formats byte counts in decimal SI units (`B`, `KB`, `MB`, `GB`, `TB`).
    public static func format(_ bytes: Int64) -> String {
        let sign = bytes < 0 ? "-" : ""
        let absBytes = Double(abs(bytes))
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var value = absBytes
        var unitIndex = 0
        while value >= 1_000 && unitIndex < units.count - 1 {
            value /= 1_000
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(sign)\(Int64(value)) B"
        }
        let formatted = value >= 100
            ? String(format: "%.0f", value)
            : (value >= 10 ? String(format: "%.1f", value) : String(format: "%.1f", value))
        return "\(sign)\(formatted) \(units[unitIndex])"
    }
}

// MARK: - Sparse-aware disk sizing

public enum DiskSizing {
    private static let resourceKeys: Set<URLResourceKey> = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .fileSizeKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey,
    ]

    public struct SizeTotals: Sendable, Equatable, Codable {
        public var allocatedBytes: Int64
        public var apparentBytes: Int64
        public var fileCount: Int

        public init(allocatedBytes: Int64 = 0, apparentBytes: Int64 = 0, fileCount: Int = 0) {
            self.allocatedBytes = allocatedBytes
            self.apparentBytes = apparentBytes
            self.fileCount = fileCount
        }
    }

    /// Returns allocated and apparent size for a single file (never follows symlinks).
    public static func fileSize(at url: URL) -> (allocated: Int64, apparent: Int64)? {
        guard let values = try? url.resourceValues(forKeys: resourceKeys) else { return nil }
        if values.isSymbolicLink == true { return (0, 0) }
        let apparent = Int64(values.fileSize ?? 0)
        let allocated = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
        return (allocated, apparent)
    }

    /// Walks a file or directory recursively without following symlinks using POSIX `fts` (`st_blocks * 512` vs `st_size`).
    public static func size(of url: URL, fileManager: FileManager = .default) -> SizeTotals {
        _ = fileManager
        let path = url.path
        var rootStat = stat()
        guard lstat(path, &rootStat) == 0 else { return SizeTotals() }

        let mode = rootStat.st_mode & S_IFMT
        if mode == S_IFLNK {
            return SizeTotals()
        }
        if mode != S_IFDIR {
            let allocated = Int64(rootStat.st_blocks) * 512
            let apparent = Int64(rootStat.st_size)
            return SizeTotals(allocatedBytes: allocated, apparentBytes: apparent, fileCount: 1)
        }

        let cPath = strdup(path)
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let tree = argv.withUnsafeMutableBufferPointer({ buf in
            fts_open(buf.baseAddress, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil)
        }) else {
            return SizeTotals()
        }
        defer { fts_close(tree) }

        var allocated: Int64 = 0
        var apparent: Int64 = 0
        var count = 0

        while let entry = fts_read(tree) {
            if entry.pointee.fts_info == FTS_F, let st = entry.pointee.fts_statp {
                allocated += Int64(st.pointee.st_blocks) * 512
                apparent += Int64(st.pointee.st_size)
                count += 1
            }
        }
        return SizeTotals(allocatedBytes: allocated, apparentBytes: apparent, fileCount: count)
    }
}

// MARK: - Aggregator

/// Runs every registered `StorageProviding` source concurrently and returns reports in registration order.
public struct StorageAggregator: Sendable {
    public var providers: [any StorageProviding]

    public init(providers: [any StorageProviding]) {
        self.providers = providers
    }

    public static func standard(
        runner: any CommandRunning = ProcessCommandRunner(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        minCacheBytes: Int64 = 10 * 1024 * 1024,
        includeTmp: Bool = true
    ) -> StorageAggregator {
        StorageAggregator(providers: [
            AppleContainerProvider(runner: runner),
            DockerColimaProvider(runner: runner, home: home),
            VMStorageProvider(home: home),
            DevCacheProvider(home: home, minBytes: minCacheBytes, includeTmp: includeTmp),
            GitWorktreeProvider(runner: runner, home: home),
            APFSSnapshotProvider(runner: runner),
        ])
    }

    public func scanAll() async -> [ProviderReport] {
        guard !providers.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, ProviderReport).self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask {
                    let report = await provider.scan()
                    return (index, report)
                }
            }
            var ordered = Array<ProviderReport?>(repeating: nil, count: providers.count)
            for await (index, report) in group {
                ordered[index] = report
            }
            return ordered.compactMap { $0 }
        }
    }
}

// MARK: - Formatting

public enum ReportFormatter {
    public static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    public static func table(_ reports: [ProviderReport], maxItemsPerProvider: Int = 20) -> String {
        var lines: [String] = []
        for report in reports {
            if !report.isAvailable {
                let reason = report.note ?? "unavailable"
                lines.append("[\(report.title)] unavailable — \(reason)")
                continue
            }
            let reclaimText = report.reclaimableBytes > 0
                ? " (reclaimable \(ByteParsing.format(report.reclaimableBytes)))"
                : ""
            lines.append("[\(report.title)] \(ByteParsing.format(report.totalBytes))\(reclaimText) — \(report.summary)")
            if let note = report.note, !note.isEmpty {
                lines.append("  note: \(note)")
            }
            let shown = report.items.prefix(maxItemsPerProvider)
            for item in shown {
                let alloc = ByteParsing.format(item.allocatedBytes)
                let sizeCol: String
                if item.apparentBytes > item.allocatedBytes && item.apparentBytes > 0 {
                    sizeCol = "\(alloc) (apparent \(ByteParsing.format(item.apparentBytes)))"
                } else {
                    sizeCol = alloc
                }
                let tag = item.isSafeToClean ? " [safe]" : (item.isActive ? " [active]" : "")
                let detail = item.detail.isEmpty ? "" : " — \(item.detail)"
                lines.append("  - \(item.name)\(tag): \(sizeCol)\(detail)")
            }
            if report.items.count > maxItemsPerProvider {
                lines.append("  ... and \(report.items.count - maxItemsPerProvider) more")
            }
        }
        return lines.joined(separator: "\n")
    }
}
