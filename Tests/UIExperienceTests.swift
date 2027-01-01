import Testing
import AppKit
import Foundation
@testable import SidebriefCore

@Suite("UI & Experience Enhancement Tests")
struct UIExperienceTests {

    @Test("Speaker Color Palette is Deterministic and Distinct")
    func testSpeakerColorPaletteDeterminism() {
        let colorYou1 = SpeakerColorPalette.theme(for: "You").name
        let colorYou2 = SpeakerColorPalette.theme(for: "you").name
        #expect(colorYou1 == "Blue")
        #expect(colorYou2 == "Blue")

        let aliceColor1 = SpeakerColorPalette.theme(for: "Alice").name
        let aliceColor2 = SpeakerColorPalette.theme(for: "Alice").name
        #expect(aliceColor1 == aliceColor2)

        let bobColor = SpeakerColorPalette.theme(for: "Bob").name
        #expect(!bobColor.isEmpty)
    }

    @Test("Text Scale Preferences Provide Readable Typography Dimensions")
    func testTextScaleDimensions() {
        let compact = TextScalePreference.compact
        let regular = TextScalePreference.regular
        let spacious = TextScalePreference.spacious

        #expect(compact.transcriptBodySize < regular.transcriptBodySize)
        #expect(regular.transcriptBodySize < spacious.transcriptBodySize)
        #expect(regular.transcriptBodySize >= 13.0)
        #expect(spacious.transcriptBodySize >= 15.0)

        #expect(regular.suggestionBodySize >= 14.0)
        #expect(spacious.suggestionBodySize >= 16.0)
    }

    @Test("Text colors are readable in light and dark mode")
    func textContrast() {
        let colors = SpeakerColorPalette.themes.map(\.readable) + [.quiet, .caution, .good, .recording, .translated]
        for color in colors {
            #expect(ReadableColor.contrast(color.light, 0xECECEC) >= 4.5)
            #expect(ReadableColor.contrast(color.dark, 0x3A3A3C) >= 4.5)
        }
        #expect(abs(ReadableColor.contrast(0x000000, 0xFFFFFF) - 21) < 0.01)
    }

    @Test("Search finds words in the text and in the translation, whatever their case")
    func transcriptSearch() {
        func line(_ id: String, _ text: String, _ translation: String? = nil) -> TranscriptSegment {
            TranscriptSegment(
                id: id, meetingId: "m", trackId: "mic-1", speakerLabel: "You", text: text,
                translation: translation, startOffsetMs: 0, endOffsetMs: 1
            )
        }
        let lines = [line("1", "The Release is ready"), line("2", "Das ist fertig", "The release is done"), line("3", "Lunch")]
        #expect(TranscriptSearch.matches(for: "release", in: lines) == ["1", "2"])
        #expect(TranscriptSearch.matches(for: "  ", in: lines).isEmpty)
        let marked = TranscriptSearch.marked("Test, test and TEST", query: "test")
        #expect(marked.runs.filter { $0.swiftUI.backgroundColor != nil }.count == 3)
        #expect(String(marked.characters) == "Test, test and TEST")
    }

    @Test("A new suggestion waits until the one on the screen can be read")
    func readingTime() {
        func card(_ id: String, _ reason: TriggerReason) -> SuggestionCard {
            SuggestionCard(
                id: id, meetingId: "m", contextRevision: 0, triggerReason: reason, detectedTopicOrQuestion: "",
                primaryResponse: SuggestionAlternative(label: "", text: "")
            )
        }
        let shown = card("a", .question)
        #expect(ReadingTime.left(before: card("b", .cadence), replaces: shown, shownFor: 5) == 15)
        #expect(ReadingTime.left(before: card("b", .question), replaces: shown, shownFor: 9) == 0)
        #expect(ReadingTime.left(before: card("b", .shortcut), replaces: shown, shownFor: 0) == 0)
        #expect(ReadingTime.left(before: card("a", .question), replaces: shown, shownFor: 0) == 0)
    }

    @Test("Costs are shown in whole cents")
    func costText() {
        #expect(MeetingFormat.cost(0.004) == "under $0.01")
        #expect(MeetingFormat.cost(0) == 0.0.formatted(.currency(code: "USD").precision(.fractionLength(2))))
    }

    @Test("Meetings are listed by the time they started")
    func meetingOrder() {
        let store = LocalDatabaseStore(
            databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        )
        let now = Date()
        for (id, age) in [("old", 300.0), ("new", 100.0), ("middle", 200.0)] {
            store.saveMeeting(Meeting(id: id, spaceId: "space-work", title: id, actualStartTime: now.addingTimeInterval(-age), state: .completed))
        }
        #expect(store.getMeetings().map(\.id) == ["new", "middle", "old"])
    }

    @Test("The calendar list has no ended meetings and no duplicates")
    func upcomingMeetings() {
        let now = Date()
        func event(_ id: String, _ title: String, _ start: Double, _ end: Double) -> CalendarMeetingEvent {
            CalendarMeetingEvent(id: id, title: title, startDate: now + start, endDate: now + end)
        }
        let events = [
            event("1", "Later", 600, 900), event("2", "Now", -60, 60), event("3", "Ended", -900, -60), event("4", "Now", -60, 60)
        ]
        #expect(CalendarMeetingEvent.upcoming(events, at: now).map(\.title) == ["Now", "Later"])
    }

    @Test("The floating panel can be closed, resized and opened again")
    @MainActor
    func floatingPanelButtons() {
        _ = NSApplication.shared
        let panel = FloatingPanelController.makePanel()
        #expect(panel.styleMask.contains([.closable, .resizable, .titled]))
        #expect(panel.standardWindowButton(.closeButton)?.isEnabled == true)
        #expect(!panel.isReleasedWhenClosed)
    }
}
