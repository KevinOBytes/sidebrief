import Testing
import Foundation
import PDFKit
@testable import SidebriefCore

@Suite("Export & Speaker Management Tests")
struct ExportAndSpeakerTests {

    @Test("Plain Text Transcript Export Format")
    func testPlainTextExport() {
        let exportService = MeetingExportService.shared
        let meeting = Meeting(
            spaceId: "space-work",
            title: "Q4 Architecture Planning",
            agenda: "Review roadmap and audio capture",
            sensitivity: "confidential"
        )

        let segments = [
            TranscriptSegment(
                meetingId: meeting.id,
                trackId: "track-mic",
                speakerLabel: "You",
                text: "Let's align on the new export format and speaker naming.",
                startOffsetMs: 0,
                endOffsetMs: 2400,
                isProvisional: false
            ),
            TranscriptSegment(
                meetingId: meeting.id,
                trackId: "track-sys",
                speakerLabel: "Sarah (Lead Engineer)",
                text: "We should support native PDF, plain text, and JSON.",
                startOffsetMs: 2500,
                endOffsetMs: 5100,
                isProvisional: false
            )
        ]

        let summary = MeetingSummary(
            meetingId: meeting.id,
            overview: "Discussed export capabilities and speaker identification.",
            keyPoints: ["Added PDF vector generation", "Enabled platform-wide speaker naming"],
            decisions: [
                DecisionItem(title: "Multi-Format Export", rationale: "Enables instant PDF/TXT/JSON downloading")
            ],
            actionItems: [
                ActionItem(task: "Deploy update to team", assignee: "Kevin", dueDate: "Friday")
            ]
        )

        let plainText = exportService.generatePlainText(meeting: meeting, segments: segments, summary: summary)

        #expect(plainText.contains("SIDEBRIEF MEETING JOURNAL"))
        #expect(plainText.contains("Title:    Q4 Architecture Planning"))
        #expect(plainText.contains("Speakers: Sarah (Lead Engineer), You"))
        #expect(plainText.contains("--- SUMMARY ---"))
        #expect(plainText.contains("Discussed export capabilities"))
        #expect(plainText.contains("--- KEY POINTS ---"))
        #expect(plainText.contains("Added PDF vector generation"))
        #expect(plainText.contains("--- DECISIONS ---"))
        #expect(plainText.contains("Multi-Format Export"))
        #expect(plainText.contains("--- ACTIONS ---"))
        #expect(plainText.contains("[ ] Deploy update to team (Kevin, due Friday)"))
        #expect(plainText.contains("--- TRANSCRIPT ---"))
        #expect(plainText.contains("[00:00] You: Let's align on the new export format"))
        #expect(plainText.contains("[00:02] Sarah (Lead Engineer): We should support native PDF"))
    }

    @Test("Structured JSON Transcript Export Format")
    func testJSONExport() throws {
        let exportService = MeetingExportService.shared
        let meeting = Meeting(
            spaceId: "space-work",
            title: "Sprint Retrospective",
            agenda: "",
            sensitivity: "internal"
        )

        let segments = [
            TranscriptSegment(
                meetingId: meeting.id,
                trackId: "track-mic",
                speakerLabel: "You",
                text: "Session concluded cleanly.",
                startOffsetMs: 1200,
                endOffsetMs: 3400,
                isProvisional: false
            )
        ]

        let summary = MeetingSummary(
            meetingId: meeting.id,
            overview: "Sprint completed with 100% velocity.",
            keyPoints: ["All targets hit"],
            decisions: [],
            actionItems: []
        )

        guard let jsonData = exportService.generateJSONData(meeting: meeting, segments: segments, summary: summary) else {
            #expect(Bool(false), "JSON data generation returned nil")
            return
        }

        #expect(!jsonData.isEmpty)

        // Validate JSON deserialization
        let obj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        #expect(obj != nil)
        #expect(obj?["schemaVersion"] as? String == "1.0")
        #expect(obj?["generator"] as? String == "Sidebrief macOS")

        let meetingObj = obj?["meeting"] as? [String: Any]
        #expect(meetingObj?["id"] as? String == meeting.id)
        #expect(meetingObj?["title"] as? String == "Sprint Retrospective")

        let segmentsArray = obj?["transcript"] as? [[String: Any]]
        #expect(segmentsArray?.count == 1)
        #expect(segmentsArray?.first?["speaker"] as? String == "You")
        #expect(segmentsArray?.first?["text"] as? String == "Session concluded cleanly.")

        let participants = meetingObj?["participants"] as? [String]
        #expect(participants?.contains("You") == true)
    }

