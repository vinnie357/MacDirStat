import Foundation

/// A rebuildable developer cache that is safe to delete and regenerate.
public enum DevCacheKind: String, Sendable, Codable, CaseIterable, Hashable {
    case zigCache
    case zigOut
    case cargoTarget
    case mixBuild
    case mixDeps
    case nodeModules
    case elixirLS
    case tmpCache
    case claudeScratchpad

    public var label: String {
        switch self {
        case .zigCache: ".zig-cache"
        case .zigOut: "zig-out"
        case .cargoTarget: "Cargo target"
        case .mixBuild: "Mix _build"
        case .mixDeps: "Mix deps"
        case .nodeModules: "node_modules"
        case .elixirLS: ".elixir_ls"
        case .tmpCache: "tmp cache"
        case .claudeScratchpad: "Claude scratchpad"
        }
    }

    public var badgeColorHex: String {
        switch self {
        case .zigCache, .zigOut: "#F7A41D"
        case .cargoTarget: "#DEA584"
        case .mixBuild, .mixDeps, .elixirLS: "#6E4A7E"
        case .nodeModules: "#3C873A"
        case .tmpCache: "#2CB5B5"
        case .claudeScratchpad: "#D97757"
        }
    }
}
