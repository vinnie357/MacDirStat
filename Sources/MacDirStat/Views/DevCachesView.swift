import MacDirStatProviders
import SwiftUI

struct DevCachesView: View {
    let reports: [ProviderReport]
    let isLoading: Bool
    let lastUpdated: Date?
    var classifyPath: ((String) -> DevCacheKind?)? = nil
    let onRefresh: () -> Void
    let onRequestCleanup: (StorageItem) -> Void

    @State private var filterMode: FilterMode = .all
    @State private var searchText: String = ""

    enum FilterMode: String, CaseIterable, Identifiable {
        case all = "All"
        case caches = "Dev Caches"
        case worktrees = "Git Worktrees"

        var id: String { rawValue }
    }

    private var relevantReports: [ProviderReport] {
        reports.filter { $0.provider == .devCaches || $0.provider == .gitWorktrees }
    }

    private var filteredItems: [StorageItem] {
        let base: [StorageItem] = switch filterMode {
        case .all:
            relevantReports.flatMap(\.items)
        case .caches:
            reports.first(where: { $0.provider == .devCaches })?.items ?? []
        case .worktrees:
            reports.first(where: { $0.provider == .gitWorktrees })?.items ?? []
        }

        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let searched = trimmed.isEmpty ? base : base.filter {
            $0.name.lowercased().contains(trimmed) || $0.detail.lowercased().contains(trimmed) || $0.id.lowercased().contains(trimmed)
        }
        return searched.sorted { $0.allocatedBytes > $1.allocatedBytes }
    }

    private var totalAllocated: Int64 {
        filteredItems.reduce(0) { $0 + $1.allocatedBytes }
    }

    private var totalReclaimable: Int64 {
        filteredItems.filter(\.isSafeToClean).reduce(0) { $0 + $1.reclaimableBytes }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dev Caches & Git Worktrees")
                        .font(.title3.bold())
                    Text("Manifest-gated build caches (.zig-cache, Cargo target, Mix _build/deps, node_modules) and repo worktrees.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Picker("Filter", selection: $filterMode) {
                    ForEach(FilterMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 280)

                TextField("Filter path…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)

                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(ByteFormatter.string(from: totalReclaimable)) reclaimable")
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                    Text("\(ByteFormatter.string(from: totalAllocated)) total (\(filteredItems.count) items)")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Button(action: onRefresh) {
                    if isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isLoading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)

            Divider()

            if isLoading && relevantReports.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Scanning dev caches and git worktrees…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredItems.isEmpty {
                ContentUnavailableView(
                    "No Matching Caches or Worktrees",
                    systemImage: "hammer",
                    description: Text(relevantReports.isEmpty ? "Click Refresh to scan for dev caches and worktrees." : "No items match the current filter.")
                )
            } else {
                List(filteredItems) { item in
                    DevCacheItemRow(
                        item: item,
                        cacheKind: classifyPath?(itemPath(item)),
                        path: itemPath(item),
                        onRequestCleanup: { onRequestCleanup(item) }
                    )
                    .listRowSeparator(.visible)
                }
                .listStyle(.inset)
            }
        }
    }

    private func itemPath(_ item: StorageItem) -> String {
        if case .trashPath(let path) = item.cleanupAction {
            return path
        }
        return item.id
    }
}

private struct DevCacheItemRow: View {
    let item: StorageItem
    let cacheKind: DevCacheKind?
    let path: String
    let onRequestCleanup: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.provider == .gitWorktrees ? "arrow.triangle.branch" : "folder.fill")
                .font(.title3)
                .foregroundStyle(cacheKind.map { Color(hex: $0.badgeColorHex) } ?? .secondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.headline)
                        .lineLimit(1)

                    if let cacheKind {
                        DevCacheBadge(kind: cacheKind)
                    }

                    if item.provider == .gitWorktrees {
                        if item.isActive {
                            StatusPill(text: "Dirty / Active", color: .red)
                        } else if item.isSafeToClean {
                            StatusPill(text: "Safe to Clean", color: .green)
                        } else {
                            StatusPill(text: "Review", color: .orange)
                        }
                    } else if item.isSafeToClean {
                        StatusPill(text: "Rebuildable", color: .orange)
                    }
                }

                Text(path)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 12)

            Text(ByteFormatter.string(from: item.allocatedBytes))
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 72, alignment: .trailing)

            HStack(spacing: 6) {
                Button {
                    NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
                } label: {
                    Image(systemName: "arrow.right.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Reveal in Finder")

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(path, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Copy Path")

                if item.cleanupAction != nil {
                    Button(role: .destructive, action: onRequestCleanup) {
                        Label("Move to Trash…", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.red)
                    .disabled(item.isActive && item.provider == .gitWorktrees && !item.isSafeToClean)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
