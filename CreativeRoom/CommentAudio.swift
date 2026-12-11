import AVFoundation
import SwiftUI

struct VoiceNote: Codable, Equatable {
    static let limit: TimeInterval = 180
    static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 24_000,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 48_000
    ]

    let audio: Data
    let duration: TimeInterval

    // AAC encoders may pad the final frame. Keep validation cheap during live edits.
    var isValid: Bool {
        !audio.isEmpty && audio.count <= 2 * 1024 * 1024 && duration > 0 && duration <= Self.limit + 1
    }

    func player() throws -> AVAudioPlayer {
        guard isValid else { throw CocoaError(.fileReadCorruptFile) }
        let player = try AVAudioPlayer(data: audio, fileTypeHint: AVFileType.m4a.rawValue)
        guard player.duration > 0, player.duration <= Self.limit + 1 else { throw CocoaError(.fileReadCorruptFile) }
        return player
    }

    static func time(_ seconds: TimeInterval) -> String {
        let n = Int(min(limit, max(0, seconds)))
        return String(format: "%d:%02d", n / 60, n % 60)
    }
}

// A popover owns one microphone and one playback channel for all messages and the draft.
@MainActor
final class CommentAudio: NSObject, ObservableObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    @Published private(set) var requesting = false
    @Published private(set) var recorder: AVAudioRecorder?
    @Published private(set) var draft: VoiceNote?
    @Published private(set) var playbackID: UUID?
    @Published private(set) var playing = false
    @Published private(set) var error: String?
    let draftID = UUID()
    private var player: AVAudioPlayer?
    var busy: Bool { requesting || recorder != nil }
    var elapsed: TimeInterval { player?.currentTime ?? 0 }

    func record() {
        guard !busy, draft == nil else { return }
        stopPlayback()
        error = nil
        requesting = true
        Task { [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard let self, self.requesting else { return }
            self.requesting = false
            guard allowed else {
                self.error = "Allow CreativeRoom to use the microphone in System Settings → Privacy & Security → Microphone."
                return
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            do {
                let input = try AVAudioRecorder(url: url, settings: VoiceNote.settings)
                input.delegate = self
                guard input.record(forDuration: VoiceNote.limit) else { throw CocoaError(.fileWriteUnknown) }
                self.recorder = input
            } catch {
                try? FileManager.default.removeItem(at: url)
                self.error = "Couldn’t start recording. Check your microphone and try again."
            }
        }
    }

    func finish() {
        guard let recorder else { return }
        recorder.delegate = nil
        recorder.stop()
        self.recorder = nil
        defer { try? FileManager.default.removeItem(at: recorder.url) }
        do {
            let data = try Data(contentsOf: recorder.url)
            let duration = try AVAudioPlayer(data: data).duration
            let note = VoiceNote(audio: data, duration: duration)
            guard note.isValid else { throw CocoaError(.fileReadCorruptFile) }
            draft = note
        } catch {
            self.error = "Couldn’t save this recording. Try recording again."
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            guard recorder === self.recorder else { return }
            if flag { self.finish() } else { self.recordingFailed() }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            if recorder === self.recorder { self.recordingFailed() }
        }
    }

    private func recordingFailed() {
        discard()
        error = "Recording stopped unexpectedly. Check your microphone and try again."
    }

    func discard() {
        requesting = false
        if let recorder {
            recorder.delegate = nil
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
            self.recorder = nil
        }
        if playbackID == draftID { stopPlayback() }
        draft = nil
        error = nil
    }

    func toggle(_ note: VoiceNote, id: UUID) {
        guard !busy else { return }
        error = nil
        if playbackID == id, playing {
            player?.pause()
            playing = false
            return
        }
        do {
            if playbackID != id {
                stopPlayback()
                player = try note.player()
                player?.delegate = self
                playbackID = id
            }
            guard player?.play() == true else { throw CocoaError(.fileReadUnknown) }
            playing = true
        } catch { playbackFailed() }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard player === self.player else { return }
            if flag { self.stopPlayback() } else { self.playbackFailed() }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            if player === self.player { self.playbackFailed() }
        }
    }

    private func playbackFailed() {
        stopPlayback()
        error = "Couldn’t play this voice note."
    }

    func stopPlayback() {
        player?.delegate = nil
        player?.stop()
        player = nil
        playbackID = nil
        playing = false
    }

    isolated deinit {
        if let recorder {
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
        }
    }
}

struct VoiceNoteRow: View {
    let note: VoiceNote
    let id: UUID
    @ObservedObject var audio: CommentAudio

    var body: some View {
        let active = audio.playbackID == id
        let playing = active && audio.playing
        HStack(spacing: 8) {
            Button { audio.toggle(note, id: id) } label: {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title2).foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(audio.busy)
                .accessibilityLabel(playing ? "Pause voice note" : "Play voice note")
                .help(playing ? "Pause" : "Play voice note")
            TimelineView(.animation(minimumInterval: 0.15, paused: !playing)) { _ in
                let position = active ? audio.elapsed : 0
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Label("Voice note", systemImage: "waveform")
                        Spacer()
                        Text(VoiceNote.time(active ? position : note.duration)).monospacedDigit()
                    }.font(.caption)
                    ProgressView(value: min(position, note.duration), total: note.duration)
                        .progressViewStyle(.linear).controlSize(.small)
                }
            }
            if id == audio.draftID {
                Button(role: .destructive) { audio.discard() } label: {
                    Image(systemName: "trash").frame(width: 22, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Discard recording").accessibilityLabel("Discard recording")
            }
        }.padding(6).background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }
}
