import Foundation
import Testing
@testable import MacDirStatProviders

// MARK: - Test doubles

/// Fake for the `CommandRunning` boundary. Zero live CLI calls.
final class FakeCommandRunner: CommandRunning, @unchecked Sendable {
    struct Call: Equatable {
        var key: String
        var environment: [String: String]
    }

    private let lock = NSLock()
    private var responses: [String: Result<CommandResult, Error>]
    private var recorded: [Call] = []

    init(_ responses: [String: Result<CommandResult, Error>] = [:]) {
        self.responses = responses
    }

    static func ok(_ stdout: String) -> Result<CommandResult, Error> {
        .success(CommandResult(exitCode: 0, stdout: stdout))
    }

    static func fail(_ code: Int32 = 1, _ stderr: String = "") -> Result<CommandResult, Error> {
        .success(CommandResult(exitCode: code, stdout: "", stderr: stderr))
    }

    static func missing(_ name: String) -> Result<CommandResult, Error> {
        .failure(CommandError.executableNotFound(name))
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    var keys: [String] { calls.map(\.key) }

    func run(executable: String, arguments: [String], environment: [String: String]) async throws -> CommandResult {
        let key = ([executable] + arguments).joined(separator: " ")
        let response: Result<CommandResult, Error>? = lock.withLock {
            recorded.append(Call(key: key, environment: environment))
            return responses[key]
        }
        guard let response else { throw CommandError.executableNotFound(executable) }
        return try response.get()
    }
}

struct StubProvider: StorageProviding {
    var kind: ProviderKind
    var report: ProviderReport
    func scan() async -> ProviderReport { report }
}

final class FakeTrasher: Trashing, @unchecked Sendable {
    private let lock = NSLock()
    private var trashed: [String] = []
    var trashedPaths: [String] {
        lock.withLock { trashed }
    }

    func trash(_ url: URL) throws -> URL? {
        lock.withLock {
            trashed.append(url.path)
            return URL(fileURLWithPath: "/Users/test/.Trash/\(url.lastPathComponent)")
        }
    }
}

// MARK: - Helpers

private func makeTempDir(_ label: String = "providers") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("mac-dirstat-\(label)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}

private func touch(_ url: URL, bytes: Int = 0) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(count: bytes).write(to: url)
}

private func mkdir(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

/// Creates a sparse file: `apparent` bytes long with minimal blocks allocated.
private func makeSparseFile(_ url: URL, apparent: Int) throws {
    try mkdir(url.deletingLastPathComponent())
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: UInt64(apparent))
    try handle.close()
}

// MARK: - Byte parsing

@Suite struct ByteParsingTests {
    @Test func parsesDockerAndAppleSizes() {
        #expect(ByteParsing.parse("0B") == 0)
        #expect(ByteParsing.parse("0 B") == 0)
        #expect(ByteParsing.parse("495.7MB") == 495_700_000)
        #expect(ByteParsing.parse("12.83GB") == 12_830_000_000)
        #expect(ByteParsing.parse("30.3 MB") == 30_300_000)
        #expect(ByteParsing.parse("160.95 GB (99%)") == 160_950_000_000)
        #expect(ByteParsing.parse("8.968GB (69%)") == 8_968_000_000)
        #expect(ByteParsing.parse("1.5kB") == 1_500)
        #expect(ByteParsing.parse("1GiB") == 1_073_741_824)
        #expect(ByteParsing.parse("2.5 TB") == 2_500_000_000_000)
    }

    @Test func rejectsGarbageAndEmpty() {
        #expect(ByteParsing.parse("") == nil)
        #expect(ByteParsing.parse("   ") == nil)
        #expect(ByteParsing.parse("abc") == nil)
        #expect(ByteParsing.parse("12") == nil)
    }
}

// MARK: - Apple container

@Suite struct AppleContainerProviderTests {
    static let dfJSON = """
        {
          "containers" : { "active" : 1, "reclaimable" : 0, "sizeInBytes" : 2084597760, "total" : 2 },
          "images" : { "active" : 1, "reclaimable" : 400000000, "sizeInBytes" : 600000000, "total" : 6 },
          "volumes" : { "active" : 0, "reclaimable" : 100, "sizeInBytes" : 100, "total" : 1 }
        }
        """

    static let imagesJSON = """
        [
          {
            "configuration": {
              "creationDate": "2026-06-27T00:22:22Z",
              "descriptor": { "digest": "sha256:aaaa1111aaaa1111", "size": 375 },
              "name": "docker.io/library/postgres:17.6"
            },
            "id": "aaaa1111aaaa1111",
            "variants": [{ "size": 100000000 }]
          },
          {
            "configuration": {
              "creationDate": "2026-10-23T00:55:29Z",
              "descriptor": { "digest": "sha256:bbbb2222bbbb2222", "size": 375 },
              "name": "awman-council-smoke-claude:latest"
            },
            "id": "bbbb2222bbbb2222",
            "variants": [{ "size": 208600000 }]
          },
          {
            "configuration": {
              "creationDate": "2026-10-24T00:55:29Z",
              "descriptor": { "digest": "sha256:cccc3333cccc3333", "size": 375 },
              "name": "awman-council-smoke-claude:latest"
            },
            "id": "cccc3333cccc3333",
            "variants": [{ "size": 208700000 }]
          },
          {
            "configuration": {
              "creationDate": "2026-10-24T00:55:29Z",
              "descriptor": { "digest": "sha256:dddd4444dddd4444", "size": 375 },
              "name": "claude-worker:v1"
            },
            "id": "dddd4444dddd4444",
            "variants": [{ "size": 300000000 }]
          },
          {
            "configuration": {
              "creationDate": "2026-10-24T00:55:29Z",
              "descriptor": { "digest": "sha256:eeee5555eeee5555", "size": 375 },
              "name": "localhost/awman-x:latest"
            },
            "id": "eeee5555eeee5555",
            "variants": [{ "size": 1200000000 }]
          },
          {
            "configuration": {
              "creationDate": "2026-10-24T00:55:29Z",
              "descriptor": { "digest": "sha256:ffff6666ffff6666", "size": 375 },
              "name": "alpine:3"
            },
            "id": "ffff6666ffff6666",
            "variants": [{ "size": 7800000 }]
          }
        ]
        """

