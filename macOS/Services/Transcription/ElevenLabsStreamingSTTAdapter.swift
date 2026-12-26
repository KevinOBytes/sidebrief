import Foundation

/// Transcribes each track over its own ElevenLabs realtime connection.
public final class ElevenLabsStreamingSTTAdapter: TranscriptionServiceProtocol, @unchecked Sendable {
    private let apiKey: String
    private let modelId: String
    private let languageCode: String?
    private let vocabulary: [String]
    private let timing: ElevenLabsTrackConnection.Timing
    private let connect: @Sendable (URLRequest) -> any RealtimeSocket

    private let lock = NSLock()
    private var connections: [String: ElevenLabsTrackConnection] = [:]

    private let (stream, continuation) = AsyncStream.makeStream(of: TranscriptionEvent.self)
    public var eventStream: AsyncStream<TranscriptionEvent> { stream }

    /// - Parameters:
    ///   - languageCode: The spoken language, or nil to let ElevenLabs detect it.
    ///   - vocabulary: Names and terms to listen for. ElevenLabs charges about 20% more when any are sent.
    public convenience init(
        apiKey: String,
        modelId: String = "scribe_v2_realtime",
        languageCode: String? = nil,
        vocabulary: [String] = []
    ) {
        self.init(
            apiKey: apiKey,
            modelId: modelId,
            languageCode: languageCode,
            vocabulary: vocabulary,
            timing: ElevenLabsTrackConnection.Timing(),
            connect: { URLSessionRealtimeSocket(request: $0) }
        )
    }

    init(
        apiKey: String,
        modelId: String = "scribe_v2_realtime",
        languageCode: String? = nil,
        vocabulary: [String] = [],
        timing: ElevenLabsTrackConnection.Timing,
        connect: @escaping @Sendable (URLRequest) -> any RealtimeSocket
    ) {
        self.apiKey = apiKey
        self.modelId = modelId
        self.languageCode = languageCode
        self.vocabulary = vocabulary
        self.timing = timing
        self.connect = connect
    }

    public func startSession(meetingId: String, track: AudioTrack) async throws {
        let isMic = track.sourceType == .microphone
        let sampleRate = track.sampleRate
        let connection = ElevenLabsTrackConnection(
            track: track,
            meetingId: meetingId,
            request: makeRequest(sampleRate: Int(sampleRate)),
            timing: timing,
            connect: connect,
            nameSpeaker: { voiced in
                SpeakerDiarizationService.shared.attributeSpeaker(
                    meetingId: meetingId,
                    isMic: isMic,
                    pcmData: voiced,
                    sampleRate: sampleRate
                )
            },
            emit: { [continuation] event in continuation.yield(event) }
        )
        lock.withLock { connections[track.id] = connection }
        await connection.start()
    }

    public func sendAudioChunk(trackId: String, pcmData: Data, sampleCount: Int, offsetMs: Int64) async throws {
        let connection = lock.withLock { connections[trackId] }
        await connection?.append(pcmData, offsetMs: offsetMs)
    }

    public func endSession(trackId: String) async throws {
        let connection = lock.withLock { connections.removeValue(forKey: trackId) }
        await connection?.finish()
    }

    func makeRequest(sampleRate: Int) -> URLRequest {
        var components = URLComponents(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime")!
        var items = [
            URLQueryItem(name: "model_id", value: modelId),
            URLQueryItem(name: "audio_format", value: "pcm_\(sampleRate)"),
            URLQueryItem(name: "commit_strategy", value: "vad")
        ]
        if let languageCode {
            items.append(URLQueryItem(name: "language_code", value: languageCode))
        }
        items += Self.accepted(vocabulary).map { URLQueryItem(name: "keyterms", value: $0) }
        components.queryItems = items

        var request = URLRequest(url: components.url!)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        return request
    }

    /// ElevenLabs takes up to 100 terms and 1,000 characters in total.
    static func accepted(_ vocabulary: [String]) -> [String] {
        var characters = 0
        return vocabulary.prefix(100).filter { term in
            guard !term.isEmpty, characters + term.count <= 1_000 else { return false }
            characters += term.count
            return true
        }
    }
}
