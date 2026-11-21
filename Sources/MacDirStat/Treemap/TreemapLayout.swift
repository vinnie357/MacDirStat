import CoreGraphics
import Foundation

struct TreemapRect: Sendable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var area: Double { width * height }
    var minSide: Double { min(width, height) }

    func contains(point: CGPoint) -> Bool {
        point.x >= x && point.x <= x + width &&
        point.y >= y && point.y <= y + height
    }
}

struct CushionOptions: Sendable, Equatable {
    let brightness: Double
    let height: Double
    let scaleFactor: Double
    let ambientLight: Double
    let lightX: Double
    let lightY: Double
    let lightZ: Double

    static let winDirStat = CushionOptions()

    init(
        brightness: Double = 0.84,
        height: Double = 0.40,
        scaleFactor: Double = 0.90,
        ambientLight: Double = 0.15,
        lightVector: (x: Double, y: Double, z: Double) = (-1.0, -1.0, 1.0)
    ) {
        self.brightness = min(1.0, max(0.0, brightness))
        self.height = max(0.0, height)
        self.scaleFactor = max(0.0, scaleFactor)
        self.ambientLight = min(1.0, max(0.0, ambientLight))
        let len = sqrt(
            lightVector.x * lightVector.x +
            lightVector.y * lightVector.y +
            lightVector.z * lightVector.z
        )
        if len > 1e-12 {
            self.lightX = lightVector.x / len
            self.lightY = lightVector.y / len
            self.lightZ = lightVector.z / len
        } else {
            let invSqrt3 = 1.0 / sqrt(3.0)
            self.lightX = -invSqrt3
            self.lightY = -invSqrt3
            self.lightZ = invSqrt3
        }
    }
}

/// Parabolic surface coefficients for van Wijk & van de Wetering (1999) Cushion Treemaps:
/// `z(px, py) = xx * px^2 + x * px + yy * py^2 + y * py + c`.
struct CushionSurface: Sendable, Equatable {
    var xx: Double
    var x: Double
    var yy: Double
    var y: Double

    static let zero = CushionSurface(xx: 0, x: 0, yy: 0, y: 0)

    mutating func addRidge(in rect: TreemapRect, height h: Double) {
        guard rect.width > 1e-3, rect.height > 1e-3, h > 0 else { return }
        let x1 = rect.x
        let x2 = rect.x + rect.width
        let y1 = rect.y
        let y2 = rect.y + rect.height

        let wf = (4.0 * h) / rect.width
        xx -= wf
        x += wf * (x1 + x2)

        let hf = (4.0 * h) / rect.height
        yy -= hf
        y += hf * (y1 + y2)
    }

    func addingRidge(in rect: TreemapRect, height h: Double) -> CushionSurface {
        var copy = self
        copy.addRidge(in: rect, height: h)
        return copy
    }

    @inline(__always)
    func normal(atX px: Double, y py: Double) -> (nx: Double, ny: Double, nz: Double) {
        let nx = -(2.0 * xx * px + x)
        let ny = -(2.0 * yy * py + y)
        return (nx, ny, 1.0)
    }

    @inline(__always)
    func intensity(atX px: Double, y py: Double, options: CushionOptions = .winDirStat) -> Double {
        let nx = -(2.0 * xx * px + x)
        let ny = -(2.0 * yy * py + y)
        let invLen = 1.0 / sqrt(nx * nx + ny * ny + 1.0)
        let cosa = (nx * options.lightX + ny * options.lightY + options.lightZ) * invLen
        let lit = options.ambientLight + (1.0 - options.ambientLight) * max(0.0, cosa)
        return min(1.0, max(0.0, options.brightness * lit))
    }
}

struct TreemapItem: Identifiable, Sendable {
    let id: Int
    let node: FileNode
    let rect: TreemapRect
    let depth: Int
    let isLeaf: Bool
    let isFallbackSurface: Bool
    let extensionKey: String
    let rgbColor: RGBColor
    let surface: CushionSurface

    var color: CGColor { rgbColor.cgColor }
}

struct TreemapLayoutEngine: Sendable {
    let maxDepth: Int
    let minPixelArea: Double
    let cushionOptions: CushionOptions

    init(
        maxDepth: Int = 32,
        minPixelArea: Double = 2.0,
        cushionOptions: CushionOptions = .winDirStat
    ) {
        self.maxDepth = maxDepth
        self.minPixelArea = minPixelArea
        self.cushionOptions = cushionOptions
    }

    func layout(
        root: FileNode,
        in bounds: TreemapRect,
        sizeMetric: SizeMetric = .allocatedSize,
        palette: ExtensionPaletteData? = nil
    ) -> [TreemapItem] {
        let resolvedPalette = palette ?? ExtensionPalette.build(root: root, sizeMetric: sizeMetric)
        var items: [TreemapItem] = []
        items.reserveCapacity(8192)
        var nextID = 0
        layoutNode(
            root,
            in: bounds,
            depth: 0,
            surface: .zero,
            sizeMetric: sizeMetric,
            palette: resolvedPalette,
            items: &items,
            nextID: &nextID
        )
        return items
    }

    private func representativeColor(for node: FileNode, palette: ExtensionPaletteData) -> RGBColor {
        var cursor: FileNode? = node
        for _ in 0..<8 {
            guard let current = cursor else { break }
            if !current.isDirectory {
                return palette.color(for: current.name)
            }
            cursor = current.children.first
        }
        return ExtensionPalette.directoryFallbackColor
    }

