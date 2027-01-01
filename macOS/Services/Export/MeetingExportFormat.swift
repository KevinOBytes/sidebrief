import AppKit
import Foundation

public enum MeetingExportFormat: String, CaseIterable, Identifiable, Sendable {
    case pdf
    case markdown
    case text
    case subtitles
    case json

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .pdf: "PDF"
        case .markdown: "Markdown"
        case .text: "Plain text"
        case .subtitles: "Subtitles (SRT)"
        case .json: "JSON"
        }
    }

    public var fileExtension: String {
        switch self {
        case .pdf: "pdf"
        case .markdown: "md"
        case .text: "txt"
        case .subtitles: "srt"
        case .json: "json"
        }
    }
}

extension MeetingExportService {
    @MainActor
    public func data(
        _ format: MeetingExportFormat, meeting: Meeting, segments: [TranscriptSegment], summary: MeetingSummary?
    ) -> Data? {
        switch format {
        case .pdf: generatePDFData(meeting: meeting, segments: segments, summary: summary)
        case .markdown: Data(Self.markdown(meeting: meeting, segments: segments, summary: summary).utf8)
        case .text: Data(generatePlainText(meeting: meeting, segments: segments, summary: summary).utf8)
        case .subtitles: Data(Self.subtitles(segments).utf8)
        case .json: generateJSONData(meeting: meeting, segments: segments, summary: summary)
        }
    }

    static func markdown(meeting: Meeting, segments: [TranscriptSegment], summary: MeetingSummary?) -> String {
        var parts = ["# \(meeting.title)", (meeting.actualStartTime ?? meeting.createdAt).formatted(date: .long, time: .shortened)]
        for section in summary.map({ sections(of: $0, checkboxes: true) }) ?? [] {
            parts.append("## \(section.title)\n\n" + section.lines.map { section.isList ? "- \($0)" : $0 }.joined(separator: "\n"))
        }
        parts.append("## Transcript\n\n" + segments.map { segment in
            "**\(segment.speakerLabel)** \(segment.text)" + (segment.translation.map { "\n\n> \($0)" } ?? "")
        }.joined(separator: "\n\n"))
        return parts.joined(separator: "\n\n") + "\n"
    }

    static func subtitles(_ segments: [TranscriptSegment]) -> String {
        func time(_ ms: Int64) -> String {
            String(format: "%02d:%02d:%02d,%03d", Int(ms / 3_600_000), Int(ms / 60_000 % 60), Int(ms / 1_000 % 60), Int(ms % 1_000))
        }
        return segments.enumerated().map { index, segment in
            "\(index + 1)\n\(time(segment.startOffsetMs)) --> \(time(segment.endOffsetMs))\n\(segment.speakerLabel): \(segment.text)\n"
        }.joined(separator: "\n")
    }
}

@MainActor
enum SavePanel {
    /// Returns nil when the user cancels.
    static func ask(name: String, fileExtension: String) -> URL? {
        let panel = NSSavePanel()
        let safeName = name.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: "-")
        panel.nameFieldStringValue = "\(safeName.isEmpty ? "Meeting" : safeName).\(fileExtension)"
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}
