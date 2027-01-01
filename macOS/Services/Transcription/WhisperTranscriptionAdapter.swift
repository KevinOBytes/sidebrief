import Foundation

/// Fast Whisper cloud transcription adapter supporting OpenAI Whisper (`whisper-1`) and Groq Whisper (`whisper-large-v3`).
public final class WhisperTranscriptionAdapter: TranscriptionServiceProtocol, @unchecked Sendable {
    private let apiKey: String
    public let endpoint: String
    public let model: String
    private let language: String?
    private let vocabulary: [String]
    private let session = URLSession(configuration: .default)

    private let (stream, continuation) = AsyncStream.makeStream(of: TranscriptionEvent.self)
    public var eventStream: AsyncStream<TranscriptionEvent> { stream }

    private struct TrackState {
        let track: AudioTrack
        let meetingId: String
        var pcmBuffer: Data
        var sampleCountAccumulated: Int
        var segmentStartOffsetMs: Int64
        var latestOffsetMs: Int64
        var isProcessing: Bool
        /// How long the newest audio has been quiet.
        var quietSeconds = 0.0
    }

    /// Louder than a silent line and quieter than speech.
    private static let pauseRMS = 150.0

    private var trackStates: [String: TrackState] = [:]
    /// Tracks whose latest piece couldn't be transcribed.
    private var failedTracks: Set<String> = []
    private let queue = DispatchQueue(label: "com.sidebrief.stt.whisper", qos: .userInitiated)

    public init(
        apiKey: String,
        endpoint: String? = nil,
        model: String? = nil,
        language: String? = nil,
        vocabulary: [String] = []
    ) {
        self.language = language
        self.vocabulary = vocabulary
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = cleanKey
        if let customEndpoint = endpoint, !customEndpoint.isEmpty {
            self.endpoint = customEndpoint
            self.model = model ?? (cleanKey.hasPrefix("gsk_") ? "whisper-large-v3-turbo" : "whisper-1")
        } else if cleanKey.hasPrefix("gsk_") {
            // Auto-detect Groq Whisper: 150ms latency, high accuracy, free tier
            self.endpoint = "https://api.groq.com/openai/v1/audio/transcriptions"
            self.model = model ?? "whisper-large-v3-turbo"
        } else {
            self.endpoint = "https://api.openai.com/v1/audio/transcriptions"
            self.model = model ?? "whisper-1"
        }
    }

    public func startSession(meetingId: String, track: AudioTrack) async throws {
        queue.sync {
            trackStates[track.id] = TrackState(
                track: track,
                meetingId: meetingId,
                pcmBuffer: Data(),
                sampleCountAccumulated: 0,
                segmentStartOffsetMs: 0,
                latestOffsetMs: 0,
                isProcessing: false
            )
        }
        continuation.yield(.started(trackId: track.id))
    }

    public func sendAudioChunk(trackId: String, pcmData: Data, sampleCount: Int, offsetMs: Int64) async throws {
        guard sampleCount > 0, !pcmData.isEmpty else { return }

        var audioToTranscribe: (Data, AudioTrack, String, Int64, Int64)?

        queue.sync {
            guard var state = trackStates[trackId] else { return }
            state.pcmBuffer.append(pcmData)
            state.sampleCountAccumulated += sampleCount
            state.latestOffsetMs = offsetMs

            // Cut where someone pauses, so that words stay whole, but don't let the text wait for longer than ten seconds.
            let seconds = Double(state.sampleCountAccumulated) / state.track.sampleRate
            let shortest = self.endpoint.contains("groq.com") ? 2.0 : 3.0
            state.quietSeconds = PCM16.rms(pcmData) < Self.pauseRMS
                ? state.quietSeconds + Double(sampleCount) / state.track.sampleRate : 0
            let isPause = state.quietSeconds >= 0.3
            if (seconds >= shortest && isPause) || seconds >= 10, !state.isProcessing {
                state.isProcessing = true
                let chunkData = state.pcmBuffer
                let startMs = state.segmentStartOffsetMs
                let endMs = state.latestOffsetMs

                // Reset buffer for next window
                state.pcmBuffer = Data()
                state.sampleCountAccumulated = 0
                state.segmentStartOffsetMs = state.latestOffsetMs

                audioToTranscribe = (chunkData, state.track, state.meetingId, startMs, endMs)
            }
            trackStates[trackId] = state
        }

        if let (data, track, meetingId, startMs, endMs) = audioToTranscribe {
            Task {
                await self.transcribeAudioChunk(track: track, meetingId: meetingId, pcmData: data, startMs: startMs, endMs: endMs)
            }
        }
    }

    public func endSession(trackId: String) async throws {
        var finalChunk: (Data, AudioTrack, String, Int64, Int64)?

        queue.sync {
            guard let state = trackStates.removeValue(forKey: trackId) else { return }
            if !state.pcmBuffer.isEmpty {
                finalChunk = (state.pcmBuffer, state.track, state.meetingId, state.segmentStartOffsetMs, state.latestOffsetMs)
            }
        }

        if let (data, track, meetingId, startMs, endMs) = finalChunk {
            await self.transcribeAudioChunk(track: track, meetingId: meetingId, pcmData: data, startMs: startMs, endMs: endMs)
        }

        continuation.yield(.closed(trackId: trackId))
    }

