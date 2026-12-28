import Foundation

/// Transcribes each track over its own ElevenLabs realtime connection.
///
/// The other side of a call can hold several people, so that track also asks who is speaking. The microphone is the user.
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

    /// The first realtime model that tells speakers apart and notices when someone has finished.
    public static let defaultModel = "scribe_v3_live"

    /// - Parameters:
    ///   - languageCode: The spoken language, or nil to let ElevenLabs detect it.
    ///   - vocabulary: Names and terms to listen for. ElevenLabs charges about 20% more when any are sent.
    public convenience init(
        apiKey: String,
        modelId: String = ElevenLabsStreamingSTTAdapter.defaultModel,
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
        modelId: String = ElevenLabsStreamingSTTAdapter.defaultModel,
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
        let connection = ElevenLabsTrackConnection(
            track: track,
            meetingId: meetingId,
            request: makeRequest(sampleRate: Int(track.sampleRate), labelsSpeakers: track.sourceType == .systemAudio),
            timing: timing,
            connect: connect,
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

    struct CheckFailed: LocalizedError, Equatable {
        let errorDescription: String?
    }

    /// Opens the same live session that a meeting needs, with speaker labels, and closes it before any audio is sent.
    /// So it finds a key that exists but may not transcribe, and not only a wrong one.
    public func check(within limit: Duration = .seconds(10)) async throws {
        let socket = connect(makeRequest(sampleRate: 48_000, labelsSpeakers: true))
        let timeout = Task {
            try await Task.sleep(for: limit)
            socket.close()
        }
        defer {
            timeout.cancel()
            socket.close()
        }
        while true {
            let text: String
            do {
                text = try await socket.receive()
            } catch {
                if let status = socket.refusedStatus, status == 401 || status == 403 {
                    throw CheckFailed(errorDescription: "ElevenLabs refused the API key. Copy the whole key again, and make sure it may use Speech to Text.")
                }
                throw CheckFailed(errorDescription: "ElevenLabs couldn't be reached. \(error.localizedDescription)")
            }
            switch ElevenLabsMessage(text) {
            case .sessionStarted: return
            case .failure(_, let detail):
                throw CheckFailed(errorDescription: detail.isEmpty ? "ElevenLabs couldn't start a live session." : detail)
            default: continue
            }
        }
    }

    func makeRequest(sampleRate: Int, labelsSpeakers: Bool = false) -> URLRequest {
        var components = URLComponents(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime")!
        var items = [
            URLQueryItem(name: "model_id", value: modelId),
            URLQueryItem(name: "audio_format", value: "pcm_\(sampleRate)"),
            // Ends a line when the sentence sounds finished, or else after a pause.
            URLQueryItem(name: "commit_strategy", value: "turn_prediction"),
            URLQueryItem(name: "end_of_turn_silence_ms", value: "500"),
            URLQueryItem(name: "vad_silence_threshold_secs", value: "1.2")
        ]
        if labelsSpeakers { items.append(URLQueryItem(name: "diarize", value: "true")) }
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
