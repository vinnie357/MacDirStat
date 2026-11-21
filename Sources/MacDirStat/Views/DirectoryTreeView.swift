import MacDirStatProviders
import SwiftUI

struct DirectoryTreeView: View {
    let root: FileNode
    @Binding var selectedNode: FileNode?
    let sizeMetric: SizeMetric
    var onDrillDown: ((FileNode) -> Void)? = nil
    var onRequestTrash: ((FileNode) -> Void)? = nil
    var classifyPath: ((String) -> DevCacheKind?)? = nil

    var body: some View {
        List(selection: Binding(
            get: { selectedNode?.id },
            set: { id in
                if let id {
                    selectedNode = findNode(id: id, in: root)
                }
            }
        )) {
            OutlineGroup(DirectoryTreeEntry(node: root, metric: sizeMetric).children ?? [],
                         children: \.children) { entry in
                let parentSize = entry.node.parent?.size(for: sizeMetric) ?? root.size(for: sizeMetric)
                DirectoryRow(
                    node: entry.node,
                    parentSize: parentSize,
                    sizeMetric: sizeMetric,
                    cacheKind: classifyPath?(entry.node.path)
                )
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    onDrillDown?(entry.node)
                }
                .contextMenu {
                    if let onDrillDown {
                        Button("Drill Down into \(entry.node.name)") {
                            onDrillDown(entry.node)
                        }
                        Divider()
                    }
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.selectFile(entry.node.path, inFileViewerRootedAtPath: "")
                    }
                    Button("Copy Path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.node.path, forType: .string)
                    }
                    if let onRequestTrash {
                        Divider()
                        Button("Move to Trash…", role: .destructive) {
                            onRequestTrash(entry.node)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func findNode(id: UInt64, in node: FileNode) -> FileNode? {
        if node.id == id { return node }
        for child in node.children {
            if let found = findNode(id: id, in: child) {
                return found
            }
        }
        return nil
    }
}

struct DirectoryRow: View {
    let node: FileNode
    var parentSize: Int64 = 0
    let sizeMetric: SizeMetric
    var cacheKind: DevCacheKind? = nil

    private var nodeSize: Int64 {
        node.size(for: sizeMetric)
    }

    private var fractionOfParent: Double {
        guard parentSize > 0 else { return 0 }
        return min(1, max(0, Double(nodeSize) / Double(parentSize)))
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: node.scanIssue != nil ? "folder.badge.questionmark" : "folder.fill")
                .foregroundStyle(cacheKind.map { Color(hex: $0.badgeColorHex) } ?? .secondary)
                .font(.system(size: 13))

            Text(node.name)
                .lineLimit(1)
                .truncationMode(.middle)

            if let cacheKind {
                DevCacheBadge(kind: cacheKind)
            }

            Spacer(minLength: 6)

            if parentSize > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule()
                            .fill(Color.accentColor.opacity(0.65))
                            .frame(width: max(2, geo.size.width * fractionOfParent))
                    }
                }
                .frame(width: 44, height: 5)
            }

            Text(ByteFormatter.string(from: nodeSize))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

private struct DirectoryTreeEntry: Identifiable {
    let node: FileNode
    let metric: SizeMetric
    var id: UInt64 { node.id }

    var children: [DirectoryTreeEntry]? {
        let directories = node.directoryChildren.sorted { $0.size(for: metric) > $1.size(for: metric) }
        return directories.isEmpty ? nil : directories.map { DirectoryTreeEntry(node: $0, metric: metric) }
    }
}
