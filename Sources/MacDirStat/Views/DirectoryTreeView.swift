import AppKit
import MacDirStatProviders
import SwiftUI

struct DirectoryTreeView: View {
    let root: FileNode
    @Binding var selectedNode: FileNode?
    let sizeMetric: SizeMetric
    var treeRevision: Int = 0
    var onDrillDown: ((FileNode) -> Void)? = nil
    var onRequestTrash: ((FileNode) -> Void)? = nil
    var classifyPath: ((String) -> DevCacheKind?)? = nil

    @State private var expandedIDs: Set<UInt64> = []
    @State private var rows: [TreeRowEntry] = []

    var body: some View {
        VStack(spacing: 0) {
            columnHeader
            Divider()
            treeList
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .onAppear {
            revealSelectedAncestors()
            rebuildRows()
        }
        .onChange(of: root.id) {
            expandedIDs.removeAll()
            revealSelectedAncestors()
            rebuildRows()
        }
        .onChange(of: treeRevision) {
            revealSelectedAncestors()
            rebuildRows()
        }
        .onChange(of: sizeMetric) {
            rebuildRows()
        }
    }

    private var columnHeader: some View {
        HStack(spacing: 8) {
            Text("Name")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Subtree")
                .frame(width: 60, alignment: .leading)
            Text("%")
                .frame(width: 50, alignment: .trailing)
            Text("Size")
                .frame(width: 74, alignment: .trailing)
            Text("Files")
                .frame(width: 58, alignment: .trailing)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var treeList: some View {
        ScrollViewReader { proxy in
            List(rows) { entry in
                let isSelected = selectedNode === entry.node
                DirectoryRow(
                    entry: entry,
                    sizeMetric: sizeMetric,
                    isExpanded: expandedIDs.contains(entry.id),
                    isSelected: isSelected,
                    cacheKind: entry.node.isDirectory ? classifyPath?(entry.node.path) : nil,
                    onToggleExpand: {
                        toggleExpand(entry.node)
                    }
                )
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    if entry.node.isDirectory {
                        onDrillDown?(entry.node)
                    }
                }
                .onTapGesture(count: 1) {
                    selectedNode = entry.node
                }
                .contextMenu {
                    if entry.node.isDirectory, let onDrillDown {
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
                .id(entry.id)
                .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 10))
                .listRowSeparator(.hidden)
                .listRowBackground(
                    isSelected
                        ? Color.accentColor.opacity(0.22)
                        : Color(nsColor: .controlBackgroundColor)
                )
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(nsColor: .controlBackgroundColor))
            .onChange(of: selectedNode?.id) { _, newID in
                revealSelectedAncestors()
                rebuildRows()
                if let newID {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
    }

    private func toggleExpand(_ node: FileNode) {
        guard node.isDirectory, !node.children.isEmpty else { return }
        if expandedIDs.contains(node.id) {
            expandedIDs.remove(node.id)
        } else {
            expandedIDs.insert(node.id)
        }
        rebuildRows()
    }

    private func revealSelectedAncestors() {
        guard let selected = selectedNode else { return }
        var cursor = selected.parent
        while let current = cursor {
            if current === root { break }
            expandedIDs.insert(current.id)
            cursor = current.parent
        }
    }

    private func rebuildRows() {
        var result: [TreeRowEntry] = []
        result.reserveCapacity(256)
        appendChildren(of: root, depth: 0, into: &result)
        rows = result
    }

    private func appendChildren(of parent: FileNode, depth: Int, into result: inout [TreeRowEntry]) {
        let parentSize = parent.size(for: sizeMetric)
        let sorted = parent.children.sorted { lhs, rhs in
            let lSize = lhs.size(for: sizeMetric)
            let rSize = rhs.size(for: sizeMetric)
            if lSize != rSize { return lSize > rSize }
            return lhs.name < rhs.name
        }

        let maxFilesPerFolder = 250
        var shownFiles = 0

        for child in sorted {
            if !child.isDirectory {
                if shownFiles >= maxFilesPerFolder && child !== selectedNode {
                    continue
                }
                shownFiles += 1
            }

            result.append(TreeRowEntry(
                node: child,
                depth: depth,
                parentSize: parentSize,
                hasChildren: child.isDirectory && !child.children.isEmpty
            ))

            if child.isDirectory && expandedIDs.contains(child.id) {
                appendChildren(of: child, depth: depth + 1, into: &result)
            }
        }
    }
}

private struct TreeRowEntry: Identifiable {
    let node: FileNode
    let depth: Int
    let parentSize: Int64
    let hasChildren: Bool

    var id: UInt64 { node.id }
}

private struct DirectoryRow: View {
    let entry: TreeRowEntry
    let sizeMetric: SizeMetric
    let isExpanded: Bool
    let isSelected: Bool
    var cacheKind: DevCacheKind? = nil
    let onToggleExpand: () -> Void

    private static let depthBarPalette: [Color] = [
        Color(hex: "#1E88E5"),
        Color(hex: "#43A047"),
        Color(hex: "#FB8C00"),
        Color(hex: "#E53935"),
        Color(hex: "#8E24AA"),
        Color(hex: "#00ACC1"),
        Color(hex: "#FFB300"),
        Color(hex: "#EC407A"),
    ]

    private var nodeSize: Int64 {
        entry.node.size(for: sizeMetric)
    }

    private var fractionOfParent: Double {
        guard entry.parentSize > 0 else { return 0 }
        return min(1.0, max(0.0, Double(nodeSize) / Double(entry.parentSize)))
    }

    private var depthColor: Color {
        Self.depthBarPalette[entry.depth % Self.depthBarPalette.count]
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                if entry.hasChildren {
                    Button(action: onToggleExpand) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer()
                        .frame(width: 14)
                }

                Image(systemName: iconName)
                    .foregroundStyle(iconColor)
                    .font(.system(size: 12))

                Text(entry.node.name)
                    .font(.caption)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let cacheKind {
                    DevCacheBadge(kind: cacheKind)
                }
            }
            .padding(.leading, CGFloat(entry.depth) * 14.0)
            .frame(maxWidth: .infinity, alignment: .leading)

            SubtreeDepthBar(fraction: fractionOfParent, color: depthColor)
                .frame(width: 60, alignment: .leading)

            Text(String(format: "%.1f%%", fractionOfParent * 100.0))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 50, alignment: .trailing)

            Text(ByteFormatter.string(from: nodeSize))
                .font(.caption)
                .monospacedDigit()
                .frame(width: 74, alignment: .trailing)

            Text(entry.node.fileCount.formatted())
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }

    private var iconName: String {
        if entry.node.isDirectory {
            return entry.node.scanIssue != nil ? "folder.badge.questionmark" : "folder.fill"
        }
        return "doc.fill"
    }

    private var iconColor: Color {
        if let cacheKind {
            return Color(hex: cacheKind.badgeColorHex)
        }
        return entry.node.isDirectory ? depthColor : .secondary
    }
}

private struct SubtreeDepthBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.primary.opacity(0.08))
                RoundedRectangle(cornerRadius: 2)
                    .fill(color)
                    .frame(width: max(fraction > 0 ? 2 : 0, geo.size.width * fraction))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(Color.primary.opacity(0.18), lineWidth: 0.5)
            )
        }
        .frame(width: 56, height: 8)
    }
}