    static let containersJSON = """
        [
          {
            "configuration": {
              "id": "ungnarl-postgres",
              "image": { "reference": "docker.io/library/postgres:17.6" }
            },
            "status": { "state": "running" }
          },
          {
            "configuration": {
              "id": "old-job",
              "image": { "reference": "alpine:3" }
            },
            "status": { "state": "stopped" }
          }
        ]
        """

    static func volumesJSON(source: String) -> String {
        """
        [
          {
            "configuration": {
              "creationDate": "2026-02-02T00:34:18Z",
              "driver": "local",
              "format": "ext4",
              "name": "pbs-backups",
              "sizeInBytes": 549755813888,
              "source": "\(source)"
            },
            "id": "pbs-backups"
          }
        ]
        """
    }

    static func happyRunner(volumeSource: String = "/nonexistent/volume.img") -> FakeCommandRunner {
        FakeCommandRunner([
            "container system df --format json": FakeCommandRunner.ok(dfJSON),
            "container image ls --format json": FakeCommandRunner.ok(imagesJSON),
            "container ls --all --format json": FakeCommandRunner.ok(containersJSON),
            "container volume ls --format json": FakeCommandRunner.ok(volumesJSON(source: volumeSource)),
        ])
    }

    @Test func missingBinaryIsUnavailable() async {
        let runner = FakeCommandRunner(["container system df --format json": FakeCommandRunner.missing("container")])
        let report = await AppleContainerProvider(runner: runner).scan()
        #expect(report.isAvailable == false)
        #expect(report.provider == .appleContainer)
        #expect(report.note?.contains("container") == true)
        #expect(report.items.isEmpty)
    }

    @Test func stoppedServiceIsUnavailableAndMentionsStart() async {
        let runner = FakeCommandRunner([
            "container system df --format json": FakeCommandRunner.fail(1, "Error: failed to connect to apiserver"),
        ])
        let report = await AppleContainerProvider(runner: runner).scan()
        #expect(report.isAvailable == false)
        #expect(report.note?.contains("container system start") == true)
    }

    @Test func emptyStoreReportsZeroes() async {
        let emptyDf = """
            {"containers":{"active":0,"reclaimable":0,"sizeInBytes":0,"total":0},
             "images":{"active":0,"reclaimable":0,"sizeInBytes":0,"total":0},
             "volumes":{"active":0,"reclaimable":0,"sizeInBytes":0,"total":0}}
            """
        let runner = FakeCommandRunner([
            "container system df --format json": FakeCommandRunner.ok(emptyDf),
            "container image ls --format json": FakeCommandRunner.ok("[]"),
            "container ls --all --format json": FakeCommandRunner.ok("[]"),
            "container volume ls --format json": FakeCommandRunner.ok("[]"),
        ])
        let report = await AppleContainerProvider(runner: runner).scan()
        #expect(report.isAvailable)
        #expect(report.items.isEmpty)
        #expect(report.totalBytes == 0)
        #expect(report.reclaimableBytes == 0)
    }

    @Test func totalsComeFromSystemDf() async {
        let report = await AppleContainerProvider(runner: Self.happyRunner()).scan()
        #expect(report.isAvailable)
        #expect(report.totalBytes == 600_000_000 + 2_084_597_760 + 100)
        #expect(report.reclaimableBytes == 400_000_100)
    }

