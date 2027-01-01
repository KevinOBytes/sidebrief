import Foundation

/// Builds the transcript from live updates. Each track has at most one unfinished line, always at the end.
struct TranscriptAssembler {
    private(set) var segments: [TranscriptSegment] = []
    /// Names the user gave to speakers, by the label the transcription uses.
    private var names: [String: String] = [:]

    mutating func apply(_ incoming: TranscriptSegment) -> TranscriptSegment {
        var segment = incoming
        segment.speakerLabel = names[segment.speakerLabel] ?? segment.speakerLabel
        // The next words of the same line arrive several times a second, and its first translation stays until there is a newer one.
        if segment.isProvisional, segment.translation == nil {
            segment.translation = segments.first { $0.id == segment.id && $0.isProvisional }?.translation
        }
        segments.removeAll { $0.id == segment.id || ($0.isProvisional && $0.trackId == segment.trackId) }
        if segment.isProvisional {
            segments.append(segment)
        } else {
            // A finished line goes where it was said, because the two tracks finish at different times.
            let index = segments.lastIndex { !$0.isProvisional && $0.startOffsetMs <= segment.startOffsetMs }
            segments.insert(segment, at: index.map { $0 + 1 } ?? 0)
        }
        return segment
    }

    mutating func rename(_ label: String, to name: String) {
        // Lines already renamed once carry the new label, so follow that chain as well.
        for (original, current) in names where current == label { names[original] = name }
        names[label] = name
        for index in segments.indices where segments[index].speakerLabel == label {
            segments[index].speakerLabel = name
        }
    }

    /// Puts the lines that name the speakers in the place of the finished line they came from.
    /// Returns them with the user's own names for those speakers.
    mutating func replace(_ id: String, with lines: [TranscriptSegment]) -> [TranscriptSegment] {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return [] }
        let old = segments[index]
        let named = lines.map { line in
            var line = line
            line.speakerLabel = names[line.speakerLabel] ?? line.speakerLabel
            // A translation of the whole line fits only when the line stayed whole.
            if lines.count == 1 { line.translation = old.translation }
            return line
        }
        segments.replaceSubrange(index...index, with: named)
        return named
    }

    /// Joins two labels of the same person. A name the user gave to either of them is kept.
    /// Returns the label that changed and the one that took its place.
    mutating func merge(_ from: String, into: String) -> (from: String, into: String) {
        let old = names[from] ?? from, new = names[into] ?? into
        let keepsOld = names[from] != nil && names[into] == nil
        let change = keepsOld ? (from: new, into: old) : (from: old, into: new)
        if change.from != change.into { rename(change.from, to: change.into) }
        names[from] = change.into
        names[into] = change.into
        return change
    }

    mutating func remove(_ ids: [String]) {
        segments.removeAll { ids.contains($0.id) }
    }

    mutating func setTranslation(_ text: String, for id: String) -> TranscriptSegment? {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return nil }
        segments[index].translation = text
        return segments[index]
    }

    /// Only for a line that is still being said. A finished one gets a translation of all of it.
    mutating func setPreview(_ text: String, for id: String) -> Bool {
        guard let index = segments.firstIndex(where: { $0.id == id && $0.isProvisional }) else { return false }
        segments[index].translation = text
        return true
    }

    mutating func dropUnfinished() {
        segments.removeAll(where: \.isProvisional)
    }
}
