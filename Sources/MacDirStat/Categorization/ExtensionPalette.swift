import CoreGraphics
import Foundation
import SwiftUI

struct RGBColor: Sendable, Equatable, Hashable {
    let red: Double
    let green: Double
    let blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = min(1.0, max(0.0, red))
        self.green = min(1.0, max(0.0, green))
        self.blue = min(1.0, max(0.0, blue))
    }

    init(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt64(digits, radix: 16) ?? 0x8A8A8A
        self.init(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    var swiftUIColor: Color {
        Color(red: red, green: green, blue: blue)
    }

    var cgColor: CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: 1.0)
    }
}

struct ExtensionSummary: Identifiable, Sendable, Equatable {
    var id: String { extensionKey }
    let extensionKey: String
    let totalBytes: Int64
    let fileCount: Int
    let fraction: Double
    let color: RGBColor
}

struct ExtensionPaletteData: Sendable, Equatable {
    let summaries: [ExtensionSummary]
    let colorByExtension: [String: RGBColor]

    static let empty = ExtensionPaletteData(summaries: [], colorByExtension: [:])

    func color(forExtensionKey key: String) -> RGBColor {
        colorByExtension[key] ?? ExtensionPalette.mutedColor(for: key)
    }

    func color(for filename: String) -> RGBColor {
        color(forExtensionKey: ExtensionPalette.extensionKey(for: filename))
    }
}

enum ExtensionPalette {
    static let noExtensionKey = "(no ext)"
    static let directoryFallbackColor = RGBColor(red: 0.34, green: 0.37, blue: 0.42)

    static let vibrantColors: [RGBColor] = [
        RGBColor(hex: "#E53935"), // bright crimson
        RGBColor(hex: "#1E88E5"), // vivid blue
        RGBColor(hex: "#43A047"), // bright emerald
        RGBColor(hex: "#FDD835"), // bright gold
        RGBColor(hex: "#D81B60"), // vivid magenta
        RGBColor(hex: "#00ACC1"), // bright cyan
        RGBColor(hex: "#FB8C00"), // vivid orange
        RGBColor(hex: "#8E24AA"), // bright purple
        RGBColor(hex: "#7CB342"), // lime
        RGBColor(hex: "#29B6F6"), // sky
        RGBColor(hex: "#FFB300"), // amber
        RGBColor(hex: "#FF7043"), // coral
        RGBColor(hex: "#26A69A"), // teal
        RGBColor(hex: "#5C6BC0"), // indigo
        RGBColor(hex: "#EC407A"), // pink
        RGBColor(hex: "#C0CA33"), // chartreuse
        RGBColor(hex: "#AB47BC"), // violet
        RGBColor(hex: "#26C6DA"), // turquoise
    ]

    /// Extracts a lowercased `.ext` key, or `"(no ext)"` when there is no extension
    /// (including dotfiles with only a leading dot or names ending in a trailing dot).
    static func extensionKey(for filename: String) -> String {
        let utf8 = filename.utf8
        guard let lastDot = utf8.lastIndex(of: UInt8(ascii: ".")) else {
            return noExtensionKey
        }
        if lastDot == utf8.startIndex {
            return noExtensionKey
        }
        let afterDot = utf8.index(after: lastDot)
        guard afterDot < utf8.endIndex else {
            return noExtensionKey
        }
        return String(Substring(utf8[lastDot...])).lowercased()
    }

    static func summarize(root: FileNode, sizeMetric: SizeMetric = .allocatedSize) -> [ExtensionSummary] {
        build(root: root, sizeMetric: sizeMetric).summaries
    }

    static func build(root: FileNode, sizeMetric: SizeMetric = .allocatedSize) -> ExtensionPaletteData {
        var totals: [String: (bytes: Int64, count: Int)] = [:]
        totals.reserveCapacity(64)
        var grandTotalBytes: Int64 = 0

        var stack: [FileNode] = [root]
        stack.reserveCapacity(256)

        while let current = stack.popLast() {
            if current.isDirectory {
                for child in current.children {
                    stack.append(child)
                }
            } else {
                let bytes = current.size(for: sizeMetric)
                let key = extensionKey(for: current.name)
                var entry = totals[key] ?? (0, 0)
                entry.bytes += bytes
                entry.count += 1
                totals[key] = entry
                grandTotalBytes += bytes
            }
        }

        guard !totals.isEmpty else { return .empty }

        let ranked = totals.sorted { lhs, rhs in
            if lhs.value.bytes != rhs.value.bytes {
                return lhs.value.bytes > rhs.value.bytes
            }
            if lhs.value.count != rhs.value.count {
                return lhs.value.count > rhs.value.count
            }
            return lhs.key < rhs.key
        }

        let denom = grandTotalBytes > 0 ? Double(grandTotalBytes) : 1.0
        var summaries: [ExtensionSummary] = []
        summaries.reserveCapacity(ranked.count)
        var colorMap: [String: RGBColor] = [:]
        colorMap.reserveCapacity(ranked.count)

        for (index, item) in ranked.enumerated() {
            let color: RGBColor = if index < vibrantColors.count {
                vibrantColors[index]
            } else {
                mutedColor(for: item.key)
            }
            let fraction = grandTotalBytes > 0 ? Double(item.value.bytes) / denom : 0.0
            summaries.append(ExtensionSummary(
                extensionKey: item.key,
                totalBytes: item.value.bytes,
                fileCount: item.value.count,
                fraction: fraction,
                color: color
            ))
            colorMap[item.key] = color
        }

        return ExtensionPaletteData(summaries: summaries, colorByExtension: colorMap)
    }

    /// Deterministic muted hue-wheel color for tail extensions beyond the vibrant palette.
    static func mutedColor(for extensionKey: String) -> RGBColor {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in extensionKey.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let hue = Double(hash % 3600) / 3600.0
        return hslToRGB(hue: hue, saturation: 0.48, lightness: 0.56)
    }

    private static func hslToRGB(hue: Double, saturation: Double, lightness: Double) -> RGBColor {
        let c = (1.0 - abs(2.0 * lightness - 1.0)) * saturation
        let hPrime = hue * 6.0
        let x = c * (1.0 - abs(hPrime.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = lightness - c / 2.0

        let (r1, g1, b1): (Double, Double, Double) = switch Int(hPrime) % 6 {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        return RGBColor(red: r1 + m, green: g1 + m, blue: b1 + m)
    }
}
