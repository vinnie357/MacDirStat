import SwiftUI

struct ScanProgressView: View {
    let fileCount: Int
    let byteCount: Int64
    let currentPath: String
    let onCancel: () -> Void

    @State private var startedAt = Date()

    var body: some View {
        VStack(spacing: 20) {
            ProgressView()
                .scaleEffect(1.5)
                .padding(.bottom, 8)

            Text("Scanning...")
                .font(.title2.bold())

            TimelineView(.periodic(from: .now, by: 0.2)) { context in
                let elapsed = max(0.05, context.date.timeIntervalSince(startedAt))
                let filesPerSecond = fileCount > 0 ? Int(Double(fileCount) / elapsed) : 0

                VStack(spacing: 10) {
                    HStack(spacing: 24) {
                        Label {
                            Text("\(fileCount.formatted()) files")
                        } icon: {
                            Image(systemName: "doc.fill")
                        }

                        Label {
                            Text("\(ByteFormatter.string(from: byteCount)) allocated")
                        } icon: {
                            Image(systemName: "internaldrive.fill")
                        }
                    }
                    .font(.title3)
                    .monospacedDigit()

                    HStack(spacing: 18) {
                        Label {
                            Text("\(filesPerSecond.formatted()) files/s")
                        } icon: {
                            Image(systemName: "bolt.fill")
                        }

                        Text("•")
                            .foregroundStyle(.tertiary)

                        Label {
                            Text(Self.formatElapsed(elapsed))
                        } icon: {
                            Image(systemName: "timer")
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                    Text(currentPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 440)
                }
            }

            Text("Cloud-only folder contents are not downloaded. Skipped folders are reported in the results.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)

            Button("Cancel", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
        }
        .padding(40)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: fileCount) { _, newCount in
            if newCount == 0 && byteCount == 0 {
                startedAt = Date()
            }
        }
    }

    nonisolated static func formatElapsed(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            return String(format: "%.1fs elapsed", clamped)
        }
        let minutes = Int(clamped) / 60
        let remainder = clamped - Double(minutes * 60)
        return String(format: "%dm %04.1fs elapsed", minutes, remainder)
    }
}