    @Test func tagsAwmanImagesAndMatchesExactPattern() async {
        for ref in [
            "awman-x:latest", "localhost/awman-x:latest", "claude-worker:v1",
            "apple-slicer-claude-worker:1", "flame-runner-claude:2", "altana-core-ci:latest",
            "altana-ci:1",
        ] {
            #expect(AppleContainerProvider.isAwmanImage(ref), "\(ref)")
        }
        for ref in [
            "alpine:3", "docker.io/library/postgres:17.6", "apple-slicer:latest",
            "my-awman-x:1", "altana-core:ci", "altana-dev:latest",
        ] {
            #expect(!AppleContainerProvider.isAwmanImage(ref), "\(ref)")
        }

        let report = await AppleContainerProvider(runner: Self.happyRunner()).scan()
        let images = report.items.filter { $0.id.hasPrefix("image:") }
        #expect(images.count == 6)
        let awman = images.filter { $0.detail.contains("awman") }.map(\.name).sorted()
        #expect(awman == [
            "awman-council-smoke-claude:latest",
            "awman-council-smoke-claude:latest",
            "claude-worker:v1",
            "localhost/awman-x:latest",
        ])
    }

    @Test func duplicateNameTagRowsStayDistinctByDigest() async {
        let report = await AppleContainerProvider(runner: Self.happyRunner()).scan()
        let dupes = report.items.filter { $0.name == "awman-council-smoke-claude:latest" }
        #expect(dupes.count == 2)
        #expect(Set(dupes.map(\.id)).count == 2)
        #expect(dupes.allSatisfy { $0.detail.contains("duplicate") })
    }

    @Test func awmanImagesGetTargetedRemoveActionAndActiveOnesDoNot() async {
        let report = await AppleContainerProvider(runner: Self.happyRunner()).scan()

        let claude = report.items.first { $0.name == "claude-worker:v1" }
        #expect(claude?.isSafeToClean == true)
        #expect(claude?.reclaimableBytes == 300_000_000)
        guard case .shellCommand(let exe, let args, _, _)? = claude?.cleanupAction else {
            Issue.record("expected targeted shell command action")
            return
        }
        #expect(exe == "container")
        #expect(args == ["image", "rm", "claude-worker:v1"])

        let postgres = report.items.first { $0.name == "docker.io/library/postgres:17.6" }
        #expect(postgres?.isActive == true)
        #expect(postgres?.cleanupAction == nil)
        #expect(postgres?.reclaimableBytes == 0)

        let alpine = report.items.first { $0.name == "alpine:3" }
        #expect(alpine?.isActive == false)
        #expect(alpine?.cleanupAction == nil)
        #expect(alpine?.detail.contains("old-job") == true)
    }

    @Test func neverGeneratesAllOrPruneCleanupCommands() async {
        let report = await AppleContainerProvider(runner: Self.happyRunner()).scan()
        for item in report.items {
            guard case .shellCommand(_, let args, _, _)? = item.cleanupAction else { continue }
            #expect(!args.contains("--all"))
            #expect(!args.contains("-a"))
            #expect(!args.contains("prune"))
            #expect(args.first == "image" || args.first == "rm")
        }
    }

    @Test func scanOnlyRunsReadOnlyCommands() async {
        let runner = Self.happyRunner()
        _ = await AppleContainerProvider(runner: runner).scan()
        #expect(Set(runner.keys) == [
            "container system df --format json",
            "container image ls --format json",
            "container ls --all --format json",
            "container volume ls --format json",
        ])
    }

    @Test func volumesReportSparseAllocatedVersusApparentAndNeverOfferDelete() async throws {
        let dir = try makeTempDir("vol")
        defer { try? FileManager.default.removeItem(at: dir) }
        let img = dir.appendingPathComponent("volume.img")
        try makeSparseFile(img, apparent: 8 * 1024 * 1024)
        let report = await AppleContainerProvider(runner: Self.happyRunner(volumeSource: img.path)).scan()
        let volume = try #require(report.items.first { $0.id == "volume:pbs-backups" })
        #expect(volume.apparentBytes == 549_755_813_888)
        #expect(volume.allocatedBytes < 8 * 1024 * 1024)
        #expect(volume.cleanupAction == nil)
        #expect(volume.isSafeToClean == false)
    }

    @Test func stoppedContainerGetsTargetedRmRunningDoesNot() async {
        let report = await AppleContainerProvider(runner: Self.happyRunner()).scan()
        let pg = report.items.first { $0.id == "container:ungnarl-postgres" }
        let old = report.items.first { $0.id == "container:old-job" }
        #expect(pg?.isActive == true)
        #expect(pg?.cleanupAction == nil)
        #expect(old?.isActive == false)
        #expect(old?.isSafeToClean == false)
        guard case .shellCommand(_, let args, _, _)? = old?.cleanupAction else {
            Issue.record("expected targeted rm for stopped container")
            return
        }
        #expect(args == ["rm", "old-job"])
    }
}

// MARK: - Docker / Colima

@Suite struct DockerColimaProviderTests {
    static let dfJSONLines = """
        {"Active":"2","Reclaimable":"8.968GB (69%)","Size":"12.83GB","TotalCount":"17","Type":"Images"}
        {"Active":"4","Reclaimable":"495.7MB (99%)","Size":"497.1MB","TotalCount":"5","Type":"Containers"}
        {"Active":"0","Reclaimable":"2.755GB (100%)","Size":"2.755GB","TotalCount":"19","Type":"Local Volumes"}
        {"Active":"0","Reclaimable":"0B","Size":"0B","TotalCount":"0","Type":"Build Cache"}
        """

    static let dfCommandKey = "docker system df --format {{json .}}"

    static func makeHome(socket: Bool, datadisk: Bool) throws -> URL {
        let home = try makeTempDir("colima")
        if socket { try touch(home.appendingPathComponent(".colima/default/docker.sock")) }
        if datadisk {
            try makeSparseFile(
                home.appendingPathComponent(".colima/_lima/_disks/colima/datadisk"),
                apparent: 4 * 1024 * 1024
            )
        }
        return home
    }

