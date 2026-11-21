import MacDirStatProviders
import SwiftUI

struct ContainersAndVMsView: View {
    let reports: [ProviderReport]
    let isLoading: Bool
    let lastUpdated: Date?
    let onRefresh: () -> Void
    let onRequestCleanup: (StorageItem) -> Void

    private var relevantReports: [ProviderReport] {
        let order: [ProviderKind] = [.appleContainer, .colimaDocker, .vmStorage, .apfsSnapshots]
        return order.compactMap { kind in
            reports.first { $0.provider == kind }
        }
    }

    private var totalAllocated: Int64 {
        relevantReports.reduce(0) { $0 + $1.totalBytes }
    }

    private var totalReclaimable: Int64 {
        relevantReports.reduce(0) { $0 + $1.reclaimableBytes }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header bar
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Containers, VMs & Snapshots")
                        .font(.title3.bold())
                    Text("Inspects Apple container, Colima / Docker, sparse VM disks, and APFS local snapshots.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if !relevantReports.isEmpty {
                    HStack(spacing: 12) {
                        SummaryStat(label: "Allocated", value: ByteFormatter.string(from: totalAllocated), color: .primary)
                        SummaryStat(label: "Reclaimable", value: ByteFormatter.string(from: totalReclaimable), color: .orange)
                    }
                }

                if let lastUpdated {
                    Text("Updated \(lastUpdated.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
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
                    Text("Scanning containers, VMs, and APFS snapshots…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if relevantReports.isEmpty {
                ContentUnavailableView(
                    "No Provider Data",
                    systemImage: "shippingbox",
                    description: Text("Click Refresh to inspect Apple container, Colima/Docker, VM storage, and APFS snapshots.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(relevantReports) { report in
                            ProviderReportCard(report: report, onRequestCleanup: onRequestCleanup)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }
}

private struct SummaryStat: View {
    let label: String
    let value: String
    let color: Color

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
        }
    }
}

private struct ProviderReportCard: View {
    let report: ProviderReport
    let onRequestCleanup: (StorageItem) -> Void
    @State private var isExpanded = true

    private var sortedItems: [StorageItem] {
        report.items.sorted { lhs, rhs in
            if lhs.allocatedBytes != rhs.allocatedBytes {
                return lhs.allocatedBytes > rhs.allocatedBytes
            }
            return lhs.apparentBytes > rhs.apparentBytes
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: iconName(for: report.provider))
                    .font(.title3)
                    .foregroundStyle(report.isAvailable ? Color.accentColor : Color.secondary)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(report.title)
                            .font(.headline)

                        if !report.isAvailable {
                            StatusPill(text: "Unavailable", color: .secondary)
                        } else if report.reclaimableBytes > 0 {
                            StatusPill(text: "\(ByteFormatter.string(from: report.reclaimableBytes)) reclaimable", color: .orange)
                        }
                    }

                    Text(report.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if report.isAvailable {
                    Text(ByteFormatter.string(from: report.totalBytes))
                        .font(.headline)
                        .monospacedDigit()
                }

                if !report.items.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let note = report.note, !note.isEmpty {
                Label(note, systemImage: report.isAvailable ? "info.circle" : "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(report.isAvailable ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isExpanded && !sortedItems.isEmpty {
                Divider()
                VStack(spacing: 6) {
                    ForEach(sortedItems) { item in
                        StorageItemRow(item: item, onRequestCleanup: onRequestCleanup)
                    }
                }
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.separator.opacity(0.6), lineWidth: 1)
        )
    }

    private func iconName(for kind: ProviderKind) -> String {
        switch kind {
        case .appleContainer: "shippingbox.fill"
        case .colimaDocker: "cube.box.fill"
        case .vmStorage: "externaldrive.connected.to.line.below.fill"
        case .devCaches: "hammer.fill"
        case .gitWorktrees: "arrow.triangle.branch"
        case .apfsSnapshots: "clock.arrow.circlepath"
        }
    }
}

private struct StorageItemRow: View {
    let item: StorageItem
    let onRequestCleanup: (StorageItem) -> Void

    private var isAwmanOrWorker: Bool {
        let lower = item.name.lowercased()
        return lower.contains("awman") || lower.contains("claude-worker") || lower.contains("flame-runner")
    }

    private var isSparse: Bool {
        item.provider != .apfsSnapshots && item.apparentBytes > item.allocatedBytes && item.apparentBytes > 0
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if item.isActive {
                        StatusPill(text: "Active", color: .green)
                    } else if item.reclaimableBytes > 0 || item.isSafeToClean {
                        StatusPill(text: "Reclaimable", color: .orange)
                    }

                    if isAwmanOrWorker {
                        StatusPill(text: "awman", color: .purple)
                    }

                    if isSparse {
                        StatusPill(text: "Sparse", color: .blue)
                    }
                }

                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 2) {
                Text("\(ByteFormatter.string(from: item.allocatedBytes)) allocated")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()

                if isSparse {
                    Text("\(ByteFormatter.string(from: item.apparentBytes)) apparent")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else if item.reclaimableBytes > 0 && item.reclaimableBytes != item.allocatedBytes {
                    Text("\(ByteFormatter.string(from: item.reclaimableBytes)) reclaimable")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                }
            }

            if let action = item.cleanupAction {
                Button {
                    onRequestCleanup(item)
                } label: {
                    if case .trashPath = action {
                        Label("Trash…", systemImage: "trash")
                    } else {
                        Label("Clean…", systemImage: "sparkles")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(item.isSafeToClean && !item.isActive ? .red : .secondary)
                .disabled(item.isActive)
                .help(action.preview)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
    }
}
