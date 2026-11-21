import CoreGraphics
import Foundation
import Testing
@testable import MacDirStat

@Test func extensionKeyNormalizationAndNoExtHandling() {
    #expect(ExtensionPalette.extensionKey(for: "model.gguf") == ".gguf")
    #expect(ExtensionPalette.extensionKey(for: "DATA.ARCHIVE") == ".archive")
    #expect(ExtensionPalette.extensionKey(for: "libcore.rlib") == ".rlib")
    #expect(ExtensionPalette.extensionKey(for: ".hidden.txt") == ".txt")
    #expect(ExtensionPalette.extensionKey(for: "Makefile") == "(no ext)")
    #expect(ExtensionPalette.extensionKey(for: ".gitignore") == "(no ext)")
    #expect(ExtensionPalette.extensionKey(for: ".DS_Store") == "(no ext)")
    #expect(ExtensionPalette.extensionKey(for: "trailing.") == "(no ext)")
    #expect(ExtensionPalette.extensionKey(for: "") == "(no ext)")
}

@Test func extensionPaletteRanksByTotalBytesAndAssignsVibrantTopColors() {
    let root = FileNode(inode: 1, name: "root", isDirectory: true)
    let sub = FileNode(inode: 2, name: "sub", isDirectory: true)
    root.addChild(sub)

    let archive = FileNode(inode: 3, name: "backup.ARCHIVE", isDirectory: false, ownSize: 100, allocatedSize: 500)
    let rlib = FileNode(inode: 4, name: "libstd.rlib", isDirectory: false, ownSize: 200, allocatedSize: 300)
    let noExt1 = FileNode(inode: 5, name: "Makefile", isDirectory: false, ownSize: 50, allocatedSize: 150)
    let noExt2 = FileNode(inode: 6, name: ".env", isDirectory: false, ownSize: 25, allocatedSize: 50)

    root.addChild(archive)
    sub.addChild(rlib)
    sub.addChild(noExt1)
    root.addChild(noExt2)
    root.computeAggregates()

    let palette = ExtensionPalette.build(root: root, sizeMetric: .allocatedSize)
    #expect(palette.summaries.count == 3)

    #expect(palette.summaries[0].extensionKey == ".archive")
    #expect(palette.summaries[0].totalBytes == 500)
    #expect(palette.summaries[0].fileCount == 1)
    #expect(abs(palette.summaries[0].fraction - 0.5) < 0.0001)
    #expect(palette.summaries[0].color == RGBColor(hex: "#E53935"))

    #expect(palette.summaries[1].extensionKey == ".rlib")
    #expect(palette.summaries[1].totalBytes == 300)
    #expect(palette.summaries[1].fileCount == 1)
    #expect(abs(palette.summaries[1].fraction - 0.3) < 0.0001)
    #expect(palette.summaries[1].color == RGBColor(hex: "#1E88E5"))

    #expect(palette.summaries[2].extensionKey == "(no ext)")
    #expect(palette.summaries[2].totalBytes == 200)
    #expect(palette.summaries[2].fileCount == 2)
    #expect(abs(palette.summaries[2].fraction - 0.2) < 0.0001)
    #expect(palette.summaries[2].color == RGBColor(hex: "#43A047"))

    // Verify SizeMetric.fileSize changes ranking when ownSize differs from allocatedSize
    let fileSizePalette = ExtensionPalette.build(root: root, sizeMetric: .fileSize)
    #expect(fileSizePalette.summaries[0].extensionKey == ".rlib")
    #expect(fileSizePalette.summaries[0].totalBytes == 200)
}

@Test func extensionPaletteEmptyRootAndTailExtensions() {
    let emptyRoot = FileNode(inode: 1, name: "empty", isDirectory: true)
    emptyRoot.computeAggregates()
    let emptyPalette = ExtensionPalette.build(root: emptyRoot)
    #expect(emptyPalette.summaries.isEmpty)

    // 22 distinct extensions: top 18 get unique vibrant colors, tail 4 get distinct muted colors
    let manyRoot = FileNode(inode: 10, name: "many", isDirectory: true)
    for idx in 0..<22 {
        let bytes = Int64(1000 - idx * 10)
        let file = FileNode(
            inode: UInt64(100 + idx),
            name: "file_\(idx).ext\(idx)",
            isDirectory: false,
            ownSize: bytes,
            allocatedSize: bytes
        )
        manyRoot.addChild(file)
    }
    manyRoot.computeAggregates()

    let manyPalette = ExtensionPalette.build(root: manyRoot)
    #expect(manyPalette.summaries.count == 22)
    let top18Colors = Set(manyPalette.summaries.prefix(18).map(\.color))
    #expect(top18Colors.count == 18)

    let tailColors = manyPalette.summaries.dropFirst(18).map(\.color)
    #expect(tailColors.count == 4)
    #expect(Set(tailColors).count >= 3)
}

