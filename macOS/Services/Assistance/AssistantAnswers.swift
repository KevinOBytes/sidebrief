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
        let reason: String?
    }

    struct Evidence: Decodable {
        let quote: String
        let memoryNumber: Int?
    }

    let topic: String
    let response: Response
    let alternatives: [Response]
    let evidence: [Evidence]
    let uncertainty: String?
    let followUps: [String]

    static let schema = LLMSchema(name: "suggestion", json: """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["topic", "response", "alternatives", "evidence", "uncertainty", "followUps"],
      "properties": {
        "topic": {"type": "string", "description": "The question or point being discussed, in a few words"},
        "response": {"$ref": "#/$defs/response"},
        "alternatives": {"type": "array", "items": {"$ref": "#/$defs/response"}},
        "evidence": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["quote", "memoryNumber"],
            "properties": {
              "quote": {"type": "string", "description": "Exact words copied from the source"},
              "memoryNumber": {"type": ["integer", "null"], "description": "Null when the transcript is the source"}
            }
          }
        },
        "uncertainty": {"type": ["string", "null"]},
        "followUps": {"type": "array", "items": {"type": "string"}, "description": "Up to two short questions to ask next"}
      },
      "$defs": {
        "response": {
          "type": "object",
          "additionalProperties": false,
          "required": ["label", "text", "reason"],
          "properties": {
            "label": {"type": "string", "description": "What kind of response it is, in one to three words"},
            "text": {"type": "string"},
            "reason": {"type": ["string", "null"]}
          }
        }
      }
    }
    """)

    func card(for request: SuggestionRequest, model: String, latencyMs: Int64, usage: LLMUsage) -> SuggestionCard {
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
            meetingId: request.meetingId,
            contextRevision: request.contextRevision,
            triggerReason: request.reason,
            detectedTopicOrQuestion: topic,
            primaryResponse: SuggestionAlternative(label: response.label, text: response.text, rationale: response.reason),
            alternatives: alternatives.prefix(2).map {
                SuggestionAlternative(label: $0.label, text: $0.text, rationale: $0.reason)
            },
            evidenceCategory: category,
            evidenceQuotes: checked.map { $0.quote },
            uncertaintyNote: uncertainty.flatMap { $0.isEmpty ? nil : $0 },
            suggestedFollowUps: Array(followUps.prefix(2)),
            modelId: model,
            latencyMs: latencyMs,
            promptTokens: usage.promptTokens,
            completionTokens: usage.completionTokens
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