    private func layoutNode(
        _ node: FileNode,
        in bounds: TreemapRect,
        depth: Int,
        surface: CushionSurface,
        sizeMetric: SizeMetric,
        palette: ExtensionPaletteData,
        items: inout [TreemapItem],
        nextID: inout Int
    ) {
        guard bounds.area >= minPixelArea, bounds.width >= 0.5, bounds.height >= 0.5 else { return }

        let ridgeHeight = cushionOptions.height * pow(cushionOptions.scaleFactor, Double(depth))
        let nodeSurface = surface.addingRidge(in: bounds, height: ridgeHeight)

        // Leaf node (file or empty/maxDepth directory)
        if !node.isDirectory || node.children.isEmpty || depth >= maxDepth {
            let extKey = node.isDirectory ? "" : ExtensionPalette.extensionKey(for: node.name)
            let rgb = node.isDirectory
                ? representativeColor(for: node, palette: palette)
                : palette.color(forExtensionKey: extKey)
            let itemID = nextID; nextID += 1
            items.append(TreemapItem(
                id: itemID,
                node: node,
                rect: bounds,
                depth: depth,
                isLeaf: true,
                isFallbackSurface: true,
                extensionKey: extKey,
                rgbColor: rgb,
                surface: nodeSurface
            ))
            return
        }

        let children = node.children
            .filter { $0.size(for: sizeMetric) > 0 }
            .sorted { $0.size(for: sizeMetric) > $1.size(for: sizeMetric) }

        guard !children.isEmpty else {
            let itemID = nextID; nextID += 1
            items.append(TreemapItem(
                id: itemID,
                node: node,
                rect: bounds,
                depth: depth,
                isLeaf: true,
                isFallbackSurface: true,
                extensionKey: "",
                rgbColor: ExtensionPalette.directoryFallbackColor,
                surface: nodeSurface
            ))
            return
        }

        let totalSize = Double(children.reduce(0) { $0 + $1.size(for: sizeMetric) })
        guard totalSize > 0 else { return }

        let sizes = children.map { Double($0.size(for: sizeMetric)) / totalSize * bounds.area }
        let rects = squarify(sizes: sizes, in: bounds)

        var hasSkippedChildren = false
        for i in 0..<min(children.count, rects.count) {
            let r = rects[i]
            if r.area < minPixelArea || r.width < 0.5 || r.height < 0.5 {
                hasSkippedChildren = true
                break
            }
        }

        let itemID = nextID; nextID += 1
        items.append(TreemapItem(
            id: itemID,
            node: node,
            rect: bounds,
            depth: depth,
            isLeaf: false,
            isFallbackSurface: hasSkippedChildren,
            extensionKey: "",
            rgbColor: representativeColor(for: node, palette: palette),
            surface: nodeSurface
        ))

        for (i, child) in children.enumerated() where i < rects.count {
            layoutNode(
                child,
                in: rects[i],
                depth: depth + 1,
                surface: nodeSurface,
                sizeMetric: sizeMetric,
                palette: palette,
                items: &items,
                nextID: &nextID
            )
        }
    }

    private func squarify(sizes: [Double], in bounds: TreemapRect) -> [TreemapRect] {
        guard !sizes.isEmpty else { return [] }

        var rects = [TreemapRect](repeating: TreemapRect(x: 0, y: 0, width: 0, height: 0), count: sizes.count)
        var remaining = bounds
        var index = 0

        while index < sizes.count {
            let shortSide = remaining.minSide

            var row: [Int] = [index]
            var rowSum = sizes[index]
            var bestWorst = worstAspectRatio(row: [sizes[index]], totalArea: rowSum, shortSide: shortSide)

            var next = index + 1
            while next < sizes.count {
                let newSum = rowSum + sizes[next]
                var rowSizes = row.map { sizes[$0] }
                rowSizes.append(sizes[next])
                let newWorst = worstAspectRatio(row: rowSizes, totalArea: newSum, shortSide: shortSide)
                if newWorst > bestWorst {
                    break
                }
                bestWorst = newWorst
                row.append(next)
                rowSum = newSum
                next += 1
            }

            let rowFraction = rowSum / (remaining.width * remaining.height)
            let isHorizontal = remaining.width >= remaining.height

            if isHorizontal {
                let rowWidth = remaining.width * rowFraction
                var yOffset = remaining.y
                for idx in row {
                    let itemHeight = (sizes[idx] / rowSum) * remaining.height
                    rects[idx] = TreemapRect(
                        x: remaining.x,
                        y: yOffset,
                        width: rowWidth,
                        height: itemHeight
                    )
                    yOffset += itemHeight
                }
                remaining = TreemapRect(
                    x: remaining.x + rowWidth,
                    y: remaining.y,
                    width: remaining.width - rowWidth,
                    height: remaining.height
                )
            } else {
                let rowHeight = remaining.height * rowFraction
                var xOffset = remaining.x
                for idx in row {
                    let itemWidth = (sizes[idx] / rowSum) * remaining.width
                    rects[idx] = TreemapRect(
                        x: xOffset,
                        y: remaining.y,
                        width: itemWidth,
                        height: rowHeight
                    )
                    xOffset += itemWidth
                }
                remaining = TreemapRect(
                    x: remaining.x,
                    y: remaining.y + rowHeight,
                    width: remaining.width,
                    height: remaining.height - rowHeight
                )
            }

            index = next
        }

        return rects
    }

    private func worstAspectRatio(row: [Double], totalArea: Double, shortSide: Double) -> Double {
        guard shortSide > 0 && totalArea > 0 else { return Double.infinity }
        let s2 = shortSide * shortSide
        var worst: Double = 0
        for size in row {
            guard size > 0 else { continue }
            let ratio = max(
                (s2 * size) / (totalArea * totalArea),
                (totalArea * totalArea) / (s2 * size)
            )
            worst = max(worst, ratio)
        }
        return worst
    }
}
