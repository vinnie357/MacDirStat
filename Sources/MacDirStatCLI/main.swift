import Foundation
import MacDirStatProviders

struct CLIScanEntry: Codable, Sendable {
    var name: String
    var path: String
    var isDirectory: Bool
    var allocatedBytes: Int64
    var apparentBytes: Int64
    var fileCount: Int
    var cacheKind: DevCacheKind?
}

struct CLIScanReport: Codable, Sendable {
    var root: String
    var allocatedBytes: Int64
    var apparentBytes: Int64
    var fileCount: Int
    var minBytes: Int64
    var entries: [CLIScanEntry]
}

struct MacDirStatCLI {
    static func run() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage()
            return
        }

        switch command {
        case "--help", "-h", "help":
            printUsage()
        case "scan":
            await runScan(Array(args.dropFirst()))
        case "providers":
            await runProviders(Array(args.dropFirst()))
        case "caches":
            await runCaches(Array(args.dropFirst()))
        default:
            fputs("Error: unknown command '\(command)'. Run `mac-dirstat-cli --help` for usage.\n", stderr)
            Foundation.exit(2)
        }
    }

    static func printUsage() {
        print("""
        mac-dirstat-cli — disk usage, containers, VMs, dev caches, and APFS snapshots

        USAGE:
          mac-dirstat-cli scan [path] [--json] [--min-mb N]
          mac-dirstat-cli providers [--json]
          mac-dirstat-cli caches [roots...] [--json] [--min-mb N]
          mac-dirstat-cli --help

        COMMANDS:
          scan       Size immediate children of [path] (default: .) with cache classification
          providers  Run all storage providers (Apple container, Colima/Docker, VMs, caches, worktrees, APFS)
          caches     Find manifest-gated rebuildable dev caches under [roots...] (default: standard dev roots)

        OPTIONS:
          --json       Print machine-readable JSON output
          --min-mb N   Hide entries smaller than N megabytes (default: 0)
          -h, --help   Show this help message
        """)
    }

    static func runScan(_ args: [String]) async {
        var asJSON = false
        var minMB: Double = 0
        var pathArg: String?
        var i = 0

        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--json":
                asJSON = true
            case "--min-mb":
                i += 1
                guard i < args.count, let value = Double(args[i]), value >= 0 else {
                    fputs("Error: --min-mb requires a non-negative number. Run `mac-dirstat-cli --help`.\n", stderr)
                    Foundation.exit(2)
                }
                minMB = value
            case "-h", "--help":
                printUsage()
                return
            default:
                if arg.hasPrefix("-") {
                    fputs("Error: unknown option '\(arg)'. Run `mac-dirstat-cli --help`.\n", stderr)
                    Foundation.exit(2)
                }
                pathArg = arg
            }
            i += 1
        }

        let targetPath = (pathArg ?? FileManager.default.currentDirectoryPath as String)
        let expanded = (targetPath as NSString).expandingTildeInPath
        let rootURL = URL(fileURLWithPath: expanded).standardizedFileURL
        let fm = FileManager.default

        guard fm.fileExists(atPath: rootURL.path) else {
            fputs("Error: path does not exist: \(rootURL.path). Pass an existing directory.\n", stderr)
            Foundation.exit(1)
        }

        let minBytes = Int64((minMB * 1_000_000).rounded())
        let entries: [CLIScanEntry]
        var totalAllocated: Int64 = 0
        var totalApparent: Int64 = 0
        var totalFiles = 0

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let isDir = (try? rootURL.resourceValues(forKeys: keys).isDirectory) ?? false

        if isDir {
            let children = (try? fm.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: Array(keys),
                options: []
            )) ?? []

            var built: [CLIScanEntry] = []
            for child in children {
                let vals = try? child.resourceValues(forKeys: keys)
                if vals?.isSymbolicLink == true { continue }
                let childIsDir = vals?.isDirectory ?? false
                let totals = DiskSizing.size(of: child, fileManager: fm)
                totalAllocated += totals.allocatedBytes
                totalApparent += totals.apparentBytes
                totalFiles += totals.fileCount

                guard totals.allocatedBytes >= minBytes else { continue }
                let cacheKind = childIsDir ? DevCacheClassifier.classify(url: child, fileManager: fm) : nil
                built.append(CLIScanEntry(
                    name: child.lastPathComponent,
                    path: child.path,
                    isDirectory: childIsDir,
                    allocatedBytes: totals.allocatedBytes,
                    apparentBytes: totals.apparentBytes,
                    fileCount: totals.fileCount,
                    cacheKind: cacheKind
                ))
            }
            built.sort {
                if $0.allocatedBytes != $1.allocatedBytes { return $0.allocatedBytes > $1.allocatedBytes }
                return $0.name < $1.name
            }
            entries = built
        } else {
            let totals = DiskSizing.size(of: rootURL, fileManager: fm)
            totalAllocated = totals.allocatedBytes
            totalApparent = totals.apparentBytes
            totalFiles = totals.fileCount
            entries = totals.allocatedBytes >= minBytes ? [
                CLIScanEntry(
                    name: rootURL.lastPathComponent,
                    path: rootURL.path,
                    isDirectory: false,
                    allocatedBytes: totals.allocatedBytes,
                    apparentBytes: totals.apparentBytes,
                    fileCount: totals.fileCount,
                    cacheKind: nil
                )
            ] : []
        }

        let report = CLIScanReport(
            root: rootURL.path,
            allocatedBytes: totalAllocated,
            apparentBytes: totalApparent,
            fileCount: totalFiles,
            minBytes: minBytes,
            entries: entries
        )

        if asJSON {
            do {
                print(try ReportFormatter.json(report))
            } catch {
                fputs("Error: failed to encode JSON: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
        } else {
            print("\(report.root) — \(ByteParsing.format(report.allocatedBytes)) allocated (\(ByteParsing.format(report.apparentBytes)) apparent, \(report.fileCount) files)")
            for entry in report.entries {
                let badge = entry.cacheKind.map { " [\($0.label)]" } ?? ""
                let kind = entry.isDirectory ? "/" : ""
                print("  \(ByteParsing.format(entry.allocatedBytes).padding(toLength: 10, withPad: " ", startingAt: 0))  \(entry.name)\(kind)\(badge)")
            }
        }
    }

    static func runProviders(_ args: [String]) async {
        var asJSON = false
        for arg in args {
            switch arg {
            case "--json":
                asJSON = true
            case "-h", "--help":
                printUsage()
                return
            default:
                fputs("Error: unknown option '\(arg)'. Run `mac-dirstat-cli --help`.\n", stderr)
                Foundation.exit(2)
            }
        }

        let reports = await StorageAggregator.standard().scanAll()
        if asJSON {
            do {
                print(try ReportFormatter.json(reports))
            } catch {
                fputs("Error: failed to encode JSON: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
        } else {
            print(ReportFormatter.table(reports))
        }
    }

    static func runCaches(_ args: [String]) async {
        var asJSON = false
        var minMB: Double = 0
        var roots: [URL] = []
        var i = 0

        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--json":
                asJSON = true
            case "--min-mb":
                i += 1
                guard i < args.count, let value = Double(args[i]), value >= 0 else {
                    fputs("Error: --min-mb requires a non-negative number. Run `mac-dirstat-cli --help`.\n", stderr)
                    Foundation.exit(2)
                }
                minMB = value
            case "-h", "--help":
                printUsage()
                return
            default:
                if arg.hasPrefix("-") {
                    fputs("Error: unknown option '\(arg)'. Run `mac-dirstat-cli --help`.\n", stderr)
                    Foundation.exit(2)
                }
                let expanded = (arg as NSString).expandingTildeInPath
                roots.append(URL(fileURLWithPath: expanded).standardizedFileURL)
            }
            i += 1
        }

        let minBytes = Int64((minMB * 1_000_000).rounded())
        let provider: DevCacheProvider
        if roots.isEmpty {
            provider = DevCacheProvider(minBytes: minBytes, includeTmp: true)
        } else {
            provider = DevCacheProvider(roots: roots, minBytes: minBytes, includeTmp: false)
        }

        let report = await provider.scan()
        if asJSON {
            do {
                print(try ReportFormatter.json(report))
            } catch {
                fputs("Error: failed to encode JSON: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
        } else {
            print(ReportFormatter.table([report], maxItemsPerProvider: 100))
        }
    }
}

await MacDirStatCLI.run()
