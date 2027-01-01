import Foundation

public enum TranscriptionEvent: Sendable {
    case started(trackId: String)
    case provisional(segment: TranscriptSegment)
    case committed(segment: TranscriptSegment)
    /// Who said a finished line is known now. It becomes several lines when more than one person spoke.
    case relabeled(segmentId: String, segments: [TranscriptSegment])
    /// Two speaker labels turned out to be the same person.
    case speakersMerged(from: String, into: String)
    case error(trackId: String, message: String)
    case closed(trackId: String)
}

/// The labels that don't come from a transcription service.
public enum SpeakerLabel {
    /// Everything on the microphone track.
    public static let user = "You"
    /// Someone on the other side of the call, when nobody can say who. That is better than a wrong name.
    public static let others = "Others"
}

extension TranscriptSegment {
    /// True for what the user's own microphone heard. The user can't rename this label.
    var isFromUser: Bool { speakerLabel == SpeakerLabel.user }
}

public enum STTProviderType: String, CaseIterable, Identifiable, Sendable {
    case appleSpeech = "apple_speech"
    case elevenlabs = "elevenlabs"
    case whisper = "whisper"
    case groq = "groq"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleSpeech:
            return "Apple Speech (on this Mac)"
        case .elevenlabs:
            return "ElevenLabs Scribe"
        case .whisper:
            return "OpenAI Whisper"
        case .groq:
            return "Groq Whisper"
        }
    }
}

public protocol TranscriptionServiceProtocol: Sendable {
    func startSession(meetingId: String, track: AudioTrack) async throws
    func sendAudioChunk(trackId: String, pcmData: Data, sampleCount: Int, offsetMs: Int64) async throws
    func endSession(trackId: String) async throws
    var eventStream: AsyncStream<TranscriptionEvent> { get }
}

