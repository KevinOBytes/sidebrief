import Foundation

public enum TranscriptionEvent: Sendable {
    case started(trackId: String)
    case provisional(segment: TranscriptSegment)
    case committed(segment: TranscriptSegment)
    case error(trackId: String, message: String)
    case closed(trackId: String)
}

public enum STTProviderType: String, CaseIterable, Identifiable, Sendable {
    case appleSpeech = "apple_speech"
    case elevenlabs = "elevenlabs"
    case whisper = "whisper"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleSpeech:
            return "Apple Speech (on this Mac)"
        case .elevenlabs:
            return "ElevenLabs Scribe"
        case .whisper:
            return "OpenAI Whisper"
        }
    }
}

public protocol TranscriptionServiceProtocol: Sendable {
    func startSession(meetingId: String, track: AudioTrack) async throws
    func sendAudioChunk(trackId: String, pcmData: Data, sampleCount: Int, offsetMs: Int64) async throws
    func endSession(trackId: String) async throws
    var eventStream: AsyncStream<TranscriptionEvent> { get }
}

