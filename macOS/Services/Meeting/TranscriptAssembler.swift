import Foundation

/// Builds the transcript from live updates. Each track has at most one unfinished line, always at the end.
struct TranscriptAssembler {
    private(set) var segments: [TranscriptSegment] = []
    /// Names the user gave to speakers, by the label the transcription uses.
    private var names: [String: String] = [:]

    mutating func apply(_ incoming: TranscriptSegment) -> TranscriptSegment {
        var segment = incoming
        segment.speakerLabel = names[segment.speakerLabel] ?? segment.speakerLabel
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

    mutating func setTranslation(_ text: String, for id: String) -> TranscriptSegment? {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return nil }
        segments[index].translation = text
        return segments[index]
    }

    mutating func dropUnfinished() {
        segments.removeAll(where: \.isProvisional)
    }
}
