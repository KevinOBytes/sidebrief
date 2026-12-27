import Foundation

/// Checks the model's quotes against what was really said or written.
enum QuoteCheck {
    static func contains(_ quote: String, in text: String) -> Bool {
        let wanted = normalized(quote)
        return wanted.count >= 3 && normalized(text).contains(wanted)
    }

    /// Finds the segment that holds the quote, so the user can jump to it.
    static func segment(quoting quote: String, in transcript: [TranscriptSegment]) -> TranscriptSegment? {
        transcript.last { contains(quote, in: $0.text) }
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

struct SuggestionAnswer: Decodable {
    struct Response: Decodable {
        let label: String
        let text: String
        let translation: String?
        let reason: String?
    }

    struct Evidence: Decodable {
        let quote: String
        let memoryNumber: Int?
    }

    let topic: String
    let evidence: [Evidence]
    let uncertainty: String?
    let response: Response
    let alternatives: [Response]
    let followUps: [String]

    /// Models answer in this order. The evidence comes before the response, so that the response can be shown with its
    /// sources already checked while the rest is still being written.
    static let schema = LLMSchema(name: "suggestion", json: """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["topic", "evidence", "uncertainty", "response", "alternatives", "followUps"],
      "properties": {
        "topic": {"type": "string", "description": "The question or point being discussed, in a few words"},
        "evidence": {
          "type": "array",
          "description": "Up to three quotes that the response will rely on",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["quote", "memoryNumber"],
            "properties": {
              "quote": {"type": "string", "description": "Exact words copied from the source, as few as needed"},
              "memoryNumber": {"type": ["integer", "null"], "description": "Null when the transcript is the source"}
            }
          }
        },
        "uncertainty": {"type": ["string", "null"], "description": "What has to be checked, in one short sentence"},
        "response": {"$ref": "#/$defs/response"},
        "alternatives": {"type": "array", "items": {"$ref": "#/$defs/response"}},
        "followUps": {"type": "array", "items": {"type": "string"}, "description": "Up to two short questions to ask next"}
      },
      "$defs": {
        "response": {
          "type": "object",
          "additionalProperties": false,
          "required": ["label", "text", "translation", "reason"],
          "properties": {
            "label": {"type": "string", "description": "What kind of response it is, in one to three words"},
            "text": {"type": "string"},
            "translation": {"type": ["string", "null"]},
            "reason": {"type": ["string", "null"]}
          }
        }
      }
    }
    """)

    /// Reads the part up to the end of the main response, once that much has arrived.
    /// Returns nil until then, and for a model that answers in another order.
    static func beginning(of text: String) -> SuggestionAnswer? {
        guard let start = text.firstIndex(of: "{"), let key = text.range(of: "\"response\"", range: start..<text.endIndex),
              let open = text[key.upperBound...].firstIndex(of: "{"), let close = endOfObject(in: text, from: open)
        else { return nil }
        let whole = text[start...close] + #","alternatives":[],"followUps":[]}"#
        return try? JSONDecoder().decode(SuggestionAnswer.self, from: Data(whole.utf8))
    }

    /// The bracket that closes the one at `open`. Brackets inside a text don't count.
    private static func endOfObject(in text: String, from open: String.Index) -> String.Index? {
        var depth = 0, isInText = false, isEscaped = false
        for index in text[open...].indices {
            let character = text[index]
            if isInText {
                if isEscaped { isEscaped = false } else if character == "\\" { isEscaped = true } else if character == "\"" { isInText = false }
                continue
            }
            switch character {
            case "\"": isInText = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
        }
        return nil
    }

    /// - Parameters:
    ///   - id: The same for the beginning of an answer and the whole of it, so that both are one card.
    ///   - usage: Nil while the answer is still being written.
    func card(id: String, for request: SuggestionRequest, model: String, latencyMs: Int64, usage: LLMUsage?) -> SuggestionCard {
        let checked = evidence.compactMap { quote(for: $0, in: request) }
        let category: EvidenceCategory = if uncertainty?.isEmpty == false {
            .needsVerification
        } else if checked.contains(where: { $0.isFromMemory }) {
            .supportedBySource
        } else if !checked.isEmpty {
            .basedOnDiscussion
        } else {
            .inference
        }
        return SuggestionCard(
            id: id,
            meetingId: request.meetingId,
            contextRevision: request.contextRevision,
            triggerReason: request.reason,
            detectedTopicOrQuestion: topic,
            primaryResponse: Self.option(response, id: "\(id)-0"),
            alternatives: alternatives.prefix(2).enumerated().map { Self.option($0.element, id: "\(id)-\($0.offset + 1)") },
            evidenceCategory: category,
            evidenceQuotes: checked.map { $0.quote },
            uncertaintyNote: uncertainty.flatMap { $0.isEmpty ? nil : $0 },
            suggestedFollowUps: Array(followUps.prefix(2)),
            state: usage == nil ? .generating : .current,
            modelId: model,
            latencyMs: latencyMs,
            promptTokens: usage?.promptTokens,
            completionTokens: usage?.completionTokens
        )
    }

    private static func option(_ response: Response, id: String) -> SuggestionAlternative {
        let translation = response.translation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return SuggestionAlternative(
            id: id, label: response.label, text: response.text, rationale: response.reason,
            translation: translation.isEmpty || translation == response.text ? nil : translation
        )
    }

    /// A quote that isn't in its source is dropped, so the card never cites something made up.
    private func quote(for evidence: Evidence, in request: SuggestionRequest) -> (quote: EvidenceQuote, isFromMemory: Bool)? {
        if let number = evidence.memoryNumber {
            guard request.memory.indices.contains(number - 1) else { return nil }
            let passage = request.memory[number - 1]
            guard QuoteCheck.contains(evidence.quote, in: passage.text) else { return nil }
            return (EvidenceQuote(sourceTitle: passage.title, snippet: evidence.quote, sourceUrl: passage.origin), true)
        }
        guard let segment = QuoteCheck.segment(quoting: evidence.quote, in: request.transcript) else { return nil }
        return (
            EvidenceQuote(
                sourceTitle: segment.speakerLabel,
                snippet: evidence.quote,
                timestampOffsetMs: segment.startOffsetMs
            ),
            false
        )
    }
}

struct TranslationAnswer: Decodable {
    struct Line: Decodable {
        let number: Int
        let translation: String?
    }

    let lines: [Line]

    static let schema = LLMSchema(name: "translation", json: """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["lines"],
      "properties": {
        "lines": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["number", "translation"],
            "properties": {
              "number": {"type": "integer"},
              "translation": {"type": ["string", "null"]}
            }
          }
        }
      }
    }
    """)
}

struct SummaryAnswer: Decodable {
    struct Decision: Decodable {
        let title: String
        let reason: String?
        let status: String
        let evidence: String?
    }

    struct Action: Decodable {
        let task: String
        let owner: String?
        let due: String?
        let evidence: String?
    }

    let overview: String
    let keyPoints: [String]
    let decisions: [Decision]
    let actions: [Action]
    let openQuestions: [String]
    let followUpEmail: String?

    static let schema = LLMSchema(name: "summary", json: """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["overview", "keyPoints", "decisions", "actions", "openQuestions", "followUpEmail"],
      "properties": {
        "overview": {"type": "string", "description": "Three to five sentences"},
        "keyPoints": {"type": "array", "items": {"type": "string"}},
        "decisions": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["title", "reason", "status", "evidence"],
            "properties": {
              "title": {"type": "string"},
              "reason": {"type": ["string", "null"]},
              "status": {"type": "string", "enum": ["confirmed", "proposed", "rejected"]},
              "evidence": {"type": ["string", "null"]}
            }
          }
        },
        "actions": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["task", "owner", "due", "evidence"],
            "properties": {
              "task": {"type": "string"},
              "owner": {"type": ["string", "null"]},
              "due": {"type": ["string", "null"]},
              "evidence": {"type": ["string", "null"]}
            }
          }
        },
        "openQuestions": {"type": "array", "items": {"type": "string"}},
        "followUpEmail": {"type": ["string", "null"]}
      }
    }
    """)

    func summary(meetingId: String, transcript: [TranscriptSegment]) -> MeetingSummary {
        func source(_ quote: String?) -> (text: String, offsetMs: Int64)? {
            guard let quote, let segment = QuoteCheck.segment(quoting: quote, in: transcript) else { return nil }
            return (quote, segment.startOffsetMs)
        }
        return MeetingSummary(
            meetingId: meetingId,
            generatingRevision: transcript.count,
            overview: overview,
            keyPoints: keyPoints,
            decisions: decisions.map { decision in
                let evidence = source(decision.evidence)
                return DecisionItem(
                    title: decision.title,
                    rationale: decision.reason ?? "",
                    status: decision.status,
                    evidenceQuote: evidence?.text,
                    timestampOffsetMs: evidence?.offsetMs
                )
            },
            actionItems: actions.map { action in
                let evidence = source(action.evidence)
                return ActionItem(
                    task: action.task,
                    assignee: action.owner,
                    dueDate: action.due,
                    status: "pending",
                    evidenceQuote: evidence?.text,
                    timestampOffsetMs: evidence?.offsetMs
                )
            },
            unresolvedQuestions: openQuestions,
            followUpEmailDraft: followUpEmail
        )
    }
}
