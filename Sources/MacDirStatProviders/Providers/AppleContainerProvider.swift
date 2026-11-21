import Foundation

/// Inspects Apple `container` 1.7+ storage (images, containers, volumes) using an injected `CommandRunning`.
public struct AppleContainerProvider: StorageProviding, Sendable {
    public let kind: ProviderKind = .appleContainer
    public var runner: any CommandRunning
    public var executable: String

    /// Matches awman and CI worker images that can be safely rebuilt.
    public static let awmanPattern =
        #"^(localhost/)?awman-|^claude-worker:|^apple-slicer-claude-worker:|^flame-runner-claude:|^altana-[^:]*ci:"#

    public init(runner: any CommandRunning = ProcessCommandRunner(), executable: String = "container") {
        self.runner = runner
        self.executable = executable
    }

    public static func isAwmanImage(_ reference: String) -> Bool {
        reference.range(of: awmanPattern, options: .regularExpression) != nil
    }

    public func scan() async -> ProviderReport {
        let dfResult: CommandResult
        do {
            dfResult = try await runner.run(executable: executable, arguments: ["system", "df", "--format", "json"], environment: [:])
        } catch let error as CommandError {
            return .unavailable(.appleContainer, note: error.description)
        } catch {
            return .unavailable(.appleContainer, note: "Failed to run \(executable): \(error.localizedDescription)")
        }

        guard dfResult.succeeded else {
            let errText = dfResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = errText.isEmpty ? "exit \(dfResult.exitCode)" : errText
            return .unavailable(
                .appleContainer,
                note: "Apple container service is not reachable (\(detail)); start it with `container system start`."
            )
        }

        guard let df = Self.parseSystemDf(dfResult.stdout) else {
            return .unavailable(.appleContainer, note: "Could not parse `container system df --format json` output.")
        }

        async let imagesResult = runSilently(["image", "ls", "--format", "json"])
        async let containersResult = runSilently(["ls", "--all", "--format", "json"])
        async let volumesResult = runSilently(["volume", "ls", "--format", "json"])

        let images = (await imagesResult).flatMap { $0.succeeded ? Self.parseImagesJSON($0.stdout) : nil } ?? []
        let containers = (await containersResult).flatMap { $0.succeeded ? Self.parseContainersJSON($0.stdout) : nil } ?? []
        let volumes = (await volumesResult).flatMap { $0.succeeded ? Self.parseVolumesJSON($0.stdout) : nil } ?? []

        var runningImageRefs = Set<String>()
        var containersByImageRef: [String: [String]] = [:]
        for container in containers {
            if !container.imageReference.isEmpty {
                containersByImageRef[container.imageReference, default: []].append(container.id)
                if container.isRunning {
                    runningImageRefs.insert(container.imageReference)
                }
            }
        }

        var refCounts: [String: Int] = [:]
        for image in images {
            refCounts[image.reference, default: 0] += 1
        }

        var items: [StorageItem] = []

        for image in images {
            let shortDigest = String(image.digest.prefix(12))
            let isDuplicate = (refCounts[image.reference] ?? 0) > 1
            let isAwman = Self.isAwmanImage(image.reference)
            let referencingContainers = containersByImageRef[image.reference] ?? []
            let isPinned = !referencingContainers.isEmpty
            let isRunning = runningImageRefs.contains(image.reference)

            var detailParts: [String] = ["image", shortDigest]
            if isAwman { detailParts.append("awman/worker") }
            if isDuplicate { detailParts.append("duplicate tag") }
            if isPinned {
                detailParts.append("in use by \(referencingContainers.joined(separator: ", "))")
            }

            let action: CleanupAction?
            let safeToClean: Bool
            let reclaimable: Int64

            if isPinned {
                action = nil
                safeToClean = false
                reclaimable = 0
            } else {
                // Targeted single-image removal only; never `container rm --all` or `image prune --all`.
                action = .shellCommand(
                    executable: executable,
                    arguments: ["image", "rm", image.reference],
                    environment: [:],
                    summary: "Remove Apple container image \(image.reference)"
                )
                safeToClean = isAwman
                reclaimable = image.sizeBytes
            }

            items.append(StorageItem(
                id: "image:\(image.digest)",
                provider: .appleContainer,
                name: image.reference,
                detail: detailParts.joined(separator: " • "),
                allocatedBytes: image.sizeBytes,
                apparentBytes: image.sizeBytes,
                reclaimableBytes: reclaimable,
                isActive: isRunning,
                isSafeToClean: safeToClean,
                cleanupAction: action
            ))
        }

        for container in containers {
            let action: CleanupAction? = container.isRunning
                ? nil
                : .shellCommand(
                    executable: executable,
                    arguments: ["rm", container.id],
                    environment: [:],
                    summary: "Remove stopped Apple container \(container.id)"
                )
            items.append(StorageItem(
                id: "container:\(container.id)",
                provider: .appleContainer,
                name: container.id,
                detail: "container • \(container.state) • \(container.imageReference)",
                allocatedBytes: 0,
                apparentBytes: 0,
                reclaimableBytes: 0,
                isActive: container.isRunning,
                isSafeToClean: false,
                cleanupAction: action
            ))
        }

        for volume in volumes {
            let allocated: Int64
            if let source = volume.source, !source.isEmpty,
               let sizes = DiskSizing.fileSize(at: URL(fileURLWithPath: source)) {
                allocated = sizes.allocated
            } else {
                allocated = 0
            }
            let apparent = max(volume.sizeInBytes, allocated)
            var detailParts = ["volume", volume.driver]
            if let format = volume.format, !format.isEmpty { detailParts.append(format) }
            if apparent > allocated {
                detailParts.append("sparse \(ByteParsing.format(allocated)) / \(ByteParsing.format(apparent))")
            }
            items.append(StorageItem(
                id: "volume:\(volume.id)",
                provider: .appleContainer,
                name: volume.name,
                detail: detailParts.joined(separator: " • "),
                allocatedBytes: allocated,
                apparentBytes: apparent,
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

        let totalBytes = df.images.sizeInBytes + df.containers.sizeInBytes + df.volumes.sizeInBytes
        let reclaimableBytes = df.images.reclaimable + df.containers.reclaimable + df.volumes.reclaimable
        let awmanCount = images.filter { Self.isAwmanImage($0.reference) }.count
        let summary = "\(df.images.total) images (\(awmanCount) awman), \(df.containers.total) containers (\(df.containers.active) active), \(df.volumes.total) volumes"

        return ProviderReport(
            provider: .appleContainer,
            title: ProviderKind.appleContainer.displayName,
            summary: summary,
            totalBytes: totalBytes,
            reclaimableBytes: reclaimableBytes,
            items: items,
            isAvailable: true
        )
    }

    private func runSilently(_ arguments: [String]) async -> CommandResult? {
        try? await runner.run(executable: executable, arguments: arguments, environment: [:])
    }

    // MARK: - JSON parsing

    struct DfEntry: Decodable {
        var active: Int
        var reclaimable: Int64
        var sizeInBytes: Int64
        var total: Int
    }

    struct DfOutput: Decodable {
        var containers: DfEntry
        var images: DfEntry
        var volumes: DfEntry
    }

    static func parseSystemDf(_ json: String) -> DfOutput? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(DfOutput.self, from: data)
    }

    struct ParsedImage: Sendable {
        var reference: String
        var digest: String
        var sizeBytes: Int64
    }

    private struct RawImage: Decodable {
        struct Config: Decodable {
            struct Descriptor: Decodable {
                var digest: String?
                var size: Int64?
            }
            var name: String?
            var descriptor: Descriptor?
        }
        struct Variant: Decodable {
            var size: Int64?
        }
        var id: String?
        var configuration: Config?
        var variants: [Variant]?
    }

    static func parseImagesJSON(_ json: String) -> [ParsedImage]? {
        guard let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode([RawImage].self, from: data) else {
            return nil
        }
        return raw.enumerated().map { index, item in
            let ref = item.configuration?.name ?? "<untagged>"
            let rawDigest = item.id ?? item.configuration?.descriptor?.digest ?? "idx-\(index)"
            let digest = rawDigest.replacingOccurrences(of: "sha256:", with: "")
            let variantSum = (item.variants ?? []).compactMap(\.size).reduce(0, +)
            let size = variantSum > 0 ? variantSum : (item.configuration?.descriptor?.size ?? 0)
            return ParsedImage(reference: ref, digest: digest, sizeBytes: size)
        }
    }

    struct ParsedContainer: Sendable {
        var id: String
        var imageReference: String
        var state: String
        var isRunning: Bool { state.lowercased() == "running" }
    }

    private struct RawContainer: Decodable {
        struct Config: Decodable {
            struct Image: Decodable {
                var reference: String?
            }
            var id: String?
            var image: Image?
        }
        struct Status: Decodable {
            var state: String?
        }
        var id: String?
        var configuration: Config?
        var status: Status?
    }

    static func parseContainersJSON(_ json: String) -> [ParsedContainer]? {
        guard let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode([RawContainer].self, from: data) else {
            return nil
        }
        return raw.compactMap { item in
            guard let id = item.configuration?.id ?? item.id, !id.isEmpty else { return nil }
            let imageRef = item.configuration?.image?.reference ?? ""
            let state = item.status?.state ?? "unknown"
            return ParsedContainer(id: id, imageReference: imageRef, state: state)
        }
    }

    struct ParsedVolume: Sendable {
        var id: String
        var name: String
        var driver: String
        var format: String?
        var sizeInBytes: Int64
        var source: String?
    }

    private struct RawVolume: Decodable {
        struct Config: Decodable {
            var name: String?
            var driver: String?
            var format: String?
            var sizeInBytes: Int64?
            var source: String?
        }
        var id: String?
        var configuration: Config?
    }

    static func parseVolumesJSON(_ json: String) -> [ParsedVolume]? {
        guard let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode([RawVolume].self, from: data) else {
            return nil
        }
        return raw.compactMap { item in
            let id = item.id ?? item.configuration?.name ?? ""
            guard !id.isEmpty else { return nil }
            return ParsedVolume(
                id: id,
                name: item.configuration?.name ?? id,
                driver: item.configuration?.driver ?? "local",
                format: item.configuration?.format,
                sizeInBytes: item.configuration?.sizeInBytes ?? 0,
                source: item.configuration?.source
            )
        }
    }
}
