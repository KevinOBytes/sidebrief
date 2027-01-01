@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit

public enum CaptureEvent: Sendable {
    case level(AudioSourceType, AudioLevelMeter)
    case savedChunk(AudioChunk)
    /// What is wrong with a source, in words for the user, or nil when it works again.
    case problem(AudioSourceType, String?)
    /// Something the user should know although recording works, or nil when it is over.
    case notice(String?)
}

/// A stretch of captured audio, ready for transcription.
public struct CapturedAudio: Sendable {
    public let track: AudioTrack
    public let pcm: Data
    public let startMs: Int64
    public var sampleCount: Int { pcm.count / MemoryLayout<Int16>.size }
}

public enum CaptureError: LocalizedError {
    case nothingToRecord([String])

    public var errorDescription: String? {
        switch self {
        case .nothingToRecord(let reasons): (["Recording couldn't start."] + reasons).joined(separator: " ")
        }
    }
}

/// Records the microphone and the Mac's sound output as two separate encrypted tracks.
///
/// One source can fail without stopping the other, and every failure is reported as an event.
public final class AudioCaptureService: @unchecked Sendable {
    public static let sampleRate: Double = 48_000

    public let events: AsyncStream<CaptureEvent>
    private let eventInput: AsyncStream<CaptureEvent>.Continuation

    /// Everything that belongs to the current recording.
    private struct Session {
        var clock = RecordingClock()
        let onAudio: @Sendable (CapturedAudio) -> Void
        var tracks: [AudioSourceType: AudioTrack] = [:]
        var recorders: [AudioSourceType: TrackRecorder] = [:]
        var lastLevelAt: [AudioSourceType: ContinuousClock.Instant] = [:]
    }

    private let lock = NSLock()
    private var session: Session?
    private var microphone: MicrophoneSource?
    private var systemAudio: SystemAudioSource?

    private let microphoneId: @Sendable () -> String?

    /// - Parameter microphoneId: The microphone to use, asked for at each start. Nil is the Mac's default.
    public init(microphoneId: @escaping @Sendable () -> String? = { AudioCaptureService.chosenMicrophone }) {
        self.microphoneId = microphoneId
        (events, eventInput) = AsyncStream.makeStream(of: CaptureEvent.self)
    }

    public static var chosenMicrophone: String? {
        UserDefaults.standard.string(forKey: SettingsKey.microphone).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Starts both sources. Throws only when neither of them works.
    /// - Returns: The tracks that are recording.
    public func start(
        meetingId: String,
        onAudio: @escaping @Sendable (CapturedAudio) -> Void
    ) async throws -> [AudioTrack] {
        let epoch = Int64(Date().timeIntervalSince1970 * 1_000)
        var session = Session(onAudio: onAudio)
        for source in [AudioSourceType.microphone, .systemAudio] {
            let track = AudioTrack(
                id: MeetingRecording.trackId(for: source),
                meetingId: meetingId,
                sourceType: source,
                deviceName: source == .microphone ? "Microphone" : "Mac audio",
                streamEpoch: epoch
            )
            session.tracks[source] = track
            session.recorders[source] = TrackRecorder(
                writer: try EncryptedChunkWriter(meetingId: meetingId, trackId: track.id, streamEpoch: epoch),
                onSaved: { [eventInput] in eventInput.yield(.savedChunk($0)) },
                onProblem: { [eventInput] in eventInput.yield(.problem(source, $0)) }
            )
        }
        let started = session
        lock.withLock { self.session = started }

        let microphone = MicrophoneSource(
            deviceId: microphoneId(),
            onAudio: { [weak self] in self?.receive($0, from: .microphone) },
            onProblem: { [eventInput] in eventInput.yield(.problem(.microphone, $0)) },
            onNotice: { [eventInput] in eventInput.yield(.notice($0)) }
        )
        let systemAudio = SystemAudioSource(
            onAudio: { [weak self] in self?.receive($0, from: .systemAudio) },
            onProblem: { [eventInput] in eventInput.yield(.problem(.systemAudio, $0)) }
        )

        var working: [AudioTrack] = []
        var problems: [String] = []
        do {
            try await microphone.start()
            self.microphone = microphone
            working.append(started.tracks[.microphone]!)
        } catch {
            problems.append(error.localizedDescription)
            eventInput.yield(.problem(.microphone, error.localizedDescription))
        }
        do {
            try await systemAudio.start()
            self.systemAudio = systemAudio
            working.append(started.tracks[.systemAudio]!)
        } catch {
            problems.append(error.localizedDescription)
            eventInput.yield(.problem(.systemAudio, error.localizedDescription))
        }

        guard !working.isEmpty else {
            await stop()
            throw CaptureError.nothingToRecord(problems)
        }
        return working
    }

    public func setPaused(_ isPaused: Bool) {
        lock.withLock { session?.clock.setPaused(isPaused) }
    }

    /// Stops both sources and returns when all their audio has been saved.
    public func stop() async {
        microphone?.stop()
        await systemAudio?.stop()
        microphone = nil
        systemAudio = nil
        let ended = lock.withLock {
            defer { session = nil }
            return session
        }
        for recorder in (ended?.recorders ?? [:]).values {
            await recorder.finish()
        }
    }

    private func receive(_ pcm: Data, from source: AudioSourceType) {
        guard !pcm.isEmpty else { return }
        let now = ContinuousClock.now
        let current: (Session, showsLevel: Bool)? = lock.withLock {
            guard let session, !session.clock.isPaused else { return nil }
            // Ten updates a second are enough for a meter.
            let showsLevel = session.lastLevelAt[source].map { now - $0 > .milliseconds(100) } ?? true
            if showsLevel { self.session?.lastLevelAt[source] = now }
            return (session, showsLevel)
        }
        guard let (session, showsLevel) = current, let track = session.tracks[source] else { return }

        let lengthMs = Double(pcm.count / 2) / Self.sampleRate * 1_000
        let startMs = session.clock.startMs(ofAudioEndingAt: now, lengthMs: lengthMs)

        session.recorders[source]?.append(pcm, startMs: startMs)
        session.onAudio(CapturedAudio(track: track, pcm: pcm, startMs: Int64(startMs)))
        if showsLevel { eventInput.yield(.level(source, Self.computeMeterFromPCM16(data: pcm))) }
    }

    public static func computeMeterFromPCM16(data: Data) -> AudioLevelMeter {
        let count = data.count / MemoryLayout<Int16>.size
        guard count > 0 else { return AudioLevelMeter() }
        let peak = data.withUnsafeBytes { raw in
            (0..<count).reduce(0) { max($0, abs(Int(raw.loadUnaligned(fromByteOffset: $1 * 2, as: Int16.self)))) }
        }
        return AudioLevelMeter.from(rms: Float(PCM16.rms(data) / 32_768), peak: Float(peak) / 32_768)
    }
}
