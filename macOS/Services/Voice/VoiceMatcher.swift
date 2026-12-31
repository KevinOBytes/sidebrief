import Accelerate
import Foundation

/// Compares voice profiles. Each one is a direction in 256 dimensions, and one person's voice keeps pointing the same way.
enum VoiceMatcher {
    /// Below this, two voices aren't called alike. It is on the strict side, because no name is better than a wrong one.
    static let alike: Float = 0.55
    /// The best match has to be clearly better than the next person.
    static let lead: Float = 0.08

    static func similarity(_ a: [Float], _ b: [Float]) -> Float { a.count == b.count && !a.isEmpty ? vDSP.dot(a, b) : -1 }

    static func normalized(_ vector: [Float]) -> [Float]? {
        let length = vDSP.sumOfSquares(vector).squareRoot()
        guard length.isFinite, length > 1e-6 else { return nil }
        return vDSP.divide(vector, length)
    }

    static func average(_ vectors: [[Float]]) -> [Float]? {
        guard let first = vectors.first, vectors.allSatisfy({ $0.count == first.count }) else { return nil }
        return normalized(vectors.dropFirst().reduce(first) { vDSP.add($0, $1) })
    }

    /// One profile from several pieces, or nil when they seem to be from different people. That happens when a transcription
    /// service can't tell the others apart and one name stands for all of them.
    static func profile(from pieces: [[Float]]) -> [Float]? {
        guard let rough = average(pieces) else { return nil }
        let fitting = pieces.filter { similarity($0, rough) >= alike }
        guard fitting.count * 4 >= pieces.count * 3 else { return nil }
        return average(fitting)
    }

    static func best(for voice: [Float], among people: [(name: String, profile: [Float])]) -> String? {
        let ranked = people.map { ($0.name, similarity(voice, $0.profile)) }.sorted { $0.1 > $1.1 }
        guard let first = ranked.first, first.1 >= alike else { return nil }
        if ranked.count > 1, first.1 - ranked[1].1 < lead { return nil }
        return first.0
    }
}
