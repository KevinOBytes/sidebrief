import Foundation

/// Cuts one finished line where the speaker changes.
struct SpeakerTurns {
    struct Turn: Equatable {
        var speaker: String?
        var text: String
        var start: Double?
    }

    /// Words without a speaker stay with the person around them.
    static func split(_ words: [ElevenLabsMessage.Word]) -> [Turn] {
        // Some answers hold the spaces as words of their own, and others leave them out.
        let hasSpaces = words.contains(where: \.isSpacing)
        var turns: [Turn] = []
        for word in words {
            let isSamePerson = word.isSpacing || word.speaker == nil || turns.last?.speaker == nil
                || turns.last?.speaker == word.speaker
            if let last = turns.indices.last, isSamePerson {
                turns[last].text += (hasSpaces ? "" : " ") + word.text
                if !word.isSpacing { turns[last].speaker = turns[last].speaker ?? word.speaker }
            } else {
                turns.append(Turn(speaker: word.isSpacing ? nil : word.speaker, text: word.text, start: word.start))
            }
        }
        return turns.compactMap { turn in
            var turn = turn
            turn.text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return turn.text.isEmpty ? nil : turn
        }
    }
}

/// Turns the service's speaker names into "Speaker 1", "Speaker 2" and so on, in the order they first speak.
///
/// After a reconnection the service starts counting again and can't say who is who. The numbers here go on instead, because
/// a person with two numbers is easier to put right than two people with one.
struct SpeakerNumbers {
    private var labels: [String: String] = [:]
    private var merged: [String: String] = [:]
    private var count = 0

    mutating func startSession() {
        labels = [:]
        merged = [:]
    }

    mutating func label(for speaker: String) -> String {
        let speaker = current(speaker)
        if let label = labels[speaker] { return label }
        count += 1
        let label = "Speaker \(count)"
        labels[speaker] = label
        return label
    }

    /// Returns the label that has to change on lines that are already shown, or nil when there is none.
    mutating func merge(_ from: String, into: String) -> (from: String, into: String)? {
        let from = current(from), into = current(into)
        guard from != into else { return nil }
        merged[from] = into
        guard let old = labels.removeValue(forKey: from) else { return nil }
        guard let new = labels[into] else {
            labels[into] = old
            return nil
        }
        return (old, new)
    }

    private func current(_ speaker: String) -> String {
        var speaker = speaker
        while let next = merged[speaker] { speaker = next }
        return speaker
    }
}