@Test func cushionSurfaceNormalsBrightenTopLeftAndStayClamped() {
    let rect = TreemapRect(x: 10, y: 20, width: 100, height: 80)
    var surface = CushionSurface.zero
    surface.addRidge(in: rect, height: CushionOptions.winDirStat.height)

    let topLeftIntensity = surface.intensity(atX: 12, y: 22)
    let centerIntensity = surface.intensity(atX: 60, y: 60)
    let bottomRightIntensity = surface.intensity(atX: 108, y: 98)

    #expect(topLeftIntensity > centerIntensity)
    #expect(centerIntensity > bottomRightIntensity)
    #expect(topLeftIntensity <= 1.0 && topLeftIntensity >= 0.0)
    #expect(bottomRightIntensity <= 1.0 && bottomRightIntensity >= 0.0)

    // Degenerate zero-size rect must not introduce NaN
    var zeroSurface = CushionSurface.zero
    zeroSurface.addRidge(in: TreemapRect(x: 0, y: 0, width: 0, height: 50), height: 0.4)
    let safeIntensity = zeroSurface.intensity(atX: 0, y: 10)
    #expect(!safeIntensity.isNaN)
    #expect(safeIntensity >= 0.0 && safeIntensity <= 1.0)
}

@Test func treemapLayoutAndCushionRendererProduceExpectedShadedCGImage() throws {
    let root = FileNode(inode: 1, name: "project", isDirectory: true)
    let folder = FileNode(inode: 2, name: "target", isDirectory: true)
    let fileA = FileNode(inode: 3, name: "weights.gguf", isDirectory: false, ownSize: 600, allocatedSize: 600)
    let fileB = FileNode(inode: 4, name: "libapp.rlib", isDirectory: false, ownSize: 300, allocatedSize: 300)
    let fileC = FileNode(inode: 5, name: "README", isDirectory: false, ownSize: 100, allocatedSize: 100)
    folder.addChild(fileB)
    folder.addChild(fileC)
    root.addChild(fileA)
    root.addChild(folder)
    root.computeAggregates()

    let palette = ExtensionPalette.build(root: root, sizeMetric: .allocatedSize)
    let engine = TreemapLayoutEngine()
    let logicalSize = CGSize(width: 200, height: 100)
    let bounds = TreemapRect(x: 0, y: 0, width: logicalSize.width, height: logicalSize.height)
    let items = engine.layout(root: root, in: bounds, sizeMetric: .allocatedSize, palette: palette)

    let leafItems = items.filter(\.isLeaf)
    #expect(leafItems.count == 3)
    #expect(items.contains(where: { $0.node.id == folder.id && !$0.isLeaf }))

    let renderer = TreemapCushionRenderer()
    let scale: CGFloat = 2.0
    let image = try #require(renderer.renderImage(items: items, size: logicalSize, scale: scale))
    #expect(image.width == 400)
    #expect(image.height == 200)

    let data = try #require(image.dataProvider?.data) as Data
    let bytes = [UInt8](data)
    #expect(bytes.count == 400 * 200 * 4)

    // Verify pixels are not all black/empty and have shading variation
    var nonBlackCount = 0
    var distinctRedValues = Set<UInt8>()
    for offset in stride(from: 0, to: bytes.count, by: 4) {
        let r = bytes[offset]
        let g = bytes[offset + 1]
        let b = bytes[offset + 2]
        if r > 0 || g > 0 || b > 0 {
            nonBlackCount += 1
        }
        distinctRedValues.insert(r)
    }
    #expect(nonBlackCount == 400 * 200)
    #expect(distinctRedValues.count > 10)

    // Verify highlighting dims non-matching extensions
    let highlighted = try #require(
        renderer.renderImage(items: items, size: logicalSize, scale: scale, highlightedExtension: ".gguf")
    )
    let highlightedBytes = [UInt8](try #require(highlighted.dataProvider?.data) as Data)
    let sumNormal = bytes.reduce(0) { $0 + Int($1) }
    let sumHighlighted = highlightedBytes.reduce(0) { $0 + Int($1) }
    #expect(sumHighlighted < sumNormal)
}
