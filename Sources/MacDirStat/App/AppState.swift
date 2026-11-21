import Foundation
import MacDirStatProviders
import SwiftUI

enum ScanStatus: Equatable {
    case idle
    case scanning(fileCount: Int, byteCount: Int64, currentPath: String)
    case completed
    case error(String)

    static func == (lhs: ScanStatus, rhs: ScanStatus) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle): true
        case (.completed, .completed): true
        case let (.scanning(lf, lb, lp), .scanning(rf, rb, rp)):
            lf == rf && lb == rb && lp == rp
        case let (.error(l), .error(r)): l == r
        default: false
        }
    }
}

enum SizeMetric: String, CaseIterable, Sendable {
    case fileSize = "File Size"
    case allocatedSize = "Allocated Size"
}

enum WorkspaceTab: String, CaseIterable, Identifiable, Sendable {
    case diskMap = "Disk Map"
    case containersAndVMs = "Containers & VMs"
    case devCaches = "Dev Caches & Worktrees"

    var id: String { rawValue }

    var sfSymbol: String {
        switch self {
        case .diskMap: "square.grid.2x2"
        case .containersAndVMs: "shippingbox"
        case .devCaches: "hammer"
        }
    }
}

enum DiskMapLayout: String, CaseIterable, Identifiable, Sendable {
    case winDirStat = "WinDirStat"
    case sidebar = "Sidebar"

    var id: String { rawValue }

    var sfSymbol: String {
        switch self {
        case .winDirStat: "rectangle.split.2x1"
        case .sidebar: "sidebar.left"
        }
    }
}

struct PendingTrashRequest: Identifiable {
    let id = UUID()
    let title: String
    let path: String?
    let allocatedBytes: Int64
    let apparentBytes: Int64
    let action: CleanupAction
    let detail: String
    let sourceNode: FileNode?
}

@Observable
@MainActor
final class AppState {
    var scanStatus: ScanStatus = .idle
    var rootNode: FileNode?
    var treemapRoot: FileNode?
    var selectedNode: FileNode?
    var breadcrumbs: [FileNode] = []
    var sizeMetric: SizeMetric = .allocatedSize {
        didSet {
            if oldValue != sizeMetric {
                refreshExtensionPalette()
            }
        }
    }
    var showInspector: Bool = true
    var activeTab: WorkspaceTab = .diskMap
    var diskMapLayout: DiskMapLayout = .winDirStat
    var treeRevision: Int = 0
    var extensionPalette: ExtensionPaletteData = .empty
    var highlightedExtension: String?

    var extensionSummaries: [ExtensionSummary] {
        extensionPalette.summaries
    }

    // Provider and APFS volume state
    var volumeInfo: MacDirStatProviders.VolumeInfo?
    var providerReports: [ProviderReport] = []
    var isLoadingProviders: Bool = false
    var providerLastUpdated: Date?

    // Confirmed cleanup / trash state
    var pendingTrashRequest: PendingTrashRequest?
    var isExecutingCleanup: Bool = false
    var cleanupErrorMessage: String?
    var cleanupNoticeMessage: String?

    var isScanning: Bool {
        if case .scanning = scanStatus { return true }
        return false
    }

    var hasData: Bool {
        rootNode != nil
    }

    func drillDown(to node: FileNode) {
        guard node.isDirectory else { return }
        withAnimation(.spring(duration: 0.3)) {
            treemapRoot = node
            selectedNode = node
            rebuildBreadcrumbs()
            refreshExtensionPalette()
        }
    }

    func navigateTo(breadcrumb node: FileNode) {
        withAnimation(.spring(duration: 0.3)) {
            treemapRoot = node
            selectedNode = node
            rebuildBreadcrumbs()
            refreshExtensionPalette()
        }
    }

    func navigateUp() {
        guard let current = treemapRoot, let parent = current.parent else { return }
        withAnimation(.spring(duration: 0.3)) {
            treemapRoot = parent
            selectedNode = parent
            rebuildBreadcrumbs()
            refreshExtensionPalette()
        }
    }

    func setScanCompleted(root: FileNode) {
        rootNode = root
        treemapRoot = root
        selectedNode = root
        highlightedExtension = nil
        scanStatus = .completed
        treeRevision &+= 1
        rebuildBreadcrumbs()
        refreshExtensionPalette()
    }

    func reset() {
        scanStatus = .idle
        rootNode = nil
        treemapRoot = nil
        selectedNode = nil
        breadcrumbs = []
        extensionPalette = .empty
        highlightedExtension = nil
    }

    func toggleHighlightedExtension(_ extensionKey: String) {
        highlightedExtension = (highlightedExtension == extensionKey) ? nil : extensionKey
    }

    func clearHighlightedExtension() {
        highlightedExtension = nil
    }

    func refreshExtensionPalette() {
        guard let target = treemapRoot ?? rootNode else {
            extensionPalette = .empty
            highlightedExtension = nil
            return
        }
        extensionPalette = ExtensionPalette.build(root: target, sizeMetric: sizeMetric)
        if let active = highlightedExtension, extensionPalette.colorByExtension[active] == nil {
            highlightedExtension = nil
        }
    }

    func requestTrash(for node: FileNode) {
        cleanupErrorMessage = nil
        pendingTrashRequest = PendingTrashRequest(
            title: "Move \(node.isDirectory ? "Folder" : "File") to Trash?",
            path: node.path,
            allocatedBytes: node.totalAllocatedSize,
            apparentBytes: node.totalSize,
            action: .trashPath(node.path),
            detail: "Moves the selected item to your macOS Trash so it can be recovered if needed.",
            sourceNode: node
        )
    }

    func requestCleanup(for item: StorageItem) {
        guard let action = item.cleanupAction else { return }
        cleanupErrorMessage = nil
        let path: String? = if case .trashPath(let targetPath) = action { targetPath } else { nil }
        pendingTrashRequest = PendingTrashRequest(
            title: path != nil ? "Move Item to Trash?" : "Run Cleanup Command?",
            path: path,
            allocatedBytes: item.allocatedBytes,
            apparentBytes: item.apparentBytes,
            action: action,
            detail: item.detail,
            sourceNode: nil
        )
    }

    func removeNodeAfterTrash(_ node: FileNode) {
        guard let root = rootNode else { return }
        if node === root {
            reset()
            return
        }
        guard let parent = node.parent else { return }
        parent.children.removeAll { $0 === node }
        node.parent = nil
        root.computeAggregates()
        root.sortChildrenBySize(metric: sizeMetric)

        if treemapRoot === node || !isDescendant(treemapRoot, of: root) {
            treemapRoot = parent
        }
        if selectedNode === node || !isDescendant(selectedNode, of: root) {
            selectedNode = parent
        }
        treeRevision &+= 1
        rebuildBreadcrumbs()
        refreshExtensionPalette()
    }

    func report(for kind: ProviderKind) -> ProviderReport? {
        providerReports.first { $0.provider == kind }
    }

    private func isDescendant(_ candidate: FileNode?, of ancestor: FileNode) -> Bool {
        var cursor = candidate
        while let current = cursor {
            if current === ancestor { return true }
            cursor = current.parent
        }
        return false
    }

    private func rebuildBreadcrumbs() {
        var crumbs: [FileNode] = []
        var node = treemapRoot
        while let current = node {
            crumbs.insert(current, at: 0)
            node = current.parent
        }
        breadcrumbs = crumbs
    }
}