    private func transcribeAudioChunk(track: AudioTrack, meetingId: String, pcmData: Data, startMs: Int64, endMs: Int64) async {
        defer {
            queue.sync {
                if var state = trackStates[track.id] {
                    state.isProcessing = false
                    trackStates[track.id] = state
                }
            }
        }

        guard !pcmData.isEmpty else { return }

        // Noise floor gate: skip sending silent audio to Whisper, which causes hallucinated repetitive text
        let sampleCount = pcmData.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return }
        var sumSquares: Double = 0
        pcmData.withUnsafeBytes { rawPtr in
            if let base = rawPtr.baseAddress?.assumingMemoryBound(to: Int16.self) {
                for i in 0..<sampleCount {
                    let s = Double(base[i])
                    sumSquares += s * s
                }
            }
        }
        let chunkRMS = sqrt(sumSquares / Double(sampleCount))
        guard chunkRMS >= 20.0 else { return }

        let wavData = Self.createWavData(fromPCM16: pcmData, sampleRate: Int(track.sampleRate), channels: track.channelCount)

        guard let request = request(wav: wavData) else { return }

        do {
            let (data, response) = try await send(request)
            guard let httpResponse = response as? HTTPURLResponse else { return }
            guard (200...299).contains(httpResponse.statusCode) else {
                let errBody = String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)"
                _ = queue.sync { failedTracks.insert(track.id) }
                continuation.yield(.error(trackId: track.id, message: "Whisper STT error (\(httpResponse.statusCode)): \(errBody)"))
                return
            }

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = json["text"] as? String else {
                return
            }

            let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanText.isEmpty else { return }

            let segId = UUID().uuidString
            let segment = TranscriptSegment(
                id: segId,
                meetingId: meetingId,
                trackId: track.id,
                providerSegmentId: segId,
                speakerLabel: track.sourceType == .microphone ? SpeakerLabel.user : SpeakerLabel.others,
                text: cleanText,
                startOffsetMs: startMs,
                endOffsetMs: endMs,
                isProvisional: false
            )
            if queue.sync(execute: { failedTracks.remove(track.id) }) != nil { continuation.yield(.started(trackId: track.id)) }
            continuation.yield(.committed(segment: segment))
        } catch {
            _ = queue.sync { failedTracks.insert(track.id) }
            continuation.yield(.error(trackId: track.id, message: error.localizedDescription))
        }
    }

    /// One upload, with the spoken language and the words to get right when the user gave them.
    func request(wav: Data) -> URLRequest? {
        guard let url = URL(string: endpoint) else { return nil }
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var fields = [("model", model)]
        if let language { fields.append(("language", language)) }
        if let prompt = Self.prompt(for: vocabulary) { fields.append(("prompt", prompt)) }
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        return request
    }

    /// Whisper reads only about the last 220 tokens of its prompt, so the list ends before that. The first words count most.
    static func prompt(for vocabulary: [String]) -> String? {
        var words = ""
        for word in vocabulary.map({ $0.components(separatedBy: .newlines).joined(separator: " ") }) where !word.isEmpty {
            guard words.count + word.count < 500 else { break }
            words += (words.isEmpty ? "" : ", ") + word
        }
        return words.isEmpty ? nil : words + "."
    }

    /// Tries again after a short wait, because a piece of audio that isn't sent is missing from the transcript.
    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        for attempt in 1...2 {
            if let (data, response) = try? await session.data(for: request) {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status != 429, status < 500 { return (data, response) }
            }
            try await Task.sleep(for: .seconds(attempt))
        }
        return try await session.data(for: request)
    }

    /// Wraps raw 16-bit PCM samples in a standard 44-byte RIFF WAV header
    public static func createWavData(fromPCM16 pcmData: Data, sampleRate: Int, channels: Int) -> Data {
        var wav = Data()
        let byteRate = sampleRate * channels * 2
        let blockAlign = channels * 2
        let subchunk2Size = pcmData.count
        let chunkSize = 36 + subchunk2Size

        // RIFF header
        wav.append("RIFF".data(using: .utf8)!)
        var cSize = UInt32(chunkSize).littleEndian
        wav.append(Data(bytes: &cSize, count: 4))
        wav.append("WAVE".data(using: .utf8)!)

        // fmt chunk
        wav.append("fmt ".data(using: .utf8)!)
        var subchunk1Size = UInt32(16).littleEndian
        wav.append(Data(bytes: &subchunk1Size, count: 4))
        var audioFormat = UInt16(1).littleEndian // PCM
        wav.append(Data(bytes: &audioFormat, count: 2))
        var numChannels = UInt16(channels).littleEndian
        wav.append(Data(bytes: &numChannels, count: 2))
        var sRate = UInt32(sampleRate).littleEndian
        wav.append(Data(bytes: &sRate, count: 4))
        var bRate = UInt32(byteRate).littleEndian
        wav.append(Data(bytes: &bRate, count: 4))
        var bAlign = UInt16(blockAlign).littleEndian
        wav.append(Data(bytes: &bAlign, count: 2))
        var bitsPerSample = UInt16(16).littleEndian
        wav.append(Data(bytes: &bitsPerSample, count: 2))

        // data chunk
        wav.append("data".data(using: .utf8)!)
        var dataSize = UInt32(subchunk2Size).littleEndian
        wav.append(Data(bytes: &dataSize, count: 4))
        wav.append(pcmData)

        return wav
    }
}
