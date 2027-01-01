import Foundation
import CryptoKit

public actor EncryptedChunkWriter {
    private let meetingId: String
    private let trackId: String
    private let journalDirectory: URL
    private let sampleRate: Double
    private let channelCount: Int
    private let streamEpoch: Int64
    private let bytesPerChunk: Int
    private let key: SymmetricKey

    private var sequenceNumber = 0
    private var pending = Data()
    /// Where the pending audio starts on the meeting's clock.
    private var pendingStartMs = 0.0
    /// The size at which to try saving again after a failure.
    private var nextAttemptSize: Int
    private var finalizedChunks: [AudioChunk] = []

    /// A jump this large means a pause or lost audio. Smaller ones are only timing noise.
    private static let largestDriftMs = 250.0
    /// Audio is kept in memory for this long while the disk can't be written.
    private static let longestBacklogSeconds = 300.0

    public init(
        meetingId: String,
        trackId: String,
        journalDirectory: URL? = nil,
        sampleRate: Double = 48000.0,
        channelCount: Int = 1,
        chunkDurationSeconds: Double = 2.0,
        streamEpoch: Int64? = nil
    ) throws {
        self.meetingId = meetingId
        self.trackId = trackId
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.streamEpoch = streamEpoch ?? Int64(Date().timeIntervalSince1970 * 1000)
        self.bytesPerChunk = Int(sampleRate * chunkDurationSeconds) * 2 * channelCount
        self.nextAttemptSize = bytesPerChunk
        self.journalDirectory = journalDirectory ?? MeetingRecording.directory(for: meetingId)
            .appendingPathComponent(trackId, isDirectory: true)

        try FileManager.default.createDirectory(at: self.journalDirectory, withIntermediateDirectories: true)
        self.key = try AudioKeychainManager.shared.getOrCreateKey(for: meetingId)
    }

    /// Adds 16-bit samples and returns the pieces that were saved.
    /// - Parameter startMs: Where the samples start on the meeting's clock. Leave it out when they follow on directly.
    public func append(_ pcm: Data, startMs: Double? = nil) throws -> [AudioChunk] {
        var saved: [AudioChunk] = []
        if let startMs, abs(startMs - pendingEndMs) > Self.largestDriftMs {
            saved += try flush()
            pendingStartMs = startMs
        }
        pending.append(pcm)
        if pending.count >= nextAttemptSize { saved += try flush() }
        return saved
    }

    /// Saves whatever is left. When that fails the audio stays in memory for the next try.
    public func flush() throws -> [AudioChunk] {
        guard !pending.isEmpty else { return [] }
        do {
            let chunk = try save(pending, startMs: pendingStartMs)
            pendingStartMs = pendingEndMs
            pending = Data()
            nextAttemptSize = bytesPerChunk
            return [chunk]
        } catch {
            nextAttemptSize = pending.count + bytesPerChunk
            if durationMs(of: pending) > Self.longestBacklogSeconds * 1_000 {
                pendingStartMs = pendingEndMs
                pending = Data()
                nextAttemptSize = bytesPerChunk
            }
            throw error
        }
    }

    private var pendingEndMs: Double { pendingStartMs + durationMs(of: pending) }

    private func durationMs(of pcm: Data) -> Double {
        Double(pcm.count / (2 * channelCount)) / sampleRate * 1_000
    }

    private func save(_ pcm: Data, startMs: Double) throws -> AudioChunk {
        // Each piece is a complete WAV file, so it can be opened on its own.
        let wav = Self.createWavData(fromPCM: pcm, sampleRate: Int(sampleRate), channelCount: channelCount)
        let nonce = AES.GCM.Nonce()
        guard let encrypted = try AES.GCM.seal(wav, using: key, nonce: nonce).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        let id = UUID().uuidString
        let fileURL = journalDirectory.appendingPathComponent(String(format: "chunk_%06d_%@.enc", sequenceNumber, id))
        try encrypted.write(to: fileURL, options: .atomic)

        let chunk = AudioChunk(
            id: id,
            trackId: trackId,
            meetingId: meetingId,
            sequenceNumber: sequenceNumber,
            streamEpoch: streamEpoch,
            startOffsetMs: Int64(startMs),
            endOffsetMs: Int64(startMs + durationMs(of: pcm)),
            sampleCount: pcm.count / (2 * channelCount),
            byteCount: encrypted.count,
            checksumSha256: Self.hex(SHA256.hash(data: encrypted)),
            encryptionNonceHex: Self.hex(nonce),
            localEncryptedFilePath: fileURL.path
        )
        sequenceNumber += 1
        finalizedChunks.append(chunk)
        try appendToManifest(chunk)
        return chunk
    }

    /// One line for each piece, so that a long meeting doesn't rewrite a growing file every two seconds.
    private func appendToManifest(_ chunk: AudioChunk) throws {
        let line = try JSONEncoder().encode(chunk) + Data("\n".utf8)
        let url = journalDirectory.appendingPathComponent(Self.manifestName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return try line.write(to: url, options: .atomic)
        }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: line)
    }

    private static let manifestName = "manifest.jsonl"

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02hhx", $0) }.joined()
    }

    public func getFinalizedChunks() -> [AudioChunk] {
        finalizedChunks
    }

    /// Reads the manifest in a track's folder and lists the pieces that are there and the numbers that are missing.
    public static func recoverChunks(in directory: URL) throws -> (recovered: [AudioChunk], gaps: [Int]) {
        let url = directory.appendingPathComponent(manifestName)
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], []) }

        // A crash can cut the last line short, so skip lines that don't decode.
        let chunks = try Data(contentsOf: url).split(separator: UInt8(ascii: "\n"))
            .compactMap { try? JSONDecoder().decode(AudioChunk.self, from: Data($0)) }
            .filter { FileManager.default.fileExists(atPath: $0.localEncryptedFilePath) }
            .sorted { $0.sequenceNumber < $1.sequenceNumber }
        let present = Set(chunks.map(\.sequenceNumber))
        let gaps = (0..<((present.max() ?? -1) + 1)).filter { !present.contains($0) }
        return (chunks, gaps)
    }

    /// Decrypts a chunk file and returns the plaintext WAV audio data.
    public static func decryptChunk(chunk: AudioChunk, key: SymmetricKey) throws -> Data {
        let fileURL = URL(fileURLWithPath: chunk.localEncryptedFilePath)
        let encryptedData = try Data(contentsOf: fileURL)

        let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
        let decryptedWav = try AES.GCM.open(sealedBox, using: key)
        return decryptedWav
    }

    static func createWavData(fromPCM pcm: Data, sampleRate: Int, channelCount: Int) -> Data {
        wavHeader(dataSize: pcm.count, sampleRate: sampleRate, channelCount: channelCount) + pcm
    }

    /// The standard 44-byte header for 16-bit WAV audio.
    static func wavHeader(dataSize: Int, sampleRate: Int, channelCount: Int) -> Data {
        var header = Data()
        func append(_ text: String) { header.append(contentsOf: text.utf8) }
        func append(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
        }
        let bytesPerFrame = channelCount * 2
        append("RIFF")
        append(UInt32(clamping: dataSize + 36))
        append("WAVE")
        append("fmt ")
        append(UInt32(16)) // Size of this block
        append(UInt16(1)) // Uncompressed
        append(UInt16(channelCount))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * bytesPerFrame))
        append(UInt16(bytesPerFrame))
        append(UInt16(16)) // Bits for each sample
        append("data")
        append(UInt32(clamping: dataSize))
        return header
    }
}
