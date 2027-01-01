import SwiftUI
import SpitiPlatform
import SpitiDesignSystem
import UniformTypeIdentifiers
import UIKit
import SpitiCore

/// Native downloading placeholder shown while a peer-synced attachment blob is still streaming.
struct AttachmentDownloadingView: View {
    let filename: String
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text(filename.isEmpty ? "Attachment" : filename)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("Downloading…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.7), lineWidth: 2.5)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Downloading \(filename.isEmpty ? "attachment" : filename)")
    }
}

/// Inline audio/voice-note player using native `Button` and native `Slider`.
struct InlineAudioAttachmentView: View {
    let url: URL
    let filename: String
    let isSelected: Bool
    var coordinator: AudioPlaybackCoordinator
    let onSelect: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0

    private var isActiveTrack: Bool {
        coordinator.activeAssetPath == url.path
    }

    private var isPlaying: Bool {
        isActiveTrack && coordinator.isPlaying
    }

    private var displayCurrentTime: TimeInterval {
        if isScrubbing { return scrubValue }
        return isActiveTrack ? coordinator.currentTime : 0
    }

    private var displayDuration: TimeInterval {
        if isActiveTrack && coordinator.duration > 0 {
            return coordinator.duration
        }
        return 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    coordinator.togglePlayPause(assetPath: url.path, fileURL: url)
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(isPlaying ? "Pause \(filename)" : "Play \(filename)")

                VStack(alignment: .leading, spacing: 4) {
                    Text(filename)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Slider(
                        value: Binding(
                            get: { min(displayCurrentTime, displayDuration) },
                            set: { newValue in
                                scrubValue = newValue
                                if isActiveTrack {
                                    coordinator.seek(assetPath: url.path, to: newValue)
                                }
                            }
                        ),
                        in: 0...max(displayDuration, 0.01),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing && isActiveTrack {
                                coordinator.seek(assetPath: url.path, to: scrubValue)
                            }
                        }
                    )
                    .disabled(!isActiveTrack)
                    .accessibilityLabel("Playback position")

                    HStack {
                        Text(Self.formatTime(displayCurrentTime))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if isActiveTrack && coordinator.duration > 0 {
                            Text(Self.formatTime(coordinator.duration))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.7), lineWidth: 2.5)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            onSelect()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active && isPlaying {
                coordinator.pause()
            }
        }
        .onDisappear {
            if isPlaying {
                coordinator.pause()
            }
        }
    }

    private static func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

/// Generic file chip for PDFs and all non-image/non-audio attachments; backed by native `UIButton`
/// (`UIButton.Configuration`) and opens via `QuickLookPreview`.
struct FileAttachmentChipView: View {
    let filename: String
    let byteSize: UInt64?
    let isSelected: Bool
    let onOpen: () -> Void

    private var symbolName: String {
        let ext = URL(fileURLWithPath: filename).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else {
            return "doc"
        }
        if type.conforms(to: .pdf) {
            return "doc.richtext"
        }
        if type.conforms(to: .archive) {
            return "doc.zipper"
        }
        if type.conforms(to: .movie) || type.conforms(to: .video) {
            return "film"
        }
        if type.conforms(to: .spreadsheet) {
            return "tablecells"
        }
        if type.conforms(to: .text) {
            return "doc.text"
        }
        return "doc"
    }

    private var formattedSize: String? {
        guard let byteSize, byteSize > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
    }

    var body: some View {
        NativeFileAttachmentButton(
            title: filename.isEmpty ? "Attachment" : filename,
            subtitle: formattedSize,
            symbolName: symbolName,
            onTap: onOpen
        )
        .fixedSize(horizontal: false, vertical: true)
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.7), lineWidth: 2.5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel("Open \(filename.isEmpty ? "attachment" : filename)")
    }
}

private struct NativeFileAttachmentButton: UIViewRepresentable {
    let title: String
    let subtitle: String?
    let symbolName: String
    let onTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap)
    }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.contentHorizontalAlignment = .leading
        button.addTarget(context.coordinator, action: #selector(Coordinator.handleTap), for: .touchUpInside)
        applyConfiguration(to: button)
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        context.coordinator.onTap = onTap
        applyConfiguration(to: uiView)
    }

    private func applyConfiguration(to button: UIButton) {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .secondarySystemGroupedBackground
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.title = title
        config.subtitle = subtitle
        config.titleLineBreakMode = .byTruncatingMiddle
        config.subtitleLineBreakMode = .byTruncatingTail
        config.image = UIImage(systemName: symbolName)
        config.imagePadding = 12
        config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
        button.configuration = config
    }

    final class Coordinator: NSObject {
        var onTap: () -> Void
        init(onTap: @escaping () -> Void) { self.onTap = onTap }
        @objc func handleTap() { onTap() }
    }
}
