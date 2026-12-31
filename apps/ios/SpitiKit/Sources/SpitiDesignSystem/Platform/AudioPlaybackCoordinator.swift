import AVFoundation
import Foundation
import Observation
import SwiftUI
import SpitiCore

/// Single-instance inline audio player for note audio attachments.
/// Pauses automatically on note switch or app backgrounding.
@MainActor
@Observable
public final class AudioPlaybackCoordinator: NSObject, AVAudioPlayerDelegate {
    public override init() {
        super.init()
    }

    public private(set) var activeAssetPath: String?
    public private(set) var isPlaying: Bool = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var lastError: String?

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var progressTimer: Timer?

    public func isPlaying(assetPath: String) -> Bool {
        activeAssetPath == assetPath && isPlaying
    }

    public func progress(for assetPath: String) -> (current: TimeInterval, duration: TimeInterval) {
        guard activeAssetPath == assetPath else { return (0, 0) }
        return (currentTime, duration)
    }

    public func togglePlayPause(assetPath: String, fileURL: URL) {
        lastError = nil
        if activeAssetPath == assetPath, let player {
            if player.isPlaying {
                player.pause()
                isPlaying = false
                stopTimer()
            } else {
                configurePlaybackSession()
                if player.play() {
                    isPlaying = true
                    startTimer()
                }
            }
            return
        }

        stop()
        configurePlaybackSession()
        do {
            let newPlayer = try AVAudioPlayer(contentsOf: fileURL)
            newPlayer.delegate = self
            newPlayer.prepareToPlay()
            player = newPlayer
            activeAssetPath = assetPath
            duration = newPlayer.duration
            currentTime = 0
            if newPlayer.play() {
                isPlaying = true
                startTimer()
            }
        } catch {
            lastError = "Couldn't play audio file."
            stop()
        }
    }

    public func seek(assetPath: String, to time: TimeInterval) {
        guard activeAssetPath == assetPath, let player else { return }
        let clamped = max(0, min(time, player.duration))
        player.currentTime = clamped
        currentTime = clamped
    }

    public func pause() {
        player?.pause()
        isPlaying = false
        stopTimer()
    }

    public func stop() {
        player?.stop()
        player = nil
        activeAssetPath = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        stopTimer()
    }

    private func configurePlaybackSession() {
        #if !targetEnvironment(macCatalyst)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        #endif
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                self.duration = player.duration
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    private func stopTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPlaying = false
            self.currentTime = 0
            self.stopTimer()
        }
    }
}

/// Native AAC `.m4a` voice note recorder backed by `AVAudioRecorder`.
@MainActor
@Observable
public final class VoiceNoteRecorder: NSObject, AVAudioRecorderDelegate {
    private(set) var isRecording: Bool = false
    private(set) var elapsedSeconds: TimeInterval = 0
    private(set) var errorMessage: String?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var outputURL: URL?
    @ObservationIgnored private var meterTimer: Timer?

    public enum StartOutcome {
        case started
        case permissionDenied
        case failed(String)
    }

    public func start() async -> StartOutcome {
        errorMessage = nil
        let granted = await AVAudioApplication.requestRecordPermission()
        guard granted else {
            return .permissionDenied
        }
        #if !targetEnvironment(macCatalyst)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        } catch {
            let msg = "Couldn't configure audio session for recording."
            errorMessage = msg
            return .failed(msg)
        }
        #endif

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let fileName = "Voice Note \(formatter.string(from: Date())).m4a"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: url)

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        do {
            let rec = try AVAudioRecorder(url: url, settings: settings)
            rec.delegate = self
            guard rec.record() else {
                let msg = "Couldn't start audio recording."
                errorMessage = msg
                return .failed(msg)
            }
            recorder = rec
            outputURL = url
            isRecording = true
            elapsedSeconds = 0
            startTimer()
            return .started
        } catch {
            let msg = "Couldn't initialize voice recorder."
            errorMessage = msg
            return .failed(msg)
        }
    }

    public func stop() -> URL? {
        stopTimer()
        recorder?.stop()
        recorder = nil
        isRecording = false
        let result = outputURL
        outputURL = nil
        return result
    }

    public func cancel() {
        stopTimer()
        recorder?.stop()
        recorder = nil
        isRecording = false
        if let url = outputURL {
            try? FileManager.default.removeItem(at: url)
        }
        outputURL = nil
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let rec = self.recorder else { return }
                self.elapsedSeconds = rec.currentTime
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    private func stopTimer() {
        meterTimer?.invalidate()
        meterTimer = nil
    }
}

/// Native SwiftUI `.sheet` UI for recording a voice note.
public struct VoiceNoteRecorderSheet: View {
    public let onComplete: (URL, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var recorder = VoiceNoteRecorder()

    public var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Label(formattedElapsed, systemImage: "waveform")
                    .font(.title2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.primary)
                if let error = recorder.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Button(role: .destructive) {
                    if let url = recorder.stop() {
                        onComplete(url, url.lastPathComponent)
                    }
                    dismiss()
                } label: {
                    Label("Stop & Attach", systemImage: "stop.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.spitiAccent)
            }
            .padding()
            .navigationTitle("Voice Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        recorder.cancel()
                        dismiss()
                    } label: {
                        Label("Cancel", systemImage: "xmark")
                    }
                }
            }
        }
        .presentationDetents([.height(220)])
        .task {
            _ = await recorder.start()
        }
        .onDisappear {
            if recorder.isRecording {
                recorder.cancel()
            }
        }
    }

    private var formattedElapsed: String {
        let total = max(0, Int(recorder.elapsedSeconds))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    public init(
        onComplete: @escaping (URL, String) -> Void
    ) {
        self.onComplete = onComplete
    }
}
