import AppKit
import SwiftUI

struct TreemapView: View {
    let root: FileNode
    let selectedNode: FileNode?
    let palette: ExtensionPaletteData
    let highlightedExtension: String?
    let onSelect: (FileNode) -> Void
    let onDrillDown: (FileNode) -> Void
    var onRequestTrash: ((FileNode) -> Void)? = nil
    let sizeMetric: SizeMetric

    @Environment(\.displayScale) private var displayScale

    @State private var items: [TreemapItem] = []
    @State private var rectByNodeID: [ObjectIdentifier: TreemapRect] = [:]
    @State private var cushionImage: CGImage?
    @State private var renderedSize: CGSize = .zero
    @State private var hoveredItemID: Int?
    @State private var lastSize: CGSize = .zero
    @State private var layoutTask: Task<Void, Never>?
    @State private var renderTask: Task<Void, Never>?
    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGPoint = .zero
    @State private var showLabels: Bool = true
    @State private var labelDebounce: Task<Void, Never>?

    private var hoveredNode: FileNode? {
        guard let id = hoveredItemID else { return nil }
        return items.first { $0.id == id }?.node
    }

    private var selectedRect: TreemapRect? {
        guard let selectedNode else { return nil }
        return rectByNodeID[ObjectIdentifier(selectedNode)]
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ZStack {
                    TreemapCushionCanvas(
                        cushionImage: cushionImage,
                        renderedSize: renderedSize,
                        items: items,
                        zoomScale: zoomScale,
                        panOffset: panOffset,
                        showLabels: showLabels,
                        sizeMetric: sizeMetric
                    )

                    TreemapOverlayCanvas(
                        items: items,
                        selectedRect: selectedRect,
                        hoveredItemID: hoveredItemID,
                        zoomScale: zoomScale,
                        panOffset: panOffset
                    )
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        hoveredItemID = hitTestID(at: screenToContent(location))
                    case .ended:
                        hoveredItemID = nil
                    }
                }
                .onTapGesture(count: 2) { location in
                    if let item = hitTestItem(at: screenToContent(location)),
                       let target = drillDownTarget(for: item.node) {
                        onDrillDown(target)
                    }
                }
                .onTapGesture(count: 1) { location in
                    if let item = hitTestItem(at: screenToContent(location)) {
                        onSelect(item.node)
                    }
                }
                .contextMenu {
                    if let targetNode = hoveredNode ?? selectedNode {
                        Button("Reveal in Finder") {
                            revealInFinder(node: targetNode)
                        }
                        Button("Copy Path") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(targetNode.path, forType: .string)
                        }
                        if let target = drillDownTarget(for: targetNode) {
                            Divider()
                            Button("Drill Down into \(target.name)") {
                                onDrillDown(target)
                            }
                        }
                        if let onRequestTrash {
                            Divider()
                            Button("Move to Trash…", role: .destructive) {
                                onRequestTrash(targetNode)
                            }
                        }
                    }
                }
                .overlay {
                    ZoomPanOverlay(
                        onZoom: { factor, center in
                            performZoom(by: factor, centeredAt: center, viewSize: geometry.size)
                        },
                        onPanDelta: { dx, dy in
                            panOffset.x += dx
                            panOffset.y += dy
                            clampPan(viewSize: geometry.size)
                            suppressLabelsDuringInteraction()
                        },
                        onMiddleClick: { location in
                            performZoom(by: 0.5, centeredAt: location, viewSize: geometry.size)
                        }
                    )
                }
                .onChange(of: geometry.size) { _, newSize in
                    recomputeLayout(size: newSize)
                }
                .onAppear {
                    recomputeLayout(size: geometry.size)
                }
                .onChange(of: root.id) {
                    zoomScale = 1.0
                    panOffset = .zero
                    recomputeLayout(size: geometry.size)
                }
                .onChange(of: sizeMetric) {
                    recomputeLayout(size: geometry.size)
                }
                .onChange(of: palette) {
                    recomputeLayout(size: geometry.size)
                }
                .onChange(of: highlightedExtension) {
                    rerenderCushionImage(size: geometry.size)
                }
            }
            .background(Color(red: 24.0 / 255.0, green: 25.0 / 255.0, blue: 30.0 / 255.0))

            TreemapStatusBar(
                node: hoveredNode ?? selectedNode,
                sizeMetric: sizeMetric,
                highlightedExtension: highlightedExtension
            )
        }
        .focusedSceneValue(\.zoomInAction) {
            let center = CGPoint(x: lastSize.width / 2, y: lastSize.height / 2)
            performZoom(by: 0.3, centeredAt: center, viewSize: lastSize)
        }
        .focusedSceneValue(\.zoomOutAction) {
            let center = CGPoint(x: lastSize.width / 2, y: lastSize.height / 2)
            performZoom(by: -0.3, centeredAt: center, viewSize: lastSize)
        }
        .focusedSceneValue(\.resetZoomAction) {
            zoomScale = 1.0
            panOffset = .zero
        }
    }

    private func screenToContent(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: (point.x - panOffset.x) / zoomScale,
            y: (point.y - panOffset.y) / zoomScale
        )
    }

    private func performZoom(by factor: CGFloat, centeredAt point: CGPoint, viewSize: CGSize) {
        let oldScale = zoomScale
        let newScale = max(1.0, min(oldScale * (1 + factor), 50.0))
        guard newScale != oldScale else { return }

        let contentPoint = CGPoint(
            x: (point.x - panOffset.x) / oldScale,
            y: (point.y - panOffset.y) / oldScale
        )
        zoomScale = newScale
        panOffset = CGPoint(
            x: point.x - contentPoint.x * newScale,
            y: point.y - contentPoint.y * newScale
        )
        clampPan(viewSize: viewSize)
        suppressLabelsDuringInteraction()
    }

    private func suppressLabelsDuringInteraction() {
        showLabels = false
        labelDebounce?.cancel()
        labelDebounce = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            showLabels = true
        }
    }

    private func clampPan(viewSize: CGSize) {
        let contentWidth = viewSize.width * zoomScale
        let contentHeight = viewSize.height * zoomScale
        panOffset.x = min(0, max(viewSize.width - contentWidth, panOffset.x))
        panOffset.y = min(0, max(viewSize.height - contentHeight, panOffset.y))
    }

    private func hitTestID(at point: CGPoint) -> Int? {
        hitTestItem(at: point)?.id
    }

    /// Items are stored in pre-order (parents before children), so the last matching item is the deepest leaf.
    private func hitTestItem(at point: CGPoint) -> TreemapItem? {
        items.last { $0.rect.contains(point: point) }
    }

    private func drillDownTarget(for node: FileNode) -> FileNode? {
        let target = node.isDirectory ? node : node.parent
        return target === root ? nil : target
    }

    private func recomputeLayout(size: CGSize) {
        guard size.width > 0 && size.height > 0 else { return }
        lastSize = size

        let metric = sizeMetric
        let activePalette = palette
        let highlighted = highlightedExtension
        let scale = max(1.0, min(2.0, displayScale))

        layoutTask?.cancel()
        renderTask?.cancel()

        layoutTask = Task.detached(priority: .userInitiated) { [root] in
            let bounds = TreemapRect(x: 0, y: 0, width: Double(size.width), height: Double(size.height))
            let newItems = TreemapLayoutEngine().layout(
                root: root,
                in: bounds,
                sizeMetric: metric,
                palette: activePalette
            )
            var lookup: [ObjectIdentifier: TreemapRect] = [:]
            lookup.reserveCapacity(newItems.count)
            for item in newItems {
                lookup[ObjectIdentifier(item.node)] = item.rect
            }

            guard !Task.isCancelled else { return }

            let image = TreemapCushionRenderer().renderImage(
                items: newItems,
                size: size,
                scale: scale,
                highlightedExtension: highlighted
            )

            guard !Task.isCancelled else { return }

            await MainActor.run {
                items = newItems
                rectByNodeID = lookup
                cushionImage = image
                renderedSize = size
            }
        }
    }

    private func rerenderCushionImage(size: CGSize) {
        let targetSize = size.width > 0 && size.height > 0 ? size : lastSize
        guard targetSize.width > 0, targetSize.height > 0, !items.isEmpty else { return }

        let currentItems = items
        let highlighted = highlightedExtension
        let scale = max(1.0, min(2.0, displayScale))

        renderTask?.cancel()
        renderTask = Task.detached(priority: .userInitiated) {
            let image = TreemapCushionRenderer().renderImage(
                items: currentItems,
                size: targetSize,
                scale: scale,
                highlightedExtension: highlighted
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                cushionImage = image
                renderedSize = targetSize
            }
        }
    }

    private func revealInFinder(node: FileNode) {
        NSWorkspace.shared.selectFile(node.path, inFileViewerRootedAtPath: "")
    }
}

