import CoreGraphics
import Foundation
import SwiftUI

struct TreemapCushionRenderer: Sendable {
    let options: CushionOptions

    init(options: CushionOptions = .winDirStat) {
        self.options = options
    }

    /// Renders all cushion leaf and fallback surfaces into a single RGBA `CGImage`
    /// using van Wijk & van de Wetering (1999) parabolic shading. Safe to run off the main thread.
    func renderImage(
        items: [TreemapItem],
        size: CGSize,
        scale: CGFloat = 2.0,
        highlightedExtension: String? = nil
    ) -> CGImage? {
        let clampedScale = max(1.0, Double(scale))
        let pixelWidth = Int((Double(size.width) * clampedScale).rounded())
        let pixelHeight = Int((Double(size.height) * clampedScale).rounded())
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        let byteCount = pixelWidth * pixelHeight * 4
        var buffer = [UInt8](repeating: 0, count: byteCount)

        // Initialize background to deep neutral slate with opaque alpha
        buffer.withUnsafeMutableBufferPointer { ptr in
            var i = 0
            while i < byteCount {
                ptr[i] = 24
                ptr[i + 1] = 25
                ptr[i + 2] = 30
                ptr[i + 3] = 255
                i += 4
            }

            let invScale = 1.0 / clampedScale
            let ambient = options.ambientLight
            let oneMinusAmbient = 1.0 - ambient
            let brightness = options.brightness
            let lx = options.lightX
            let ly = options.lightY
            let lz = options.lightZ

            for item in items where item.isFallbackSurface {
                let minX = max(0, Int((item.rect.x * clampedScale).rounded()))
                let maxX = min(pixelWidth, Int(((item.rect.x + item.rect.width) * clampedScale).rounded()))
                let minY = max(0, Int((item.rect.y * clampedScale).rounded()))
                let maxY = min(pixelHeight, Int(((item.rect.y + item.rect.height) * clampedScale).rounded()))
                guard maxX > minX, maxY > minY else { continue }

                let isHighlightedMatch: Bool
                let highlightFactor: Double
                if let targetExt = highlightedExtension {
                    isHighlightedMatch = item.isLeaf && item.extensionKey == targetExt
                    highlightFactor = isHighlightedMatch ? 1.18 : 0.34
                } else {
                    isHighlightedMatch = false
                    highlightFactor = 1.0
                }

                let rScale = item.rgbColor.red * 255.0 * highlightFactor
                let gScale = item.rgbColor.green * 255.0 * highlightFactor
                let bScale = item.rgbColor.blue * 255.0 * highlightFactor

                let xx2 = 2.0 * item.surface.xx
                let xCoeff = item.surface.x
                let yy2 = 2.0 * item.surface.yy
                let yCoeff = item.surface.y

                for iy in minY..<maxY {
                    let py = (Double(iy) + 0.5) * invScale
                    let ny = -(yy2 * py + yCoeff)
                    let ny2 = ny * ny
                    let nyLight = ny * ly + lz
                    let rowOffset = iy * pixelWidth * 4

                    for ix in minX..<maxX {
                        if isHighlightedMatch,
                           (maxX - minX) >= 4, (maxY - minY) >= 4,
                           (ix == minX || ix == maxX - 1 || iy == minY || iy == maxY - 1) {
                            let offset = rowOffset + ix * 4
                            ptr[offset] = 255
                            ptr[offset + 1] = 255
                            ptr[offset + 2] = 255
                            ptr[offset + 3] = 255
                            continue
                        }

                        let px = (Double(ix) + 0.5) * invScale
                        let nx = -(xx2 * px + xCoeff)
                        let invLen = 1.0 / sqrt(nx * nx + ny2 + 1.0)
                        let cosa = (nx * lx + nyLight) * invLen
                        let lit = ambient + oneMinusAmbient * (cosa > 0.0 ? cosa : 0.0)
                        let intensity = min(1.0, max(0.0, brightness * lit))

                        let offset = rowOffset + ix * 4
                        ptr[offset] = UInt8(min(255.0, max(0.0, rScale * intensity)))
                        ptr[offset + 1] = UInt8(min(255.0, max(0.0, gScale * intensity)))
                        ptr[offset + 2] = UInt8(min(255.0, max(0.0, bScale * intensity)))
                        ptr[offset + 3] = 255
                    }
                }
            }
        }

        let data = Data(buffer) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        return CGImage(
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: pixelWidth * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

struct TreemapOverlayRenderer {
    let items: [TreemapItem]
    let selectedRect: TreemapRect?
    let hoveredItemID: Int?
    let zoomScale: CGFloat
    let panOffset: CGPoint
    let showLabels: Bool
    let sizeMetric: SizeMetric

    func drawLabels(in context: inout GraphicsContext, size: CGSize) {
        guard showLabels else { return }
        let viewport = CGRect(origin: .zero, size: size)

        for item in items where item.isLeaf && !item.node.isDirectory {
            let screenRect = CGRect(
                x: panOffset.x + item.rect.x * zoomScale,
                y: panOffset.y + item.rect.y * zoomScale,
                width: item.rect.width * zoomScale,
                height: item.rect.height * zoomScale
            )
            guard screenRect.width > 120, screenRect.height > 34 else { continue }
            guard screenRect.intersects(viewport) else { continue }

            let labelRect = CGRect(
                x: screenRect.minX + 5,
                y: screenRect.minY + 4,
                width: screenRect.width - 10,
                height: 15
            )
            let nameShadow = Text(item.node.name)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.black.opacity(0.65))
            context.draw(nameShadow, in: labelRect.offsetBy(dx: 0.5, dy: 0.5))

            let nameText = Text(item.node.name)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
            context.draw(nameText, in: labelRect)

            let sizeRect = CGRect(
                x: screenRect.minX + 5,
                y: screenRect.minY + 18,
                width: screenRect.width - 10,
                height: 13
            )
            let sizeText = Text(ByteFormatter.string(from: item.node.size(for: sizeMetric)))
                .font(.system(size: 9))
                .foregroundColor(.white.opacity(0.75))
            context.draw(sizeText, in: sizeRect)
        }
    }

    func drawHighlights(in context: inout GraphicsContext) {
        if let hoveredID = hoveredItemID,
           let item = items.first(where: { $0.id == hoveredID }) {
            let screenRect = CGRect(
                x: panOffset.x + item.rect.x * zoomScale,
                y: panOffset.y + item.rect.y * zoomScale,
                width: item.rect.width * zoomScale,
                height: item.rect.height * zoomScale
            )
            let path = Path(screenRect.insetBy(dx: 0.5, dy: 0.5))
            context.fill(path, with: .color(.white.opacity(0.18)))
            context.stroke(path, with: .color(.white.opacity(0.85)), lineWidth: 1.0)
        }

        if let rect = selectedRect {
            let screenRect = CGRect(
                x: panOffset.x + rect.x * zoomScale,
                y: panOffset.y + rect.y * zoomScale,
                width: rect.width * zoomScale,
                height: rect.height * zoomScale
            )
            let outer = Path(screenRect.insetBy(dx: 1.0, dy: 1.0))
            let inner = Path(screenRect.insetBy(dx: 2.0, dy: 2.0))
            context.stroke(outer, with: .color(.white), lineWidth: 2.5)
            context.stroke(inner, with: .color(Color(red: 1.0, green: 0.14, blue: 0.24)), lineWidth: 1.5)
        }
    }
}
