import Foundation
import MacDirStatProviders
import SwiftUI

extension Color {
    /// Parses "#RRGGBB"; falls back to gray.
    init(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt64(digits, radix: 16) ?? 0x8A8A8A
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

struct DevCacheBadge: View {
    let kind: DevCacheKind

    var body: some View {
        let tint = Color(hex: kind.badgeColorHex)
        Text(kind.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.18), in: Capsule())
            .foregroundStyle(tint)
    }
}

struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }
}

struct TrashConfirmationSheet: View {
    let request: PendingTrashRequest
    let isExecuting: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var isShellAction: Bool {
        if case .shellCommand = request.action { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: isShellAction ? "terminal.fill" : "trash.fill")
                    .font(.title)
                    .foregroundStyle(.red)
                    .frame(width: 36, height: 36)
                    .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 2) {
                    Text(request.title)
                        .font(.headline)
                    Text("Review the target and size before confirming.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                if let path = request.path {
                    LabeledContent("Path") {
                        Text(path)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(3)
                            .multilineTextAlignment(.trailing)
                    }
                }

                LabeledContent("Command / Action") {
                    Text(request.action.preview)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(4)
                        .multilineTextAlignment(.trailing)
                }

                Divider()

                LabeledContent("Allocated Size") {
                    Text(ByteFormatter.string(from: request.allocatedBytes))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }

                if request.apparentBytes != request.allocatedBytes {
                    LabeledContent("Apparent Size") {
                        Text(ByteFormatter.string(from: request.apparentBytes))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))

            if !request.detail.isEmpty {
                Text(request.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isExecuting)

                Button(role: .destructive, action: onConfirm) {
                    if isExecuting {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.horizontal, 8)
                    } else {
                        Text(isShellAction ? "Run Cleanup" : "Move to Trash")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(isExecuting)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
