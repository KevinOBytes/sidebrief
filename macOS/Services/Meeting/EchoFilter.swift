import Foundation

/// Finds lines that the microphone heard from the loudspeakers, which would otherwise count as the user's own words.
///
/// It compares words and time, so it is careful: a line has to be long enough, almost entirely the same as what the other
/// side said, and spoken at the same moment. People who repeat something do it afterwards. The recording keeps everything.
enum EchoFilter {
    private static let fewestWords = 4
    private static let share = 0.8

    static func isEcho(_ line: TranscriptSegment, of others: [TranscriptSegment]) -> Bool {
        let spoken = words(line.text)
        guard spoken.count >= fewestWords else { return false }
        let heard = others.filter {
            !$0.isFromUser && $0.startOffsetMs <= line.endOffsetMs && $0.endOffsetMs >= line.startOffsetMs
        }
        // An echo starts just after the sound it repeats, and never after that sound has ended.
        guard let start = heard.map(\.startOffsetMs).min(), let end = heard.map(\.endOffsetMs).max(),
              line.startOffsetMs >= start - 1_000, line.endOffsetMs <= end + 1_500 else { return false }
        let shared = longestCommonSequence(spoken, heard.flatMap { words($0.text) })
        return Double(shared) >= Double(spoken.count) * share
    }

    private static func words(_ text: String) -> [Substring] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }
    }

    /// How many words two texts share in the same order.
    private static func longestCommonSequence(_ first: [Substring], _ second: [Substring]) -> Int {
        var row = [Int](repeating: 0, count: second.count + 1)
        for word in first {
            var diagonal = 0
            for (index, other) in second.enumerated() {
                let above = row[index + 1]
                row[index + 1] = word == other ? diagonal + 1 : max(above, row[index])
                diagonal = above
            }
        }
        return row[second.count]
    }
}
