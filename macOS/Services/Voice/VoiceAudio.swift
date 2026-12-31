import Accelerate
import CryptoKit
import Foundation

/// Cuts what a speaker said out of a recording, in the form that the voice model hears.
enum VoiceAudio {
    static let sampleRate = 16_000
    /// Shorter pieces hold too little of a voice.
    static let shortest = 1.5
    static let longest = 10.0

    /// The clearest pieces: the longest lines, each from the middle of the recording around it.
    static func pieces(of lines: [TranscriptSegment], chunks: [AudioChunk], limit: Int = 8) throws -> [[Float]] {
        guard let meetingId = chunks.first?.meetingId else { return [] }
        let key = try AudioKeychainManager.shared.existingKey(for: meetingId)
        let long = lines.filter { Double($0.endOffsetMs - $0.startOffsetMs) / 1_000 >= shortest }
            .sorted { $0.endOffsetMs - $0.startOffsetMs > $1.endOffsetMs - $1.startOffsetMs }.prefix(limit)
        return try long.compactMap { line in
            let samples = try samples(from: line.startOffsetMs, to: min(line.endOffsetMs, line.startOffsetMs + Int64(longest * 1_000)),
                                      track: line.trackId, chunks: chunks, key: key)
            let voice = downsample(samples)
            // Silence has no voice in it, and would look like every other silence.
            return Double(voice.count) / Double(sampleRate) >= shortest && loudness(voice) > 0.003 ? voice : nil
        }
    }

    private static func samples(from start: Int64, to end: Int64, track: String, chunks: [AudioChunk], key: SymmetricKey) throws -> [Float] {
        var result: [Float] = []
        for chunk in chunks.filter({ $0.trackId == track && $0.endOffsetMs > start && $0.startOffsetMs < end }).sorted(by: { $0.startOffsetMs < $1.startOffsetMs }) {
            guard let piece = try? MeetingRecording.samples(of: chunk, key: key) else { continue }
            let first = max(0, Int(start - chunk.startOffsetMs) * MeetingRecording.sampleRate / 1_000)
            let last = min(piece.count, Int(end - chunk.startOffsetMs) * MeetingRecording.sampleRate / 1_000)
            if first < last { result += piece[first..<last].map { Float($0) / 32_768 } }
        }
        return result
    }

    /// From 48 to 16 kHz. The filter takes out what 16 kHz can't hold, which would otherwise come back as noise.
    static func downsample(_ samples: [Float]) -> [Float] {
        let taps = 63, factor = 3
        guard samples.count >= taps + factor else { return [] }
        let cutoff = 7_200.0 / 48_000.0
        var filter = (0..<taps).map { index -> Float in
            let x = Double(index) - Double(taps - 1) / 2
            let sinc = x == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * x) / (.pi * x)
            return Float(sinc * (0.54 - 0.46 * cos(2 * .pi * Double(index) / Double(taps - 1))))
        }
        let sum = filter.reduce(0, +)
        filter = filter.map { $0 / sum }
        let count = (samples.count - taps) / factor + 1
        var result = [Float](repeating: 0, count: count)
        vDSP_desamp(samples, vDSP_Stride(factor), filter, &result, vDSP_Length(count), vDSP_Length(taps))
        return result
    }

    static func loudness(_ samples: [Float]) -> Float { samples.isEmpty ? 0 : vDSP.rootMeanSquare(samples) }
}
