import Foundation

/// Makes the finished meetings of one space searchable: what was concluded, and for the latest ones what was said.
enum PastMeetings {
    private static let mostSummaries = 200
    private static let mostTranscripts = 40

    /// - Parameter excluded: The meeting that is asked about, whose transcript is sent anyway.
    static func passages(in store: LocalDatabaseStore, spaceId: String, excluding excluded: String? = nil) -> [MemoryPassage] {
        let meetings = store.getMeetings(spaceId: spaceId).filter { $0.state == .completed && $0.id != excluded }.prefix(mostSummaries)
        return meetings.enumerated().flatMap { position, meeting -> [MemoryPassage] in
            let summary = store.getSummary(meetingId: meeting.id).map(text) ?? ""
            let spoken = position < mostTranscripts
                ? store.getTranscriptSegments(meetingId: meeting.id).filter { !$0.isProvisional }
                    .map { "\($0.speakerLabel): \($0.text)" }.joined(separator: "\n\n")
                : ""
            return passages(summary, "summary", of: meeting) + passages(spoken, "transcript", of: meeting)
        }
    }

    /// The meeting that a passage comes from.
    static func meeting(of passage: MemoryPassage, in meetings: [Meeting]) -> Meeting? {
        meetings.first { passage.id.hasPrefix("meeting-\($0.id)-") }
    }

    private static func passages(_ text: String, _ part: String, of meeting: Meeting) -> [MemoryPassage] {
        let date = meeting.actualStartTime ?? meeting.createdAt
        let title = "\(meeting.title), \(part) of \(date.formatted(date: .abbreviated, time: .omitted))"
        return PassageText.split(text).enumerated().map { index, piece in
            MemoryPassage(
                id: "meeting-\(meeting.id)-\(part)-\(index)",
                kind: .meetings,
                title: CredentialRedactor.redact(title),
                text: CredentialRedactor.redact(piece),
                origin: "Sidebrief meeting",
                date: date
            )
        }
    }

    private static func text(_ summary: MeetingSummary) -> String {
        let decisions = summary.decisions.map { decision in
            let reason = decision.rationale.isEmpty ? "" : " Reason: \(decision.rationale)"
            return "Decision (\(decision.status)): \(decision.title).\(reason)"
        }
        let actions = summary.actionItems.map { action in
            let details = [action.assignee, action.dueDate.map { "due \($0)" }].compactMap { $0 }.joined(separator: ", ")
            return (action.status == "completed" ? "Action, done: " : "Action: ") + action.task + (details.isEmpty ? "" : " (\(details))")
        }
        let questions = summary.unresolvedQuestions.map { "Open question: \($0)" }
        return ([summary.overview] + summary.keyPoints + decisions + actions + questions)
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}
