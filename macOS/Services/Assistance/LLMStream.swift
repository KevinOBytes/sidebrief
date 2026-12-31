import Foundation

/// Reads an answer that arrives piece by piece, and puts it together in the shape of a whole one.
/// Understands OpenAI's format, which OpenRouter and local servers share, and Anthropic's.
struct LLMStream {
    private(set) var text = ""
    private(set) var isDone = false
    private var stop: String?
    private var usage: [String: Any] = [:]
    private var error: Any?
    private var isAnthropic = false
    private var hasEvents = false
    /// Some servers ignore the wish for a stream and send one plain answer.
    private var plain = ""

    /// Returns true when there is more text than before.
    mutating func read(_ line: String) -> Bool {
        guard line.hasPrefix("data:") else {
            let isControl = [":", "event:", "id:", "retry:"].contains { line.hasPrefix($0) }
            if !isControl { plain += line + "\n" }
            return false
        }
        hasEvents = true
        let content = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if content == "[DONE]" {
            isDone = true
            return false
        }
        guard let json = (try? JSONSerialization.jsonObject(with: Data(content.utf8))) as? [String: Any] else { return false }
        if let problem = json["error"], !(problem is NSNull) {
            error = problem
            isDone = true
            return false
        }
        if let type = json["type"] as? String, json["choices"] == nil { return readAnthropic(type, json) }

        if let spent = json["usage"] as? [String: Any] { usage = spent }
        guard let choice = (json["choices"] as? [[String: Any]])?.first else { return false }
        if let reason = choice["finish_reason"] as? String { stop = reason }
        return add((choice["delta"] as? [String: Any])?["content"] as? String)
    }

    private mutating func readAnthropic(_ type: String, _ json: [String: Any]) -> Bool {
        isAnthropic = true
        switch type {
        case "message_start":
            add(usage: (json["message"] as? [String: Any])?["usage"])
        case "content_block_start":
            // Only the last text block is the answer, as in a whole one.
            if (json["content_block"] as? [String: Any])?["type"] as? String == "text" { text = "" }
        case "content_block_delta":
            return add((json["delta"] as? [String: Any])?["text"] as? String)
        case "message_delta":
            if let reason = (json["delta"] as? [String: Any])?["stop_reason"] as? String { stop = reason }
            add(usage: json["usage"])
        case "message_stop":
            isDone = true
        default: break
        }
        return false
    }

    private mutating func add(_ piece: String?) -> Bool {
        guard let piece, !piece.isEmpty else { return false }
        text += piece
        return true
    }

    private mutating func add(usage more: Any?) {
        for (key, value) in more as? [String: Any] ?? [:] { usage[key] = value }
    }

    var json: [String: Any] {
        guard hasEvents else { return (try? JSONSerialization.jsonObject(with: Data(plain.utf8))) as? [String: Any] ?? [:] }
        if let error { return ["error": error] }
        // An answer that ends without a reason was cut off on the way.
        if isAnthropic {
            return ["stop_reason": stop ?? "max_tokens", "content": [["type": "text", "text": text]], "usage": usage]
        }
        return [
            "choices": [["finish_reason": stop ?? (isDone ? "stop" : "length"), "message": ["content": text]] as [String: Any]],
            "usage": usage
        ]
    }
}
