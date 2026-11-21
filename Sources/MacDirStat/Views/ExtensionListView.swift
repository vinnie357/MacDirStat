import AppKit
import MacDirStatProviders
import SwiftUI

struct ExtensionListView: View {
    let summaries: [ExtensionSummary]
    let highlightedExtension: String?
    let onToggleHighlight: (String) -> Void
    let onClearHighlight: () -> Void
    let selectedNode: FileNode
    let sizeMetric: SizeMetric
    var cacheKind: DevCacheKind? = nil
    var onRequestTrash: ((FileNode) -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            columnHeader
            Divider()
            extensionTable
            Divider()
            selectedItemFooter
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("Extensions")
                .font(.caption.weight(.semibold))
            Text("\(summaries.count.formatted()) types")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Spacer()

            if let highlightedExtension {
                Button(action: onClearHighlight) {
                    HStack(spacing: 4) {
                        Text(highlightedExtension)
                            .font(.caption2.monospaced().weight(.semibold))
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption2)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help("Clear extension highlight")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var columnHeader: some View {
        HStack(spacing: 8) {
            Text("Extension")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Bytes")
                .frame(width: 72, alignment: .trailing)
            Text("%")
                .frame(width: 48, alignment: .trailing)
            Text("Files")
                .frame(width: 56, alignment: .trailing)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var extensionTable: some View {
        List {
            ForEach(summaries) { summary in
                let isHighlighted = highlightedExtension == summary.extensionKey
                Button {
                    onToggleHighlight(summary.extensionKey)
                } label: {
                    HStack(spacing: 8) {
                        CushionSwatch(color: summary.color)

                        Text(summary.extensionKey)
                            .font(.system(.caption, design: .monospaced))
                            .fontWeight(isHighlighted ? .semibold : .regular)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Text(ByteFormatter.string(from: summary.totalBytes))
                            .font(.caption)
                            .monospacedDigit()
                            .frame(width: 72, alignment: .trailing)

                        Text(String(format: "%.1f%%", summary.fraction * 100.0))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)

                        Text(summary.fileCount.formatted())
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .trailing)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 1, leading: 4, bottom: 1, trailing: 4))
                .listRowSeparator(.hidden)
                .listRowBackground(
                    isHighlighted
                        ? Color.accentColor.opacity(0.20)
                        : Color(nsColor: .controlBackgroundColor)
                )
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var selectedItemFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: selectedNode.isDirectory ? "folder.fill" : "doc.fill")
                    .foregroundStyle(cacheKind.map { Color(hex: $0.badgeColorHex) } ?? .secondary)
                    .font(.caption)

                Text(selectedNode.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let cacheKind {
                    DevCacheBadge(kind: cacheKind)
                }

                Spacer(minLength: 6)

                Text(ByteFormatter.string(from: selectedNode.size(for: sizeMetric)))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
            }

            HStack(spacing: 8) {
                Text(selectedNode.path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)

                Spacer(minLength: 8)

                if selectedNode.isDirectory {
                    Text("\(selectedNode.fileCount.formatted()) files")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 6) {
                Button {
                    NSWorkspace.shared.selectFile(selectedNode.path, inFileViewerRootedAtPath: "")
                } label: {
                    Label("Reveal", systemImage: "arrow.right.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(selectedNode.path, forType: .string)
                } label: {
                    Label("Copy Path", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                if let onRequestTrash {
                    Button(role: .destructive) {
                        onRequestTrash(selectedNode)
                    } label: {
                        Label("Move to Trash…", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// Mini 3D cushion color swatch matching WinDirStat's top-left lighting direction.
private struct CushionSwatch: View {
    let color: RGBColor

    var body: some View {
        let base = color.swiftUIColor
        let highlight = Color(
            red: min(1.0, color.red * 1.15 + 0.16),
            green: min(1.0, color.green * 1.15 + 0.16),
            blue: min(1.0, color.blue * 1.15 + 0.16)
        )
        let shadow = Color(
            red: color.red * 0.30,
            green: color.green * 0.30,
            blue: color.blue * 0.30
        )

        RoundedRectangle(cornerRadius: 2)
            .fill(
                LinearGradient(
                    colors: [highlight, base, shadow],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(.black.opacity(0.35), lineWidth: 0.5)
            )
            .frame(width: 18, height: 12)
    }
}