    @Test("Native Vector PDF Generation")
    func testPDFExport() {
        let exportService = MeetingExportService.shared
        let meeting = Meeting(
            spaceId: "space-work",
            title: "Board of Directors Briefing",
            agenda: "Quarterly performance review",
            sensitivity: "restricted"
        )

        let segments = [
            TranscriptSegment(
                meetingId: meeting.id,
                trackId: "track-mic",
                speakerLabel: "You",
                text: "Welcome everyone to the quarterly board meeting.",
                startOffsetMs: 0,
                endOffsetMs: 2500,
                isProvisional: false
            ),
            TranscriptSegment(
                meetingId: meeting.id,
                trackId: "track-sys",
                speakerLabel: "Evelyn Reed (CFO)",
                text: "Revenue surpassed expectations by fourteen percent.",
                startOffsetMs: 3000,
                endOffsetMs: 6500,
                isProvisional: false
            )
        ]

        let summary = MeetingSummary(
            meetingId: meeting.id,
            overview: "Revenue outpaced forecasts with 14% growth.",
            keyPoints: ["Exceeded Q3 margin goals", "Approved expansion budget"],
            decisions: [
                DecisionItem(title: "Approve Expansion", rationale: "Capital is allocated")
            ],
            actionItems: [
                ActionItem(task: "File regulatory disclosure", assignee: "Legal", dueDate: "Monday")
            ]
        )

        let pdfData = exportService.generatePDFData(meeting: meeting, segments: segments, summary: summary)
        #expect(pdfData != nil)
        guard let data = pdfData else { return }

        #expect(data.count > 100)
        // Check standard PDF magic header: %PDF
        let header = String(data: data.prefix(4), encoding: .ascii)
        #expect(header == "%PDF")
    }

    @Test("Every format that people read holds the whole summary, and a proposal isn't called a decision")
    func nothingIsLeftOut() throws {
        let meeting = Meeting(spaceId: "space-work", title: "Release")
        let summary = MeetingSummary(
            meetingId: meeting.id, overview: "The overview.", keyPoints: ["The key point"],
            decisions: [DecisionItem(title: "Ship on Friday", rationale: "", status: "proposed")],
            actionItems: [ActionItem(task: "Test large files", status: "completed")],
            unresolvedQuestions: ["Who tells the customers?"], followUpEmailDraft: "Hi all, we ship on Friday."
        )
        let long = String(repeating: "A long line that has to go on to the next page. ", count: 400) + "THE END"
        let segments = [line(long, track: "system-m", at: 0)]
        let service = MeetingExportService.shared
        let pdfData = try #require(service.generatePDFData(meeting: meeting, segments: segments, summary: summary))
        let pdf = try #require(PDFDocument(data: pdfData))
        let texts = [
            service.generatePlainText(meeting: meeting, segments: segments, summary: summary),
            MeetingExportService.markdown(meeting: meeting, segments: segments, summary: summary),
            // The PDF breaks lines, so compare without them.
            (pdf.string ?? "").components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        ]
        for text in texts {
            for part in ["The overview.", "The key point", "Ship on Friday (proposed)", "Test large files", "Who tells the customers?",
                         "Hi all, we ship on Friday.", "THE END"] {
                #expect(text.contains(part), "\(part)")
            }
            #expect(!text.lowercased().contains("confirmed"))
        }
        #expect(pdf.pageCount > 2)
    }

}
