import SwiftUI

/// Gives views the playback state of one recording.
@MainActor
final class RecordingPlayer: ObservableObject {
    @Published private(set) var state = PlaybackState.stopped
    @Published private(set) var positionMs: Int64 = 0
    @Published private(set) var error: String?
    private let engine = AudioPlaybackEngine()

    var durationMs: Int64 { engine.durationMs }

    init() {
        engine.onChange = { [weak self] state, position in
            self?.state = state
            self?.positionMs = position
        }
    }

    func load(meetingId: String, chunks: [AudioChunk]) {
        error = nil
        engine.load(meetingId: meetingId, chunks: chunks)
    }

    func toggle() {
        do {
            error = nil
            if state == .playing { engine.pause() } else { try engine.play() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func play(from offsetMs: Int64) throws {
        try engine.seek(to: offsetMs)
        try engine.play()
    }

    func seek(to offsetMs: Int64) {
        do { try engine.seek(to: offsetMs) } catch { self.error = error.localizedDescription }
    }

    func stop() { engine.stop() }
}

struct PlayerBar: View {
    @ObservedObject var player: RecordingPlayer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Button(player.state == .playing ? "Pause" : "Play", systemImage: player.state == .playing ? "pause.fill" : "play.fill") {
                    player.toggle()
                }
                .labelStyle(.iconOnly)
                Text(MeetingFormat.offset(player.positionMs)).monospacedDigit().foregroundStyle(.secondary)
                Slider(
                    value: Binding(get: { Double(player.positionMs) }, set: { player.seek(to: Int64($0)) }),
                    in: 0...Double(max(1, player.durationMs))
                )
                .accessibilityLabel("Position")
                Text(MeetingFormat.offset(player.durationMs)).monospacedDigit().foregroundStyle(.secondary)
            }
            if let error = player.error { Text(error).font(.callout).foregroundStyle(.orange) }
        }
    }
}