private struct TreemapCushionCanvas: View {
    let cushionImage: CGImage?
    let renderedSize: CGSize
    let items: [TreemapItem]
    let zoomScale: CGFloat
    let panOffset: CGPoint
    let showLabels: Bool
    let sizeMetric: SizeMetric

    var body: some View {
        Canvas { context, size in
            if let cushionImage {
                let targetSize = renderedSize.width > 0 && renderedSize.height > 0 ? renderedSize : size
                let imageRect = CGRect(
                    x: panOffset.x,
                    y: panOffset.y,
                    width: targetSize.width * zoomScale,
                    height: targetSize.height * zoomScale
                )
                context.draw(Image(decorative: cushionImage, scale: 1.0), in: imageRect)
            }

            let overlay = TreemapOverlayRenderer(
                items: items,
                selectedRect: nil,
                hoveredItemID: nil,
                zoomScale: zoomScale,
                panOffset: panOffset,
                showLabels: showLabels,
                sizeMetric: sizeMetric
            )
            overlay.drawLabels(in: &context, size: size)
        }
    }
}

private struct TreemapOverlayCanvas: View {
    let items: [TreemapItem]
    let selectedRect: TreemapRect?
    let hoveredItemID: Int?
    let zoomScale: CGFloat
    let panOffset: CGPoint

    var body: some View {
        Canvas { context, _ in
            let overlay = TreemapOverlayRenderer(
                items: items,
                selectedRect: selectedRect,
                hoveredItemID: hoveredItemID,
                zoomScale: zoomScale,
                panOffset: panOffset,
                showLabels: false,
                sizeMetric: .allocatedSize
            )
            overlay.drawHighlights(in: &context)
        }
        .allowsHitTesting(false)
    }
}

private struct TreemapStatusBar: View {
    let node: FileNode?
    let sizeMetric: SizeMetric
    let highlightedExtension: String?

    var body: some View {
        HStack(spacing: 8) {
            if let node {
                Text(node.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                if !node.isDirectory {
                    Text(ExtensionPalette.extensionKey(for: node.name))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text(ByteFormatter.string(from: node.size(for: sizeMetric)))
                    .monospacedDigit()
            } else {
                Text(" ")
            }

            if let highlightedExtension {
                Text("• Filter: \(highlightedExtension)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }
}
