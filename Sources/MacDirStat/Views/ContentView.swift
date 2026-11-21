import MacDirStatProviders
import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @State private var coordinator: ScanCoordinator?
    @State private var showSnapshotPopover = false
    @FocusedValue(\.zoomInAction) private var zoomIn
    @FocusedValue(\.zoomOutAction) private var zoomOut
    @FocusedValue(\.resetZoomAction) private var resetZoom

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            if let volumeInfo = appState.volumeInfo {
                APFSStatusStrip(
                    volume: volumeInfo,
                    showPopover: $showSnapshotPopover,
                    notice: appState.cleanupNoticeMessage,
                    onDismissNotice: { appState.cleanupNoticeMessage = nil }
                )
                Divider()
            }

            Group {
                switch appState.activeTab {
                case .diskMap:
                    diskMapContent()
                case .containersAndVMs:
                    ContainersAndVMsView(
                        reports: appState.providerReports,
                        isLoading: appState.isLoadingProviders,
                        lastUpdated: appState.providerLastUpdated,
                        onRefresh: { refreshProviders() },
                        onRequestCleanup: { item in appState.requestCleanup(for: item) }
                    )
                case .devCaches:
                    DevCachesView(
                        reports: appState.providerReports,
                        isLoading: appState.isLoadingProviders,
                        lastUpdated: appState.providerLastUpdated,
                        classifyPath: { path in classifyDevCache(path: path) },
                        onRefresh: { refreshProviders() },
                        onRequestCleanup: { item in appState.requestCleanup(for: item) }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                if appState.activeTab == .diskMap, appState.treemapRoot?.parent != nil {
                    Button {
                        appState.navigateUp()
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                }
            }

            ToolbarItem(placement: .principal) {
                Picker("Mode", selection: $state.activeTab) {
                    ForEach(WorkspaceTab.allCases) { tab in
                        Label(tab.rawValue, systemImage: tab.sfSymbol).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(minWidth: 320)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if appState.activeTab == .diskMap {
                    Menu {
                        Button("Home (~)") { startQuickScan(NSHomeDirectory()) }
                        Button("~/github") {
                            startQuickScan(URL(fileURLWithPath: NSHomeDirectory()).appending(path: "github").path)
                        }
                        Button("/private/tmp") { startQuickScan("/private/tmp") }
                        Divider()
                        Button("Choose Folder…") { openFolder() }
                    } label: {
                        Label("Quick Scan", systemImage: "folder.badge.gearshape")
                    }

                    Button {
                        if let path = appState.rootNode?.path {
                            coordinator?.startScan(path: path)
                        }
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .disabled(appState.rootNode == nil)

                    Button {
                        selectAndScan()
                    } label: {
                        Label("Scan Drive", systemImage: "internaldrive.fill")
                    }

                    SizeMetricPicker(sizeMetric: $state.sizeMetric) {
                        if appState.scanStatus == .idle, appState.rootNode != nil {
                            appState.scanStatus = .completed
                        }
                    }

                    Picker("Layout", selection: $state.diskMapLayout) {
                        ForEach(DiskMapLayout.allCases) { layout in
                            Label(layout.rawValue, systemImage: layout.sfSymbol).tag(layout)
                        }
                    }
                    .pickerStyle(.segmented)
                    .help("Switch between classic WinDirStat 3-pane and macOS Sidebar layout")

                    Button {
                        zoomIn?()
                    } label: {
                        Label("Zoom In", systemImage: "plus.magnifyingglass")
                    }
                    .disabled(zoomIn == nil)

                    Button {
                        zoomOut?()
                    } label: {
                        Label("Zoom Out", systemImage: "minus.magnifyingglass")
                    }
                    .disabled(zoomOut == nil)

                    Button {
                        resetZoom?()
                    } label: {
                        Label("Reset Zoom", systemImage: "1.magnifyingglass")
                    }
                    .disabled(resetZoom == nil)

                    if appState.diskMapLayout == .sidebar {
                        Button {
                            appState.showInspector.toggle()
                        } label: {
                            Label("Inspector", systemImage: "sidebar.right")
                        }
                    }
                }
            }
        }
        .sheet(item: $state.pendingTrashRequest) { request in
            TrashConfirmationSheet(
                request: request,
                isExecuting: appState.isExecutingCleanup,
                errorMessage: appState.cleanupErrorMessage,
                onCancel: {
                    appState.cleanupErrorMessage = nil
                    appState.pendingTrashRequest = nil
                },
                onConfirm: {
                    executeConfirmedAction(request)
                }
            )
        }
        .onAppear {
            if coordinator == nil {
                coordinator = ScanCoordinator(appState: appState)
            }
            if appState.volumeInfo == nil {
                refreshVolumeInfo()
            }
        }
        .onChange(of: appState.activeTab) { _, newTab in
            if newTab != .diskMap, appState.providerReports.isEmpty, !appState.isLoadingProviders {
                refreshProviders()
            }
        }
        .focusedSceneValue(\.openFolderAction, {
            openFolder()
        })
    }

    @ViewBuilder
    private func diskMapContent() -> some View {
        switch appState.diskMapLayout {
        case .winDirStat:
            winDirStatView()
        case .sidebar:
            sidebarView()
        }
    }

    @ViewBuilder
    private func winDirStatView() -> some View {
        @Bindable var state = appState
        switch appState.scanStatus {
        case .idle:
            WelcomeView { path in
                coordinator?.startScan(path: path)
            }
            .transition(.opacity)

        case let .scanning(fileCount, byteCount, currentPath):
            ScanProgressView(
                fileCount: fileCount,
                byteCount: byteCount,
                currentPath: currentPath
            ) {
                coordinator?.cancel()
                appState.scanStatus = .idle
            }

        case .completed:
            if let root = appState.rootNode, let treemapRoot = appState.treemapRoot {
                VSplitView {
                    HSplitView {
                        DirectoryTreeView(
                            root: root,
                            selectedNode: $state.selectedNode,
                            sizeMetric: appState.sizeMetric,
                            treeRevision: appState.treeRevision,
                            onDrillDown: { node in appState.drillDown(to: node) },
                            onRequestTrash: { node in appState.requestTrash(for: node) },
                            classifyPath: { path in classifyDevCache(path: path) }
                        )
                        .frame(minWidth: 280, idealWidth: 460)

                        let inspected = appState.selectedNode ?? root
                        ExtensionListView(
                            summaries: appState.extensionSummaries,
                            highlightedExtension: appState.highlightedExtension,
                            onToggleHighlight: { key in appState.toggleHighlightedExtension(key) },
                            onClearHighlight: { appState.clearHighlightedExtension() },
                            selectedNode: inspected,
                            sizeMetric: appState.sizeMetric,
                            cacheKind: classifyDevCache(path: inspected.path),
                            onRequestTrash: { node in appState.requestTrash(for: node) }
                        )
                        .frame(minWidth: 260, idealWidth: 360)
                    }
                    .frame(minHeight: 180, idealHeight: 280)

                    treemapPane(root: root, treemapRoot: treemapRoot)
                        .frame(minHeight: 220)
                }
            }

        case let .error(message):
            errorView(message: message)
        }
    }

    @ViewBuilder
    private func sidebarView() -> some View {
        @Bindable var state = appState
        NavigationSplitView {
            if let root = appState.rootNode {
                DirectoryTreeView(
                    root: root,
                    selectedNode: $state.selectedNode,
                    sizeMetric: appState.sizeMetric,
                    treeRevision: appState.treeRevision,
                    onDrillDown: { node in appState.drillDown(to: node) },
                    onRequestTrash: { node in appState.requestTrash(for: node) },
                    classifyPath: { path in classifyDevCache(path: path) }
                )
                .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 400)
            } else {
                Text("No data")
                    .foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity)
            }
        } detail: {
            ZStack {
                switch appState.scanStatus {
                case .idle:
                    WelcomeView { path in
                        coordinator?.startScan(path: path)
                    }
                    .transition(.opacity)

                case let .scanning(fileCount, byteCount, currentPath):
                    ScanProgressView(
                        fileCount: fileCount,
                        byteCount: byteCount,
                        currentPath: currentPath
                    ) {
                        coordinator?.cancel()
                        appState.scanStatus = .idle
                    }

                case .completed:
                    if let root = appState.rootNode, let treemapRoot = appState.treemapRoot {
                        treemapPane(root: root, treemapRoot: treemapRoot)
                    }

                case let .error(message):
                    errorView(message: message)
                }
            }
        }
        .inspector(isPresented: $state.showInspector) {
            if let selected = appState.selectedNode {
                DetailPanelView(
                    node: selected,
                    sizeMetric: appState.sizeMetric,
                    cacheKind: classifyDevCache(path: selected.path),
                    onRequestTrash: { node in appState.requestTrash(for: node) }
                )
                .inspectorColumnWidth(min: 250, ideal: 300, max: 400)
            } else {
                Text("Select an item to view details")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func treemapPane(root: FileNode, treemapRoot: FileNode) -> some View {
        VStack(spacing: 0) {
            BreadcrumbBar(
                breadcrumbs: appState.breadcrumbs,
                onNavigate: { node in
                    appState.navigateTo(breadcrumb: node)
                }
            )

            if root.unscannedDirectoryCount > 0 || root.totalUnavailableEntryCount > 0 {
                Label("Incomplete scan: \(root.unscannedDirectoryCount.formatted()) folders and \(root.totalUnavailableEntryCount.formatted()) entries were not fully scanned. Select a folder for details.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(8)
            }

            TreemapView(
                root: treemapRoot,
                selectedNode: appState.selectedNode,
                palette: appState.extensionPalette,
                highlightedExtension: appState.highlightedExtension,
                onSelect: { node in
                    appState.selectedNode = node
                },
                onDrillDown: { node in
                    appState.drillDown(to: node)
                },
                onRequestTrash: { node in
                    appState.requestTrash(for: node)
                },
                sizeMetric: appState.sizeMetric
            )
            .id("\(treemapRoot.id)-\(appState.treeRevision)")
        }
    }

    private func errorView(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.red)
            Text("Scan Error")
                .font(.title2.bold())
            Text(message)
                .foregroundStyle(.secondary)
            Button("Try Again") {
                appState.reset()
            }
        }
    }

    private func selectAndScan() {
        coordinator?.cancel()
        appState.scanStatus = .idle
    }

    private func startQuickScan(_ path: String) {
        appState.activeTab = .diskMap
        coordinator?.startScan(path: path)
    }

    private func openFolder() {
        if let path = FolderPicker.chooseFolder() {
            appState.activeTab = .diskMap
            coordinator?.startScan(path: path)
        }
    }

    private func refreshVolumeInfo() {
        Task {
            let info = await Task.detached(priority: .utility) {
                await APFSSnapshotProvider().volumeInfo()
            }.value
            appState.volumeInfo = info
        }
    }

    private func refreshProviders() {
        guard !appState.isLoadingProviders else { return }
        appState.isLoadingProviders = true
        Task {
            let (info, reports) = await Task.detached(priority: .userInitiated) {
                async let vol = APFSSnapshotProvider().volumeInfo()
                async let allReports = StorageAggregator.standard().scanAll()
                return await (vol, allReports)
            }.value
            appState.volumeInfo = info
            appState.providerReports = reports
            appState.providerLastUpdated = Date()
            appState.isLoadingProviders = false
        }
    }

    private func executeConfirmedAction(_ request: PendingTrashRequest) {
        appState.isExecutingCleanup = true
        appState.cleanupErrorMessage = nil

        Task {
            do {
                let message = try await Self.runConfirmedCleanup(request.action)
                if let sourceNode = request.sourceNode {
                    appState.removeNodeAfterTrash(sourceNode)
                } else {
                    refreshProviders()
                }
                refreshVolumeInfo()
                appState.cleanupNoticeMessage = message
                appState.pendingTrashRequest = nil
            } catch {
                appState.cleanupErrorMessage = error.localizedDescription
            }
            appState.isExecutingCleanup = false
        }
    }

    private func classifyDevCache(path: String) -> DevCacheKind? {
        DevCacheClassifier.classify(url: URL(fileURLWithPath: path))
    }

    private static func runConfirmedCleanup(_ action: CleanupAction) async throws -> String {
        let outcome = await Task.detached(priority: .userInitiated) {
            await SafeDeleteService(dryRun: false).perform(action)
        }.value

        switch outcome {
        case .trashed(let path, _):
            return "Moved \(URL(fileURLWithPath: path).lastPathComponent) to Trash"
        case .executed(let summary, _):
            return "Completed: \(summary)"
        case .dryRun(let preview):
            return "Dry run: \(preview)"
        case .refused(let reason), .failed(_, let reason):
            throw NSError(domain: "MacDirStat", code: 1, userInfo: [
                NSLocalizedDescriptionKey: reason,
            ])
        }
    }
}

// MARK: - APFS Disk Status Strip

struct APFSStatusStrip: View {
    let volume: MacDirStatProviders.VolumeInfo
    @Binding var showPopover: Bool
    let notice: String?
    let onDismissNotice: () -> Void

    private var usedFraction: Double {
        guard volume.totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(volume.usedBytes) / Double(volume.totalBytes)))
    }

    private var purgeableFraction: Double {
        guard volume.totalBytes > 0 else { return 0 }
        return min(1 - usedFraction, max(0, Double(volume.purgeableBytes) / Double(volume.totalBytes)))
    }

    var body: some View {
        HStack(spacing: 12) {
            Label(volume.mountPoint, systemImage: "internaldrive")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    HStack(spacing: 0) {
                        Capsule()
                            .fill(usedFraction > 0.9 ? Color.red : (usedFraction > 0.75 ? Color.orange : Color.blue))
                            .frame(width: max(2, geo.size.width * usedFraction))
                        Rectangle()
                            .fill(Color.yellow.opacity(0.75))
                            .frame(width: max(0, geo.size.width * purgeableFraction))
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(width: 140, height: 7)

            HStack(spacing: 10) {
                Text("\(ByteFormatter.string(from: volume.usedBytes)) used")
                Text("\(ByteFormatter.string(from: volume.purgeableBytes)) purgeable")
                    .foregroundStyle(.orange)
                Text("\(ByteFormatter.string(from: volume.availableBytes)) free")
                    .foregroundStyle(.green)
            }
            .font(.caption)
            .monospacedDigit()

            Button {
                showPopover.toggle()
            } label: {
                StatusPill(
                    text: "\(volume.snapshots.count) APFS snapshot\(volume.snapshots.count == 1 ? "" : "s")",
                    color: volume.snapshots.isEmpty ? .secondary : .teal
                )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showPopover) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Local APFS Snapshots")
                        .font(.headline)
                    if volume.snapshots.isEmpty {
                        Text("No local Time Machine snapshots found.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(volume.snapshots, id: \.self) { snap in
                            Text(snap)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(14)
                .frame(minWidth: 320)
            }

            Spacer()

            if let notice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(notice)
                        .font(.caption)
                    Button {
                        onDismissNotice()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.green.opacity(0.12), in: Capsule())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

// MARK: - Size Metric Picker

struct SizeMetricPicker: View {
    @Binding var sizeMetric: SizeMetric
    var onTap: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(SizeMetric.allCases, id: \.self) { metric in
                Button {
                    sizeMetric = metric
                    onTap()
                } label: {
                    Text(metric.rawValue)
                        .font(.body)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(metric.rawValue)
                .accessibilityAddTraits(sizeMetric == metric ? .isSelected : [])
                .background(sizeMetric == metric ? Color.accentColor.opacity(0.2) : Color.clear)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
    }
}

// MARK: - Breadcrumb Bar

struct BreadcrumbBar: View {
    let breadcrumbs: [FileNode]
    let onNavigate: (FileNode) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(breadcrumbs.enumerated()), id: \.element.id) { index, node in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    Button {
                        onNavigate(node)
                    } label: {
                        Text(node.name)
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(index == breadcrumbs.count - 1 ? .primary : .secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }
}

// MARK: - Focused Value for Menu Commands

struct OpenFolderActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ZoomInActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ZoomOutActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ResetZoomActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var openFolderAction: (() -> Void)? {
        get { self[OpenFolderActionKey.self] }
        set { self[OpenFolderActionKey.self] = newValue }
    }

    var zoomInAction: (() -> Void)? {
        get { self[ZoomInActionKey.self] }
        set { self[ZoomInActionKey.self] = newValue }
    }

    var zoomOutAction: (() -> Void)? {
        get { self[ZoomOutActionKey.self] }
        set { self[ZoomOutActionKey.self] = newValue }
    }

    var resetZoomAction: (() -> Void)? {
        get { self[ResetZoomActionKey.self] }
        set { self[ResetZoomActionKey.self] = newValue }
    }
}
