# Restraint: Why Fork and Extend `phalladar/MacDirStat`

Per `core` rules 11 (Restraint) and 12 (Build), we ship the smallest change that solves the real workstation storage gap rather than rewriting a SwiftUI disk visualizer from scratch.

## Why Base on `phalladar/MacDirStat`

[`phalladar/MacDirStat`](https://github.com/phalladar/MacDirStat) (MIT license) already solves the hard filesystem scanning and treemap problems cleanly in native Swift 6 on macOS 15+:

- **Fast parallel `getattrlistbulk` scanning** (`BulkDirectoryReader` + `FileScanner`) that reads allocated blocks (`ATTR_CMN_ALLOCSIZE` / `st_blocks * 512`), deduplicates hard links and APFS clone blocks, skips symlinks and cross-device mounts, and opts out of materializing cloud-only (`SF_DATALESS`) files via `IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES`.
- **Interactive Canvas squarified treemap** (`TreemapLayoutEngine` + `TreemapRenderer` + `ZoomPanOverlay`) with scroll/pinch zoom, drill-down breadcrumbs, directory tree, and category breakdown.

Rebuilding a scanner or squarified treemap from scratch would duplicate tested code and violate restraint.

## What Existing macOS Disk Visualizers Miss on a Dev Workstation

Standard visualizers (GrandPerspective, OmniDiskSweeper, DaisyDisk, Hollow, and upstream `phalladar/MacDirStat` / `MichaelStromberg/macdirstat`) only inspect regular directory trees. On an Apple Silicon development workstation (`vinnie-mbp`), hundreds of gigabytes live in runtime stores, sparse VM disks, worktrees, and manifest-gated build caches that need domain-specific inspection:

| Category | Observed Footprint on `vinnie-mbp` | Why Plain Directory Visualizers Miss or Misreport It |
|---|---|---|
| **Apple `container` 1.7 runtime** | ~162 GB across 222 images (~161 GB reclaimable) in `~/Library/Application Support/com.apple.container` | Images, stopped containers, and ext4 volume images are managed by the `container` daemon. Deleting raw files corrupts the store; you must query `container system df`, `container image ls --format json`, `container ls --all --format json`, and `container volume ls --format json`, and clean via targeted `container image rm`. |
| **Colima / Lima sparse VM disks** | `~/.colima/_lima/_disks/colima/datadisk`: 26 GB allocated (`du -sh`) vs 100 GB apparent (`ls -lh`); Docker daemon reports 12.8 GB images (8.97 GB reclaimable) | Naive file-size views show 100 GB; furthermore, `docker system prune` frees blocks inside the guest ext4 filesystem without shrinking the host sparse `datadisk` file. Both allocated vs apparent disk size and live `docker system df` must be shown side by side. |
| **Docker Sandboxes & macOS VMs** | 25 GB in `~/Library/Application Support/com.docker.sandboxes` (`sandboxd`), plus UTM, Parallels, and OrbStack stores | Hidden deep under `~/Library/Application Support` or `~/Library/Containers` with sparse disk images where allocated and logical sizes diverge. |
| **Manifest-gated rebuildable caches** | >200 GB combined across `.zig-cache`, `zig-out`, Cargo `target/`, Mix `_build/` & `deps/`, `node_modules`, `.elixir_ls`, `/private/tmp/*-cache` | Generic folder names like `target`, `deps`, or `_build` can be source directories unless gated on a sibling manifest (`Cargo.toml` for `target`, `mix.exs` for `_build`/`deps`). |
| **Git worktrees** | 170–260 GB across `~/github/worktrees/*` and `~/github/*/.worktrees/*` | Each worktree carries its own build artifacts and git checkout. Cleaning one requires knowing whether the worktree is dirty or active before moving anything to Trash. |
| **APFS local snapshots & purgeable space** | Multiple `com.apple.TimeMachine.*.local` snapshots via `tmutil listlocalsnapshots /` | Snapshots retain deleted blocks in invisible APFS layers; `URLResourceKey.volumeAvailableCapacityForImportantUsageKey` vs `volumeAvailableCapacityKey` exposes the purgeable delta. |

## What This Fork Adds

1. **`MacDirStatProviders` library (`Sources/MacDirStatProviders/`)** — Clean, `Sendable`, testable providers behind `StorageProviding` and `CommandRunning`:
   - `AppleContainerProvider`
   - `DockerColimaProvider`
   - `VMStorageProvider`
   - `DevCacheClassifier` (manifest-gated cache & worktree discovery + directory tree badge helper)
   - `APFSSnapshotProvider`
   - `SafeDeleteService` (dry-run by default, protected-path blocklist, macOS Trash via `FileManager.trashItem`, audit log at `~/.local/state/mac-dirstat/actions.log`)
   - `StorageAggregator`
2. **Focused UI extensions in `Sources/MacDirStat/Views/`** —
   - Classic **WinDirStat 3-pane layout** option alongside upstream's 3-column layout
   - Top mode switcher: **Disk Map**, **Containers & VMs**, **Dev Caches & Worktrees**
   - Confirmed **Move to Trash** (upstream intentionally omitted deletion)
   - Rebuildable cache badges in the directory tree and APFS snapshot / purgeable indicator
3. **Agent & human CLI (`mac-dirstat-cli`, `Sources/MacDirStatCLI/`)** — Supports `--help`, `scan [path] [--json]`, `providers [--json]`, and `caches [roots...] [--json]` per `core` rule 8 (Two readers).