    @Test func notInstalledAndNotRunningIsUnavailable() async throws {
        let home = try Self.makeHome(socket: false, datadisk: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let report = await DockerColimaProvider(runner: runner, home: home).scan()
        #expect(report.isAvailable == false)
        #expect(report.note?.contains("docker.sock") == true)
        #expect(runner.calls.isEmpty)
    }

    @Test func parsesDockerSystemDfJsonLinesWithColimaSocket() async throws {
        let home = try Self.makeHome(socket: true, datadisk: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner([Self.dfCommandKey: FakeCommandRunner.ok(Self.dfJSONLines)])
        let report = await DockerColimaProvider(runner: runner, home: home).scan()
        #expect(report.isAvailable)
        let images = try #require(report.items.first { $0.id == "docker:Images" })
        #expect(images.allocatedBytes == 12_830_000_000)
        #expect(images.reclaimableBytes == 8_968_000_000)
        let volumes = try #require(report.items.first { $0.id == "docker:Local Volumes" })
        #expect(volumes.allocatedBytes == 2_755_000_000)
        #expect(volumes.cleanupAction == nil)
        #expect(report.items.first { $0.id == "docker:Build Cache" }?.allocatedBytes == 0)
        let socket = home.appendingPathComponent(".colima/default/docker.sock").path
        #expect(runner.calls.first?.environment["DOCKER_HOST"] == "unix://\(socket)")
    }

    @Test func datadiskReportsAllocatedVsApparentAndWarnsPruneDoesNotShrink() async throws {
        let home = try Self.makeHome(socket: true, datadisk: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner([Self.dfCommandKey: FakeCommandRunner.ok(Self.dfJSONLines)])
        let report = await DockerColimaProvider(runner: runner, home: home).scan()
        let disk = try #require(report.items.first { $0.id.hasPrefix("lima-disk:") })
        #expect(disk.apparentBytes == 4 * 1024 * 1024)
        #expect(disk.allocatedBytes < disk.apparentBytes)
        #expect(disk.detail.contains("does not shrink"))
        #expect(disk.cleanupAction == nil)
        #expect(report.totalBytes == disk.allocatedBytes)
    }

    @Test func prunableDockerItemsGetTargetedActions() async throws {
        let home = try Self.makeHome(socket: true, datadisk: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner([Self.dfCommandKey: FakeCommandRunner.ok(Self.dfJSONLines)])
        let report = await DockerColimaProvider(runner: runner, home: home).scan()
        guard case .shellCommand(let exe, let args, let env, _)? =
            report.items.first(where: { $0.id == "docker:Images" })?.cleanupAction else {
            Issue.record("expected image prune action")
            return
        }
        #expect(exe == "docker")
        #expect(args == ["image", "prune", "-a", "-f"])
        #expect(env["DOCKER_HOST"]?.hasSuffix("docker.sock") == true)
    }

    @Test func fallsBackToMiseDockerBinary() async throws {
        let home = try Self.makeHome(socket: true, datadisk: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let mise = home.appendingPathComponent(".local/share/mise/installs/docker-cli/latest/docker/docker")
        try touch(mise)
        let runner = FakeCommandRunner([
            Self.dfCommandKey: FakeCommandRunner.missing("docker"),
            "\(mise.path) system df --format {{json .}}": FakeCommandRunner.ok(Self.dfJSONLines),
        ])
        let report = await DockerColimaProvider(runner: runner, home: home).scan()
        #expect(report.isAvailable)
        #expect(report.items.contains { $0.id == "docker:Images" })
    }

    @Test func socketWithoutDockerCliStillReportsDatadisk() async throws {
        let home = try Self.makeHome(socket: true, datadisk: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner([Self.dfCommandKey: FakeCommandRunner.missing("docker")])
        let report = await DockerColimaProvider(runner: runner, home: home).scan()
        #expect(report.isAvailable)
        #expect(report.items.count == 1)
        #expect(report.note?.contains("docker") == true)
    }

    @Test func stoppedColimaStillReportsDatadisk() async throws {
        let home = try Self.makeHome(socket: false, datadisk: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let report = await DockerColimaProvider(runner: runner, home: home).scan()
        #expect(report.isAvailable)
        #expect(report.items.count == 1)
        #expect(report.items[0].isActive == false)
        #expect(runner.calls.isEmpty)
    }

    @Test func dockerDfFailureBecomesUnavailableWhenNoDisk() async throws {
        let home = try Self.makeHome(socket: true, datadisk: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner([
            Self.dfCommandKey: FakeCommandRunner.fail(1, "Cannot connect to the Docker daemon"),
        ])
        let report = await DockerColimaProvider(runner: runner, home: home).scan()
        #expect(report.isAvailable == false)
        #expect(report.note?.contains("Cannot connect") == true)
    }
}

// MARK: - VM storage

@Suite struct VMStorageProviderTests {
    @Test func missingPathsGiveEmptyAvailableReport() async throws {
        let home = try makeTempDir("vm")
        defer { try? FileManager.default.removeItem(at: home) }
        let report = await VMStorageProvider(home: home).scan()
        #expect(report.isAvailable)
        #expect(report.items.isEmpty)
        #expect(report.totalBytes == 0)
    }

    @Test func reportsAllocatedVersusApparentForSparseImages() async throws {
        let home = try makeTempDir("vm")
        defer { try? FileManager.default.removeItem(at: home) }
        try makeSparseFile(home.appendingPathComponent(".colima/_lima/colima/diffdisk"), apparent: 6 * 1024 * 1024)
        try touch(home.appendingPathComponent("Library/Application Support/com.docker.sandboxes/vm/disk.img"), bytes: 8192)
        try touch(home.appendingPathComponent(".orbstack/data/data.img"), bytes: 4096)
        let report = await VMStorageProvider(home: home).scan()
        let lima = try #require(report.items.first { $0.name == "~/.colima/_lima" })
        #expect(lima.apparentBytes == 6 * 1024 * 1024)
        #expect(lima.allocatedBytes < lima.apparentBytes)
        let sandboxes = try #require(report.items.first { $0.name.hasSuffix("com.docker.sandboxes") })
        #expect(sandboxes.allocatedBytes >= 8192)
        #expect(report.items.contains { $0.name == "~/.orbstack" })
        #expect(report.items.allSatisfy { $0.cleanupAction == nil && !$0.isSafeToClean })
        #expect(report.totalBytes == report.items.map(\.allocatedBytes).reduce(0, +))
    }
}

// MARK: - Dev cache classifier

@Suite struct DevCacheClassifierTests {
    func classify(_ path: String) -> DevCacheKind? {
        DevCacheClassifier.classify(url: URL(fileURLWithPath: path))
    }

    @Test func alwaysCacheNames() {
        #expect(classify("/p/a/.zig-cache") == .zigCache)
        #expect(classify("/p/a/zig-out") == .zigOut)
        #expect(classify("/p/a/node_modules") == .nodeModules)
        #expect(classify("/p/a/.elixir_ls") == .elixirLS)
        #expect(classify("/p/a/cargo-target") == .cargoTarget)
        #expect(classify("/p/a/cargo-target-release") == .cargoTarget)
        #expect(classify("/p/a/src") == nil)
        #expect(classify("/p/a/targets") == nil)
    }

    @Test func targetRequiresCargoTomlOrLocalState() throws {
        let dir = try makeTempDir("classify")
        defer { try? FileManager.default.removeItem(at: dir) }
        try mkdir(dir.appendingPathComponent("rust/target"))
        try touch(dir.appendingPathComponent("rust/Cargo.toml"))
        try mkdir(dir.appendingPathComponent("plain/target"))
        #expect(DevCacheClassifier.classify(url: dir.appendingPathComponent("rust/target")) == .cargoTarget)
        #expect(DevCacheClassifier.classify(url: dir.appendingPathComponent("plain/target")) == nil)
        #expect(classify("/Users/x/.local/state/awman/run1/target") == .cargoTarget)
    }

    @Test func buildAndDepsRequireMixExs() throws {
        let dir = try makeTempDir("classify")
        defer { try? FileManager.default.removeItem(at: dir) }
        try touch(dir.appendingPathComponent("ex/mix.exs"))
        try mkdir(dir.appendingPathComponent("ex/_build"))
        try mkdir(dir.appendingPathComponent("ex/deps"))
        try mkdir(dir.appendingPathComponent("other/_build"))
        try mkdir(dir.appendingPathComponent("other/deps"))
        try touch(dir.appendingPathComponent("rust/Cargo.toml"))
        try mkdir(dir.appendingPathComponent("rust/deps"))
        #expect(DevCacheClassifier.classify(url: dir.appendingPathComponent("ex/_build")) == .mixBuild)
        #expect(DevCacheClassifier.classify(url: dir.appendingPathComponent("ex/deps")) == .mixDeps)
        #expect(DevCacheClassifier.classify(url: dir.appendingPathComponent("other/_build")) == nil)
        #expect(DevCacheClassifier.classify(url: dir.appendingPathComponent("other/deps")) == nil)
        #expect(DevCacheClassifier.classify(url: dir.appendingPathComponent("rust/deps")) == nil)
    }

    @Test func tmpCachesAreDirectChildrenOfPrivateTmp() {
        #expect(classify("/private/tmp/altana-zig-cache") == .zigCache)
        #expect(classify("/private/tmp/build-cache") == .tmpCache)
        #expect(classify("/tmp/build-cache") == .tmpCache)
        #expect(classify("/private/tmp") == nil)
        #expect(classify("/private/tmp/x/y-cache") == nil)
        #expect(classify("/private/tmp/cachey") == nil)
        #expect(classify("/Users/x/foo-cache") == nil)
    }

    @Test func claudeScratchpadMatchesOnlyWholeScratchpadDir() {
        #expect(classify("/private/tmp/claude-501/abc123/scratchpad") == .claudeScratchpad)
        #expect(classify("/private/tmp/claude-501/abc123") == nil)
        #expect(classify("/private/tmp/claude-501/abc123/scratchpad/sub") == nil)
    }
}

// MARK: - Dev cache provider

@Suite struct DevCacheProviderTests {
    @Test func findsOnlyManifestGatedCachesAndPrunesDescent() async throws {
        let root = try makeTempDir("caches")
        defer { try? FileManager.default.removeItem(at: root) }
        try touch(root.appendingPathComponent("rust/Cargo.toml"))
        try touch(root.appendingPathComponent("rust/target/debug/big"), bytes: 4096)
        try touch(root.appendingPathComponent("notrust/target/x"), bytes: 4096)
        try touch(root.appendingPathComponent("ex/mix.exs"))
        try touch(root.appendingPathComponent("ex/_build/dev/x"), bytes: 4096)
        try touch(root.appendingPathComponent("ex/deps/dep/x"), bytes: 4096)
        try touch(root.appendingPathComponent("web/node_modules/pkg/node_modules/inner/x"), bytes: 4096)
        try touch(root.appendingPathComponent("zig/.zig-cache/o/x"), bytes: 4096)

        let report = await DevCacheProvider(roots: [root], minBytes: 0, includeTmp: false).scan()
        let rel = report.items.map { $0.id.replacingOccurrences(of: root.path + "/", with: "") }.sorted()
        #expect(rel == ["ex/_build", "ex/deps", "rust/target", "web/node_modules", "zig/.zig-cache"])
        #expect(report.totalBytes == report.items.map(\.allocatedBytes).reduce(0, +))
        #expect(report.reclaimableBytes == report.totalBytes)
        for item in report.items {
            #expect(item.isSafeToClean)
            #expect(item.cleanupAction == .trashPath(item.id))
        }
    }

    @Test func minBytesFiltersSmallCaches() async throws {
        let root = try makeTempDir("caches")
        defer { try? FileManager.default.removeItem(at: root) }
        try touch(root.appendingPathComponent("a/node_modules/x"), bytes: 10)
        try touch(root.appendingPathComponent("b/node_modules/x"), bytes: 200_000)
        let report = await DevCacheProvider(roots: [root], minBytes: 100_000, includeTmp: false).scan()
        #expect(report.items.count == 1)
        #expect(report.items[0].id.hasSuffix("b/node_modules"))
    }

    @Test func missingAndEmptyRootsAreHandledCleanly() async throws {
        let empty = try makeTempDir("caches")
        defer { try? FileManager.default.removeItem(at: empty) }
        let report = await DevCacheProvider(
            roots: [empty, URL(fileURLWithPath: "/nonexistent/root")],
            minBytes: 0,
            includeTmp: false
        ).scan()
        #expect(report.isAvailable)
        #expect(report.items.isEmpty)
    }

    @Test func itemsAreSortedByAllocatedSizeDescending() async throws {
        let root = try makeTempDir("caches")
        defer { try? FileManager.default.removeItem(at: root) }
        try touch(root.appendingPathComponent("a/node_modules/x"), bytes: 10_000)
        try touch(root.appendingPathComponent("b/node_modules/x"), bytes: 900_000)
        let report = await DevCacheProvider(roots: [root], minBytes: 0, includeTmp: false).scan()
        #expect(report.items.map(\.allocatedBytes) == report.items.map(\.allocatedBytes).sorted(by: >))
        #expect(report.items.first?.id.hasSuffix("b/node_modules") == true)
    }
}

// MARK: - Git worktrees

@Suite struct GitWorktreeProviderTests {
    @Test func discoversBothWorktreeLayouts() async throws {
        let home = try makeTempDir("wt")
        defer { try? FileManager.default.removeItem(at: home) }
        try touch(home.appendingPathComponent("github/worktrees/alpha/.git"), bytes: 10)
        try touch(home.appendingPathComponent("github/repoA/.worktrees/beta/.git"), bytes: 10)
        try mkdir(home.appendingPathComponent("github/worktrees/not-a-worktree"))
        let found = GitWorktreeProvider.discover(home: home)
            .map { $0.path.replacingOccurrences(of: home.path, with: "") }
            .sorted()
        #expect(found == ["/github/repoA/.worktrees/beta", "/github/worktrees/alpha"])
    }

    @Test func missingGithubDirReturnsEmptyReport() async throws {
        let home = try makeTempDir("wt")
        defer { try? FileManager.default.removeItem(at: home) }
        let report = await GitWorktreeProvider(runner: FakeCommandRunner(), home: home).scan()
        #expect(report.isAvailable)
        #expect(report.items.isEmpty)
    }

    @Test func reportsBranchAndDirtyStateReadOnly() async throws {
        let home = try makeTempDir("wt")
        defer { try? FileManager.default.removeItem(at: home) }
        let alpha = home.appendingPathComponent("github/worktrees/alpha")
        let beta = home.appendingPathComponent("github/repoA/.worktrees/beta")
        try touch(alpha.appendingPathComponent(".git"), bytes: 10)
        try touch(alpha.appendingPathComponent("src.txt"), bytes: 5000)
        try touch(beta.appendingPathComponent(".git"), bytes: 10)
        let runner = FakeCommandRunner([
            "git -C \(alpha.path) rev-parse --abbrev-ref HEAD": FakeCommandRunner.ok("feat/x\n"),
            "git -C \(alpha.path) status --porcelain": FakeCommandRunner.ok(" M a.swift\n?? b\n"),
            "git -C \(beta.path) rev-parse --abbrev-ref HEAD": FakeCommandRunner.ok("fix/y\n"),
            "git -C \(beta.path) status --porcelain": FakeCommandRunner.ok(""),
        ])
        let report = await GitWorktreeProvider(runner: runner, home: home).scan()
        let a = try #require(report.items.first { $0.id == alpha.path })
        let b = try #require(report.items.first { $0.id == beta.path })
        #expect(a.detail.contains("feat/x") && a.detail.contains("2 changed"))
        #expect(a.isActive)
        #expect(!a.isSafeToClean)
        #expect(b.detail.contains("fix/y") && b.detail.contains("clean"))
        #expect(!b.isActive)
        #expect(report.items.allSatisfy { !$0.isSafeToClean && $0.cleanupAction == nil })
        #expect(runner.keys.allSatisfy {
            $0.hasPrefix("git -C ") && ($0.hasSuffix("--abbrev-ref HEAD") || $0.hasSuffix("status --porcelain"))
        })
        #expect(report.items.first?.id == alpha.path)
    }

    @Test func gitFailureStillListsWorktreeAsActive() async throws {
        let home = try makeTempDir("wt")
        defer { try? FileManager.default.removeItem(at: home) }
        let alpha = home.appendingPathComponent("github/worktrees/alpha")
        try touch(alpha.appendingPathComponent(".git"), bytes: 10)
        let report = await GitWorktreeProvider(runner: FakeCommandRunner(), home: home).scan()
        #expect(report.items.count == 1)
        #expect(report.items[0].detail.contains("unknown"))
        #expect(report.items[0].isActive)
    }
}

// MARK: - APFS snapshots

@Suite struct APFSSnapshotProviderTests {
    static let tmutilOutput = """
        Snapshots for volume group containing disk /:
        com.apple.os.update-182F06D70C9D02A9A9077E3BC880E61BFCEE97BDF8F6804B657B29E28EBBCDF0
        com.apple.os.update-MSUPrepareUpdate
        com.apple.TimeMachine.2026-11-20-101500.local
        """

    static let volume = VolumeInfo(
        mountPoint: "/System/Volumes/Data",
        totalBytes: 1_000,
        availableBytes: 100,
        importantAvailableBytes: 300,
        opportunisticAvailableBytes: 200,
        usedBytes: 900
    )

    @Test func parsesSnapshotNamesSkippingHeader() {
        let names = APFSSnapshotProvider.parseSnapshots(Self.tmutilOutput)
        #expect(names.count == 3)
        #expect(names.last == "com.apple.TimeMachine.2026-11-20-101500.local")
        #expect(APFSSnapshotProvider.parseSnapshots("").isEmpty)
        #expect(APFSSnapshotProvider.parseSnapshots("Snapshots for volume group containing disk /:\n").isEmpty)
    }

    @Test func computesUsedFreeAndPurgeable() async {
        let runner = FakeCommandRunner(["tmutil listlocalsnapshots /": FakeCommandRunner.ok(Self.tmutilOutput)])
        let provider = APFSSnapshotProvider(runner: runner, volumeReader: { Self.volume })
        let report = await provider.scan()
        #expect(report.isAvailable)
        #expect(report.totalBytes == 900)
        #expect(report.reclaimableBytes == 200)
        let volItem = report.items.first { $0.id == "volume:/System/Volumes/Data" }
        #expect(volItem?.allocatedBytes == 900)
        #expect(volItem?.apparentBytes == 1_000)
        #expect(volItem?.detail.contains("purgeable") == true)
        let info = await provider.volumeInfo()
        #expect(info?.purgeableBytes == 200)
        #expect(info?.snapshots.count == 3)
    }

    @Test func onlyTimeMachineSnapshotsGetDeleteActions() async {
        let runner = FakeCommandRunner(["tmutil listlocalsnapshots /": FakeCommandRunner.ok(Self.tmutilOutput)])
        let report = await APFSSnapshotProvider(runner: runner, volumeReader: { Self.volume }).scan()
        let snapshots = report.items.filter { $0.id.hasPrefix("snapshot:") }
        #expect(snapshots.count == 3)
        let tm = snapshots.first { $0.name.contains("TimeMachine") }
        guard case .shellCommand(let exe, let args, _, _)? = tm?.cleanupAction else {
            Issue.record("expected tmutil action")
            return
        }
        #expect(exe == "tmutil")
        #expect(args == ["deletelocalsnapshots", "2026-11-20-101500"])
        let os = snapshots.filter { $0.name.hasPrefix("com.apple.os.update") }
        #expect(os.count == 2)
        #expect(os.allSatisfy { $0.cleanupAction == nil && !$0.isSafeToClean })
    }

    @Test func tmutilFailureStillReportsVolume() async {
        let runner = FakeCommandRunner(["tmutil listlocalsnapshots /": FakeCommandRunner.fail(1, "boom")])
        let report = await APFSSnapshotProvider(runner: runner, volumeReader: { Self.volume }).scan()
        #expect(report.isAvailable)
        #expect(report.items.count == 1)
        #expect(report.note?.contains("tmutil") == true)
    }

    @Test func noVolumeAndNoTmutilIsUnavailable() async {
        let runner = FakeCommandRunner(["tmutil listlocalsnapshots /": FakeCommandRunner.missing("tmutil")])
        let report = await APFSSnapshotProvider(runner: runner, volumeReader: { nil }).scan()
        #expect(report.isAvailable == false)
    }

    @Test func liveVolumeReaderReturnsPlausibleCapacity() throws {
        let info = try #require(APFSSnapshotProvider.readVolume(at: URL(fileURLWithPath: "/System/Volumes/Data")))
        #expect(info.totalBytes > 0)
        #expect(info.usedBytes == info.totalBytes - info.availableBytes)
        #expect(info.importantAvailableBytes >= 0)
    }
}

// MARK: - Safe delete

@Suite struct SafeDeleteServiceTests {
    let home = URL(fileURLWithPath: "/Users/tester")

    func service(
        dryRun: Bool = true,
        trasher: FakeTrasher = FakeTrasher(),
        runner: FakeCommandRunner = FakeCommandRunner(),
        log: URL? = nil
    ) -> SafeDeleteService {
        SafeDeleteService(
            dryRun: dryRun,
            home: home,
            logURL: log,
            trasher: trasher,
            runner: runner,
            clock: { Date(timeIntervalSince1970: 0) }
        )
    }

    @Test func defaultsToDryRun() {
        #expect(SafeDeleteService().dryRun)
    }

    @Test(arguments: [
        "/", "/System", "/System/Library/Foo", "/Library", "/Applications", "/Users", "/Users/tester",
        "/private", "/private/tmp", "/tmp", "/private/var", "/usr/bin", "/Users/tester/Library",
        "/Users/tester/Documents", "/Users/tester/", "", "relative/path",
    ])
    func refusesProtectedPaths(_ path: String) {
        let trasher = FakeTrasher()
        let outcome = service(dryRun: false, trasher: trasher).trash(path: path)
        guard case .refused = outcome else {
            Issue.record("\(path) was not refused: \(outcome)")
            return
        }
        #expect(trasher.trashedPaths.isEmpty)
    }

    @Test func dryRunTouchesNothingAndLogsNothing() throws {
        let dir = try makeTempDir("del")
        defer { try? FileManager.default.removeItem(at: dir) }
        let victim = dir.appendingPathComponent("victim/node_modules")
        try touch(victim.appendingPathComponent("x"), bytes: 10)
        let log = dir.appendingPathComponent("actions.log")
        let trasher = FakeTrasher()
        let outcome = service(dryRun: true, trasher: trasher, log: log).trash(path: victim.path)
        #expect(outcome == .dryRun("Move to Trash: \(victim.path)"))
        #expect(trasher.trashedPaths.isEmpty)
        #expect(FileManager.default.fileExists(atPath: victim.path))
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test func applyTrashesAndAppendsIsoTimestampedLogLine() throws {
        let dir = try makeTempDir("del")
        defer { try? FileManager.default.removeItem(at: dir) }
        let victim = dir.appendingPathComponent("victim")
        try touch(victim.appendingPathComponent("x"), bytes: 10)
        let log = dir.appendingPathComponent("state/mac-dirstat/actions.log")
        let trasher = FakeTrasher()
        let svc = service(dryRun: false, trasher: trasher, log: log)
        let outcome = svc.trash(path: victim.path)
        #expect(outcome == .trashed(path: victim.path, trashedTo: "/Users/test/.Trash/victim"))
        #expect(trasher.trashedPaths == [victim.path])
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.hasPrefix("1970-01-01T00:00:00Z trash \(victim.path)"))
        _ = svc.trash(path: victim.path)
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
    }

    @Test func missingPathFailsWithoutLogging() throws {
        let dir = try makeTempDir("del")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("actions.log")
        let outcome = service(dryRun: false, log: log).trash(path: dir.appendingPathComponent("nope").path)
        guard case .failed = outcome else {
            Issue.record("expected failure, got \(outcome)")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test func realTrasherMovesFileToTrash() throws {
        let dir = try makeTempDir("del")
        defer { try? FileManager.default.removeItem(at: dir) }
        let victim = dir.appendingPathComponent("trash-me.txt")
        try touch(victim, bytes: 3)
        let result = try #require(try FileManagerTrasher().trash(victim))
        defer { try? FileManager.default.removeItem(at: result) }
        #expect(!FileManager.default.fileExists(atPath: victim.path))
        #expect(FileManager.default.fileExists(atPath: result.path))
    }

    @Test func shellActionsAreAllowListed() async {
        let runner = FakeCommandRunner([
            "container image rm foo:latest": FakeCommandRunner.ok(""),
            "tmutil deletelocalsnapshots 2026-11-20-101500": FakeCommandRunner.ok(""),
        ])
        let svc = service(dryRun: false, runner: runner)
        func cmd(_ exe: String, _ args: [String]) -> CleanupAction {
            .shellCommand(executable: exe, arguments: args, environment: [:], summary: "s")
        }
        for refused in [
            cmd("container", ["rm", "--all"]),
            cmd("container", ["rm", "-f", "--all"]),
            cmd("container", ["prune"]),
            cmd("container", ["image", "prune", "--all"]),
            cmd("container", ["rm", "-a"]),
            cmd("rm", ["-rf", "/"]),
            cmd("sh", ["-c", "true"]),
            cmd("tmutil", ["deletelocalsnapshots", "/"]),
            cmd("docker", ["system", "prune", "-a", "-f", "--volumes"]),
        ] {
            let outcome = await svc.perform(refused)
            guard case .refused = outcome else {
                Issue.record("not refused: \(refused.preview) -> \(outcome)")
                continue
            }
        }
        #expect(runner.calls.isEmpty)
        let ran = await svc.perform(cmd("container", ["image", "rm", "foo:latest"]))
        #expect(ran == .executed("container image rm foo:latest", exitCode: 0))
        let tm = await svc.perform(cmd("tmutil", ["deletelocalsnapshots", "2026-11-20-101500"]))
        #expect(tm == .executed("tmutil deletelocalsnapshots 2026-11-20-101500", exitCode: 0))
    }

    @Test func shellActionsDryRunByDefault() async {
        let runner = FakeCommandRunner()
        let svc = service(dryRun: true, runner: runner)
        let outcome = await svc.perform(
            .shellCommand(executable: "container", arguments: ["image", "rm", "x:1"], environment: [:], summary: "s")
        )
        #expect(outcome == .dryRun("container image rm x:1"))
        #expect(runner.calls.isEmpty)
    }

    @Test func shellFailureIsReportedAndLogged() async throws {
        let dir = try makeTempDir("del")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("actions.log")
        let runner = FakeCommandRunner(["container image rm x:1": FakeCommandRunner.fail(1, "in use")])
        let outcome = await service(dryRun: false, runner: runner, log: log)
            .perform(.shellCommand(executable: "container", arguments: ["image", "rm", "x:1"], environment: [:], summary: "s"))
        #expect(outcome == .failed("container image rm x:1", reason: "exit 1: in use"))
        #expect(try String(contentsOf: log, encoding: .utf8).contains("exit=1"))
    }
}

// MARK: - Aggregator and formatter

@Suite struct StorageAggregatorTests {
    func report(_ kind: ProviderKind, total: Int64 = 0) -> ProviderReport {
        ProviderReport(
            provider: kind,
            title: kind.displayName,
            summary: "s",
            totalBytes: total,
            reclaimableBytes: total / 2,
            items: []
        )
    }

    @Test func returnsReportsInProviderOrder() async {
        let aggregator = StorageAggregator(providers: [
            StubProvider(kind: .apfsSnapshots, report: report(.apfsSnapshots)),
            StubProvider(kind: .appleContainer, report: report(.appleContainer)),
            StubProvider(kind: .devCaches, report: report(.devCaches)),
        ])
        let reports = await aggregator.scanAll()
        #expect(reports.map(\.provider) == [.apfsSnapshots, .appleContainer, .devCaches])
    }

    @Test func emptyAggregatorReturnsEmpty() async {
        #expect(await StorageAggregator(providers: []).scanAll().isEmpty)
    }

    @Test func standardAggregatorCoversEveryProviderKindWithFakeRunner() async throws {
        let home = try makeTempDir("agg")
        defer { try? FileManager.default.removeItem(at: home) }
        let aggregator = StorageAggregator.standard(runner: FakeCommandRunner(), home: home, includeTmp: false)
        let reports = await aggregator.scanAll()
        #expect(Set(reports.map(\.provider)) == Set(ProviderKind.allCases))
    }

    @Test func formatterRendersTableAndJSON() throws {
        let item = StorageItem(
            id: "x",
            provider: .devCaches,
            name: "node_modules",
            allocatedBytes: 1_500_000,
            apparentBytes: 1_500_000,
            reclaimableBytes: 1_500_000,
            isSafeToClean: true
        )
        let reports = [
            ProviderReport(
                provider: .devCaches,
                title: "Dev caches",
                summary: "1 cache",
                totalBytes: 1_500_000,
                reclaimableBytes: 1_500_000,
                items: [item]
            ),
            .unavailable(.appleContainer, note: "container not found"),
        ]
        let table = ReportFormatter.table(reports)
        #expect(table.contains("Dev caches"))
        #expect(table.contains("node_modules"))
        #expect(table.contains("1.5 MB"))
        #expect(table.contains("unavailable"))
        #expect(table.contains("container not found"))
        let json = try ReportFormatter.json(reports)
        let decoded = try JSONDecoder().decode([ProviderReport].self, from: Data(json.utf8))
        #expect(decoded == reports)
    }

    @Test func processCommandRunnerDoesNotDeadlockAtHighConcurrency() async throws {
        let runner = ProcessCommandRunner()
        let count = 72
        let exitCodes = try await withThrowingTaskGroup(of: Int32.self) { group in
            for _ in 0..<count {
                group.addTask {
                    let res = try await runner.run(executable: "/usr/bin/true", arguments: [], environment: [:])
                    return res.exitCode
                }
            }
            var codes: [Int32] = []
            for try await code in group {
                codes.append(code)
            }
            return codes
        }
        #expect(exitCodes.count == count)
        #expect(exitCodes.allSatisfy { $0 == 0 })
    }
}
