import Foundation
import CryptoKit

/// Finds, exports and deletes a meeting's encrypted audio.
public enum MeetingRecording {
    static let sampleRate = 48_000

    public static func directory(for meetingId: String) -> URL {
        AppDataLocation.directory.appendingPathComponent("Journal/\(meetingId)", isDirectory: true)
    }

    /// Track IDs say which side they hold, because saved pieces keep only the ID.
    public static func trackId(for source: AudioSourceType) -> String {
        (source == .microphone ? "mic-" : "system-") + UUID().uuidString
    }

    static func isMicrophone(_ chunk: AudioChunk) -> Bool {
        source(ofTrack: chunk.trackId) == .microphone
    }

    static func source(ofTrack id: String) -> AudioSourceType {
        id.hasPrefix("mic-") ? .microphone : .systemAudio
    }

    /// Removes the audio for good: the files, and the key that could open any copy of them.
    public static func delete(meetingId: String) {
        try? FileManager.default.removeItem(at: directory(for: meetingId))
        AudioKeychainManager.shared.deleteKey(for: meetingId)
    }

    /// The finished meetings whose recording is older than their space keeps recordings.
    static func expired(_ meetings: [Meeting], spaces: [ContextSpace], withAudio: Set<String>, now: Date = Date()) -> [Meeting] {
        let days = Dictionary(spaces.map { ($0.id, $0.retentionDays) }) { first, _ in first }
        return meetings.filter { meeting in
            guard meeting.state == .completed, withAudio.contains(meeting.id), let kept = days[meeting.spaceId], kept > 0 else { return false }
            let end = meeting.actualEndTime ?? meeting.actualStartTime ?? meeting.createdAt
            return now.timeIntervalSince(end) > Double(kept) * 86_400
        }
    }

    /// Writes one unencrypted stereo WAV file where the user asked for it, with the user on the left and everyone
    /// else on the right. It works through the meeting a little at a time, so a long one doesn't fill the memory.
    /// - Returns: How many pieces couldn't be read and are silent in the file.
    @discardableResult
    public static func export(_ chunks: [AudioChunk], to destination: URL) throws -> Int {
        guard let meetingId = chunks.first?.meetingId, let endMs = chunks.map(\.endOffsetMs).max() else {
            throw RecordingError.empty
        }
        let key = try AudioKeychainManager.shared.existingKey(for: meetingId)
        let sorted = chunks.sorted { $0.startOffsetMs < $1.startOffsetMs }
        let totalFrames = Int(endMs) * sampleRate / 1_000
        let hasBothSides = Set(chunks.map(isMicrophone)).count == 2

        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
        }
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        try file.write(contentsOf: EncryptedChunkWriter.wavHeader(
            dataSize: totalFrames * 4, sampleRate: sampleRate, channelCount: 2
        ))

        let windowFrames = sampleRate * 10
        var unreadable: Set<String> = []
        for windowStart in stride(from: 0, to: totalFrames, by: windowFrames) {
            let frames = min(windowFrames, totalFrames - windowStart)
            var mixed = [Int16](repeating: 0, count: frames * 2)
            for chunk in sorted {
                let first = Int(chunk.startOffsetMs) * sampleRate / 1_000
                guard first < windowStart + frames else { break }
                guard first + chunk.sampleCount > windowStart else { continue }
                guard let samples = try? samples(of: chunk, key: key) else {
                    unreadable.insert(chunk.id)
                    continue
                }
                let sides = !hasBothSides ? [0, 1] : isMicrophone(chunk) ? [0] : [1]
                for index in max(0, windowStart - first)..<min(samples.count, windowStart + frames - first) {
                    let frame = first + index - windowStart
                    for side in sides {
                        let sum = Int32(mixed[frame * 2 + side]) + Int32(samples[index])
                        mixed[frame * 2 + side] = Int16(clamping: sum)
                    }
                }
            }
            try file.write(contentsOf: mixed.withUnsafeBytes { Data($0) })
        }
        return unreadable.count
    }

    static func samples(of chunk: AudioChunk, key: SymmetricKey) throws -> [Int16] {
        let wav = try EncryptedChunkWriter.decryptChunk(chunk: chunk, key: key).dropFirst(44)
        return wav.withUnsafeBytes { raw in
            (0..<raw.count / 2).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
    }
}

public enum RecordingError: LocalizedError, Equatable {
    case empty

    public var errorDescription: String? { "This meeting has no saved audio." }
}
