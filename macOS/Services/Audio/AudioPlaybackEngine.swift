import AVFoundation
import CryptoKit

public enum PlaybackState: Sendable {
    case stopped
    case playing
    case paused
}

/// Plays a meeting straight from its encrypted pieces, a few seconds at a time, so that no unencrypted copy is saved.
@MainActor
public final class AudioPlaybackEngine {
    public private(set) var state = PlaybackState.stopped
    public private(set) var positionMs: Int64 = 0
    public private(set) var durationMs: Int64 = 0
    /// Called whenever the state or the position changes.
    public var onChange: ((PlaybackState, Int64) -> Void)?

    private struct Side {
        let node = AVAudioPlayerNode()
        var chunks: [AudioChunk] = []
        var nextIndex = 0
    }

    private let engine = AVAudioEngine()
    private let format = AVAudioFormat(standardFormatWithSampleRate: AudioCaptureService.sampleRate, channels: 1)!
    private var sides = [Side(), Side()]
    private var meetingId: String?
    private var key: SymmetricKey?
    /// Where the players' own clocks started.
    private var baseMs: Int64 = 0
    private var ticker: Task<Void, Never>?

    private static let lookaheadMs: Int64 = 15_000
    private static let framesPerMs = Int64(AudioCaptureService.sampleRate / 1_000)

    public init() {
        for side in sides {
            engine.attach(side.node)
            engine.connect(side.node, to: engine.mainMixerNode, format: format)
        }
    }

    public func load(meetingId: String, chunks: [AudioChunk]) {
        stop()
        self.meetingId = meetingId
        key = nil
        let sorted = chunks.sorted { $0.startOffsetMs < $1.startOffsetMs }
        sides[0].chunks = sorted.filter(MeetingRecording.isMicrophone)
        sides[1].chunks = sorted.filter { !MeetingRecording.isMicrophone($0) }
        durationMs = chunks.map(\.endOffsetMs).max() ?? 0
    }

    public func play() throws {
        guard state != .playing, let meetingId else { return }
        guard durationMs > 0 else { throw RecordingError.empty }
        if key == nil { key = try AudioKeychainManager.shared.existingKey(for: meetingId) }
        if !engine.isRunning { try engine.start() }
        if state == .stopped { prepare(at: positionMs) }
        sides.forEach { $0.node.play() }
        state = .playing
        startTicker()
        onChange?(state, positionMs)
    }

    public func pause() {
        guard state == .playing else { return }
        updatePosition()
        ticker?.cancel()
        sides.forEach { $0.node.pause() }
        state = .paused
        onChange?(state, positionMs)
    }

    public func stop() {
        ticker?.cancel()
        sides.forEach { $0.node.stop() }
        state = .stopped
        positionMs = 0
        onChange?(state, positionMs)
    }

    public func seek(to offsetMs: Int64) throws {
        let wasPlaying = state == .playing
        ticker?.cancel()
        sides.forEach { $0.node.stop() }
        state = .stopped
        positionMs = min(max(0, offsetMs), durationMs)
        onChange?(state, positionMs)
        if wasPlaying { try play() }
    }

    // MARK: - Scheduling

    private func prepare(at offsetMs: Int64) {
        baseMs = offsetMs
        for index in sides.indices {
            sides[index].node.stop()
            sides[index].nextIndex = sides[index].chunks.firstIndex { $0.endOffsetMs > offsetMs } ?? sides[index].chunks.count
        }
        scheduleAhead()
    }

    private func scheduleAhead() {
        guard let key else { return }
        for index in sides.indices {
            while sides[index].nextIndex < sides[index].chunks.count {
                let chunk = sides[index].chunks[sides[index].nextIndex]
                guard chunk.startOffsetMs < positionMs + Self.lookaheadMs else { break }
                sides[index].nextIndex += 1
                // A piece that can't be read stays silent, and the rest still plays at the right time.
                guard let samples = try? MeetingRecording.samples(of: chunk, key: key) else { continue }
                let skip = Int(max(0, baseMs - chunk.startOffsetMs) * Self.framesPerMs)
                guard let buffer = buffer(samples.dropFirst(skip)) else { continue }
                let start = max(0, chunk.startOffsetMs - baseMs) * Self.framesPerMs
                sides[index].node.scheduleBuffer(
                    buffer,
                    at: AVAudioTime(sampleTime: start, atRate: format.sampleRate),
                    completionHandler: nil
                )
            }
        }
    }

    private func buffer(_ samples: ArraySlice<Int16>) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (index, sample) in samples.enumerated() { output[index] = Float(sample) / 32_768 }
        return buffer
    }

    private func updatePosition() {
        let node = sides[0].node
        guard let rendered = node.lastRenderTime, let time = node.playerTime(forNodeTime: rendered) else { return }
        positionMs = min(durationMs, baseMs + max(0, Int64(Double(time.sampleTime) / time.sampleRate * 1_000)))
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                self.updatePosition()
                if self.positionMs >= self.durationMs {
                    self.stop()
                    return
                }
                self.scheduleAhead()
                self.onChange?(self.state, self.positionMs)
            }
        }
    }
}
