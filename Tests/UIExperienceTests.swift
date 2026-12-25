import Testing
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
}
