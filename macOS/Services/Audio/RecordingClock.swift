/// Time since the recording started, without the time it was paused.
///
/// The transcript, the timer and playback all count this way, so a line's time finds its audio.
struct RecordingClock: Sendable {
    private let startedAt: ContinuousClock.Instant
    private var pausedAt: ContinuousClock.Instant?
    private var pausedFor: Duration = .zero
    /// Audio can't belong to a time before the recording last resumed.
    private var resumedAtMs: Double = 0

    var isPaused: Bool { pausedAt != nil }

    init(startedAt: ContinuousClock.Instant = .now) {
        self.startedAt = startedAt
    }

    mutating func setPaused(_ paused: Bool, at now: ContinuousClock.Instant = .now) {
        if paused {
            pausedAt = pausedAt ?? now
        } else if let start = pausedAt {
            pausedFor += now - start
            pausedAt = nil
            resumedAtMs = elapsedMs(at: now)
        }
    }

    /// Where audio of this length starts when its last sample has just arrived.
    func startMs(ofAudioEndingAt now: ContinuousClock.Instant, lengthMs: Double) -> Double {
        max(resumedAtMs, elapsedMs(at: now) - lengthMs)
    }

    func elapsedMs(at now: ContinuousClock.Instant) -> Double {
        let elapsed = ((pausedAt ?? now) - startedAt - pausedFor).components
        return max(0, Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
    }
}
