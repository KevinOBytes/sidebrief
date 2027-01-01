import Foundation

/// Ranks passages against a query on this Mac with BM25 word matching.
struct PassageIndex: Sendable {
    private struct Posting: Sendable {
        let passage: Int
        let count: Int
    }

    private let passages: [MemoryPassage]
    private let lengths: [Int]
    private let averageLength: Double
    private let postings: [String: [Posting]]

    var count: Int { passages.count }

    init(_ passages: [MemoryPassage]) {
        var postings: [String: [Posting]] = [:]
        var lengths: [Int] = []
        for (index, passage) in passages.enumerated() {
            let terms = Self.terms(in: passage.title + " " + passage.text)
            lengths.append(terms.count)
            for (term, count) in Dictionary(terms.map { ($0, 1) }, uniquingKeysWith: +) {
                postings[term, default: []].append(Posting(passage: index, count: count))
            }
        }
        self.passages = passages
        self.lengths = lengths
        self.averageLength = max(1, Double(lengths.reduce(0, +)) / Double(max(1, lengths.count)))
        self.postings = postings
    }

    /// Returns the best matches first. A passage must share two different words with the query,
    /// or every word of a one-word query, so that a chance match doesn't look like a memory.
    func search(_ query: String, limit: Int) -> [MemoryPassage] {
        let queryTerms = Set(Self.terms(in: query))
        guard !queryTerms.isEmpty, limit > 0 else { return [] }

        let saturation = 1.2, lengthWeight = 0.75
        var scores: [Int: (score: Double, matches: Int)] = [:]
        for term in queryTerms {
            guard let matches = postings[term] else { continue }
            let documents = Double(passages.count), frequency = Double(matches.count)
            let rarity = log(1 + (documents - frequency + 0.5) / (frequency + 0.5))
            for match in matches {
                let count = Double(match.count)
                let length = Double(lengths[match.passage]) / averageLength
                let weight = count * (saturation + 1)
                    / (count + saturation * (1 - lengthWeight + lengthWeight * length))
                let previous = scores[match.passage] ?? (0, 0)
                scores[match.passage] = (previous.score + rarity * weight, previous.matches + 1)
            }
        }

        let required = min(2, queryTerms.count)
        return scores
            .filter { $0.value.matches >= required }
            .sorted { ($0.value.score, -$0.key) > ($1.value.score, -$1.key) }
            .prefix(limit)
            .map { passages[$0.key] }
    }

    static func terms(in text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count > 1 && !commonWords.contains($0) }
    }

    private static let commonWords: Set<String> = [
        "about", "all", "also", "an", "and", "any", "are", "as", "at", "be", "been", "but", "by", "can", "could",
        "did", "do", "does", "don", "for", "from", "get", "go", "going", "got", "had", "has", "have", "he", "her",
        "his", "how", "if", "in", "into", "is", "it", "its", "just", "know", "let", "like", "ll", "me", "more",
        "my", "no", "not", "now", "of", "ok", "okay", "on", "one", "or", "our", "out", "re", "really", "right",
        "she", "should", "so", "some", "than", "that", "the", "their", "them", "then", "there", "these", "they",
        "thing", "things", "think", "this", "to", "up", "us", "ve", "very", "want", "was", "we", "well", "were",
        "what", "when", "where", "which", "who", "why", "will", "with", "would", "yeah", "yes", "you", "your"
    ]
}
