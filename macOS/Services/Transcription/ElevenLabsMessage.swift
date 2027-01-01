import Foundation

/// What the ElevenLabs realtime service sent, reduced to what the app acts on.
enum ElevenLabsMessage: Equatable, Sendable {
    enum Failure: Equatable, Sendable {
        /// Trying again can't help, for example when the key is refused.
        case fatal
        /// The session is over, but a new one can continue. Routine ends aren't worth telling the user about.
        case endsSession(isRoutine: Bool)
        /// Only this message was refused.
        case ignorable
    }

    /// One word, or the space between two, with the service's own name for who said it.
    struct Word: Equatable, Sendable {
        let text: String
        var isSpacing = false
        /// In seconds from the start of the session, when it is known.
        var start: Double?
        /// Nil while nobody can say who it was.
        var speaker: String?
    }

    case sessionStarted
    case partial(String)
    /// `index` is there when speaker labels follow in a `diarized` message with the same number.
    case committed(String, index: Int?)
    case diarized(index: Int, words: [Word])
    case speakersMerged(from: String, into: String)
    case failure(Failure, detail: String)

    /// Returns nil for messages the app has no use for.
    init?(_ text: String) {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = json["message_type"] as? String else { return nil }
        let words = json["text"] as? String ?? ""
        let detail = json["error"] as? String ?? json["message"] as? String ?? ""

        switch type {
        case "session_started":
            self = .sessionStarted
        case "partial_transcript":
            self = .partial(words)
        case "committed_transcript":
            self = .committed(words, index: json["segment_index"] as? Int)
        case "diarized_transcript":
            guard let index = json["segment_index"] as? Int else { return nil }
            self = .diarized(index: index, words: (json["words"] as? [[String: Any]] ?? []).compactMap(Self.word))
        case "speakers_merged":
            guard let from = json["from_speaker_id"] as? String, let into = json["to_speaker_id"] as? String,
                  from != into else { return nil }
            self = .speakersMerged(from: from, into: into)
        case "auth_error":
            self = .failure(.fatal, detail: "ElevenLabs refused the API key. Check it in Settings.")
        case "quota_exceeded":
            self = .failure(.fatal, detail: "Your ElevenLabs credit has run out.")
        case "unaccepted_terms", "unaccepted_terms_error":
            self = .failure(.fatal, detail: "Accept the current ElevenLabs terms on elevenlabs.io, then start again.")
        case "invalid_request":
            self = .failure(.fatal, detail: "ElevenLabs rejected the request. \(detail)")
        case "session_time_limit_exceeded", "insufficient_audio_activity":
            self = .failure(.endsSession(isRoutine: true), detail: detail)
        case "commit_throttled", "input_error", "chunk_size_exceeded":
            self = .failure(.ignorable, detail: detail)
        default:
            guard json["error"] != nil || type.hasSuffix("error") else { return nil }
            self = .failure(.endsSession(isRoutine: false), detail: detail)
        }
    }

    private static func word(_ json: [String: Any]) -> Word? {
        guard let text = json["text"] as? String else { return nil }
        return Word(
            text: text, isSpacing: json["type"] as? String == "spacing",
            start: json["start"] as? Double, speaker: json["speaker_id"] as? String
        )
    }

    static func audio(_ pcm: Data, sampleRate: Int, commit: Bool = false) -> String {
        // Base64 and a number need no escaping, so this avoids a dictionary for every chunk.
        #"{"message_type":"input_audio_chunk","audio_base_64":"\#(pcm.base64EncodedString())","#
            + #""commit":\#(commit),"sample_rate":\#(sampleRate)}"#
    }
}
