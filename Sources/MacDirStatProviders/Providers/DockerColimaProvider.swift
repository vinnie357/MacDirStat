import Foundation

/// Inspects Colima's Docker socket (`~/.colima/default/docker.sock`) and sparse Lima `datadisk`.
public struct DockerColimaProvider: StorageProviding, Sendable {
    public let kind: ProviderKind = .colimaDocker
    public var runner: any CommandRunning
    public var home: URL

    public init(
        runner: any CommandRunning = ProcessCommandRunner(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.runner = runner
        self.home = home
    }

    public func scan() async -> ProviderReport {
        let fm = FileManager.default
        let socketURL = home.appendingPathComponent(".colima/default/docker.sock")
        let socketExists = fm.fileExists(atPath: socketURL.path)
        let datadisks = discoverDatadisks(fileManager: fm)

        if !socketExists && datadisks.isEmpty {
            return .unavailable(
                .colimaDocker,
                note: "Colima socket (~/.colima/default/docker.sock) and Lima datadisk not found."
            )
        }

        var items: [StorageItem] = []
        var diskAllocatedTotal: Int64 = 0
        for diskURL in datadisks {
            let sizes = DiskSizing.fileSize(at: diskURL) ?? (0, 0)
            diskAllocatedTotal += sizes.allocated
            let displayPath = diskURL.path.replacingOccurrences(of: home.path, with: "~")
            items.append(StorageItem(
                id: "lima-disk:\(diskURL.path)",
                provider: .colimaDocker,
                name: displayPath,
                detail: "Sparse Lima VM disk (\(ByteParsing.format(sizes.allocated)) allocated / \(ByteParsing.format(sizes.apparent)) apparent). Note: docker prune does not shrink this file on host APFS.",
                allocatedBytes: sizes.allocated,
                apparentBytes: sizes.apparent,
                reclaimableBytes: 0,
                isActive: socketExists,
                isSafeToClean: false,
                cleanupAction: nil
            ))
        }

        var notes: [String] = []
        var dockerTotal: Int64 = 0
        var dockerReclaimable: Int64 = 0

        if socketExists {
            let dockerHost = "unix://\(socketURL.path)"
            let env = ["DOCKER_HOST": dockerHost]
            let (usedExecutable, dfOutcome) = await runDockerDf(environment: env, fileManager: fm)

            switch dfOutcome {
            case .success(let result):
                if result.succeeded {
                    let rows = Self.parseDockerDf(result.stdout)
                    for row in rows {
                        dockerTotal += row.sizeBytes
                        dockerReclaimable += row.reclaimableBytes
                        let (action, safe) = cleanupAction(
                            forType: row.type,
                            reclaimable: row.reclaimableBytes,
                            dockerExecutable: usedExecutable,
                            environment: env
                        )
                        let detail = "\(row.totalCount) total, \(row.activeCount) active, \(ByteParsing.format(row.reclaimableBytes)) reclaimable"
                        items.append(StorageItem(
                            id: "docker:\(row.type)",
                            provider: .colimaDocker,
                            name: "Docker \(row.type)",
                            detail: detail,
                            allocatedBytes: row.sizeBytes,
                            apparentBytes: row.sizeBytes,
                            reclaimableBytes: row.reclaimableBytes,
                            isActive: row.activeCount > 0,
                            isSafeToClean: safe,
                            cleanupAction: action
                        ))
                    }
                } else {
                    let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    let msg = err.isEmpty ? "docker system df exited \(result.exitCode)" : err
                    if datadisks.isEmpty {
                        return .unavailable(.colimaDocker, note: msg)
                    }
                    notes.append(msg)
                }
            case .failure(let error):
                let msg = "docker CLI unavailable: \(error)"
                if datadisks.isEmpty {
                    return .unavailable(.colimaDocker, note: msg)
                }
                notes.append(msg)
            }
        } else {
            notes.append("Colima socket not running; showing host Lima datadisk only.")
        }

        if !datadisks.isEmpty && dockerReclaimable > 0 {
            notes.append("docker prune frees space inside the VM but does not shrink the sparse Lima datadisk on host APFS.")
        }

        let totalBytes = datadisks.isEmpty ? dockerTotal : diskAllocatedTotal
        let summaryParts: [String] = [
            datadisks.isEmpty ? nil : "Lima disk \(ByteParsing.format(diskAllocatedTotal)) allocated",
            socketExists ? "Docker \(ByteParsing.format(dockerTotal)) (\(ByteParsing.format(dockerReclaimable)) reclaimable)" : "Colima stopped",
        ].compactMap { $0 }

        return ProviderReport(
            provider: .colimaDocker,
            title: ProviderKind.colimaDocker.displayName,
            summary: summaryParts.joined(separator: " • "),
            totalBytes: totalBytes,
            reclaimableBytes: dockerReclaimable,
            items: items,
            isAvailable: true,
            note: notes.isEmpty ? nil : notes.joined(separator: " ")
        )
    }

    private func runDockerDf(
        environment: [String: String],
        fileManager: FileManager
    ) async -> (String, Result<CommandResult, Error>) {
        let args = ["system", "df", "--format", "{{json .}}"]
        do {
            let res = try await runner.run(executable: "docker", arguments: args, environment: environment)
            return ("docker", .success(res))
        } catch CommandError.executableNotFound {
            let miseDocker = home
                .appendingPathComponent(".local/share/mise/installs/docker-cli/latest/docker/docker")
                .path
            if fileManager.fileExists(atPath: miseDocker) {
                do {
                    let res = try await runner.run(executable: miseDocker, arguments: args, environment: environment)
                    return (miseDocker, .success(res))
                } catch {
                    return (miseDocker, .failure(error))
                }
            }
            return ("docker", .failure(CommandError.executableNotFound("docker")))
        } catch {
            return ("docker", .failure(error))
        }
    }

    private func discoverDatadisks(fileManager: FileManager) -> [URL] {
        var found: [URL] = []
        let disksDir = home.appendingPathComponent(".colima/_lima/_disks")
        let direct = disksDir.appendingPathComponent("datadisk")
        if fileManager.fileExists(atPath: direct.path) {
            found.append(direct)
        }
        if let children = try? fileManager.contentsOfDirectory(
            at: disksDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children.sorted(by: { $0.path < $1.path }) {
                let candidate = child.appendingPathComponent("datadisk")
                if fileManager.fileExists(atPath: candidate.path) {
                    found.append(candidate)
                }
            }
        }
        return found
    }

    private func cleanupAction(
        forType type: String,
        reclaimable: Int64,
        dockerExecutable: String,
        environment: [String: String]
    ) -> (CleanupAction?, Bool) {
        guard reclaimable > 0 else { return (nil, false) }
        switch type {
        case "Images":
            return (
                .shellCommand(
                    executable: dockerExecutable,
                    arguments: ["image", "prune", "-a", "-f"],
                    environment: environment,
                    summary: "Prune unused Docker images in Colima (does not shrink Lima datadisk)"
                ),
                false
            )
        case "Containers":
            return (
                .shellCommand(
                    executable: dockerExecutable,
                    arguments: ["container", "prune", "-f"],
                    environment: environment,
                    summary: "Prune stopped Docker containers in Colima"
                ),
                false
            )
        case "Build Cache":
            return (
                .shellCommand(
                    executable: dockerExecutable,
                    arguments: ["builder", "prune", "-f"],
                    environment: environment,
                    summary: "Prune Docker build cache in Colima"
                ),
                true
            )
        default:
            // Leave Local Volumes untouched.
            return (nil, false)
        }
    }

    // MARK: - Parsing

    struct DfRow: Sendable {
        var type: String
        var totalCount: Int
        var activeCount: Int
        var sizeBytes: Int64
        var reclaimableBytes: Int64
    }

    private struct RawDockerDfLine: Decodable {
        var TypeName: String?
        var TotalCount: String?
        var Active: String?
        var Size: String?
        var Reclaimable: String?

        enum CodingKeys: String, CodingKey {
            case TypeName = "Type"
            case TotalCount
            case Active
            case Size
            case Reclaimable
        }
    }

    static func parseDockerDf(_ output: String) -> [DfRow] {
        let lines = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var rows: [DfRow] = []
        let decoder = JSONDecoder()

        for line in lines where line.hasPrefix("{") {
            guard let data = line.data(using: .utf8),
                  let raw = try? decoder.decode(RawDockerDfLine.self, from: data),
                  let type = raw.TypeName else {
                continue
            }
            rows.append(DfRow(
                type: type,
                totalCount: Int(raw.TotalCount ?? "") ?? 0,
                activeCount: Int(raw.Active ?? "") ?? 0,
                sizeBytes: ByteParsing.parse(raw.Size ?? "") ?? 0,
                reclaimableBytes: ByteParsing.parse(raw.Reclaimable ?? "") ?? 0
            ))
        }
        return rows
    }
}
