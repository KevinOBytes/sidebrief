import Foundation
import Testing
@testable import SidebriefCore

@Suite("Saved meetings")
@MainActor
struct PastMeetingTests {
    private let store = LocalDatabaseStore(
        databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("past-\(UUID().uuidString).sqlite")
    )

    private func model(_ key: String, reply: LLMStub.Reply) -> AppModel {
        let memory = MemorySettings(defaults: UserDefaults(suiteName: "past-\(UUID().uuidString)")!, honchoToken: { "" }, detect: { [] })
        let model = AppModel(store: store, memory: memory, live: LiveMeeting(audio: FakeAudio(), store: store))
        model.assistantForTests = MeetingAssistant(
            provider: .openrouter, apiKey: key, liveModel: "m", summaryModel: "m", session: LLMStub.session(key: key, reply: reply)
        )
        return model
    }

    private func save(_ id: String, _ text: String, space: String = "space-work") {
        store.saveMeeting(Meeting(id: id, spaceId: space, title: "Meeting \(id)", state: .completed))
        store.saveTranscriptSegments([line(text, track: "system-\(id)", at: 0)])
    }

    @Test("A question about a saved meeting is answered, kept and counted")
    func asksSavedMeeting() async throws {
        save("a", "The pricing change ships in March.")
        let model = model("past-ask", reply: LLMStub.chat("In March.", extra: #","cost":0.02"#))
        let meeting = try #require(store.getMeeting(id: "a"))
        await model.ask("When does the pricing change ship?", about: meeting)
        #expect(store.getChat(meetingId: "a").map(\.text) == ["When does the pricing change ship?", "In March."])
        #expect(store.getMeeting(id: "a")?.estimatedCostUSD == 0.02)
        #expect(model.answering.isEmpty && model.answerErrors.isEmpty)
    }

    @Test("A question across meetings uses only the chosen space and names its sources")
    func asksAcrossMeetings() async throws {
        save("a", "The pricing change ships in March.")
        save("b", "Lunch was good.")
        save("c", "The pricing change is secret.", space: "space-home")
        let model = model("past-all", reply: LLMStub.chat("In March."))
        let work = try #require(model.spaces.first { $0.id == "space-work" })
        let answer = try await model.ask("pricing change", acrossMeetingsIn: work)
        #expect(answer.text == "In March." && answer.meetings.map(\.id) == ["a"])
        #expect(try await model.ask("unknown topic", acrossMeetingsIn: work).meetings.isEmpty)
    }

    @Test("A corrected line keeps what the service wrote, and loses a translation that no longer fits")
    func correctsLine() throws {
        var segment = line("The Honshu server", track: "system-a", at: 0, id: "line")
        segment.translation = "Der Honshu Server"
        store.saveMeeting(Meeting(id: "a", spaceId: "space-work", title: "A", state: .completed))
        store.saveTranscriptSegments([segment])

        store.correctSegment(segment, text: "The Honshu server", speaker: "Lena")
        #expect(store.getTranscriptSegments(meetingId: "a").first?.translation == "Der Honshu Server")
        store.correctSegment(segment, text: "The Honcho server", speaker: "Lena")
        store.correctSegment(segment, text: "The Honcho server.", speaker: "Lena")
        let saved = try #require(store.getTranscriptSegments(meetingId: "a").first)
        #expect(saved.text == "The Honcho server." && saved.speakerLabel == "Lena" && saved.translation == nil && saved.revision == 4)
        #expect(store.originalText(ofSegment: "line") == "The Honshu server")
    }

    @Test("Empty rows aren't saved, and a new summary takes the place of an edited one")
    func editsSummary() async throws {
        save("a", "We ship on Friday.")
        var summary = MeetingSummary(meetingId: "a", version: 3, overview: "Edited by hand", keyPoints: ["One", " "])
        summary.actionItems = [ActionItem(task: ""), ActionItem(task: "Test", status: "completed")]
        let cleaned = SummaryEditor.cleaned(summary)
        #expect(cleaned.keyPoints == ["One"] && cleaned.actionItems.map(\.task) == ["Test"])
        store.saveSummary(cleaned)
        #expect(store.getSummary(meetingId: "a")?.actionItems.first?.status == "completed")

        let answer = #"{"overview":"Written again","keyPoints":[],"decisions":[],"actions":[],"openQuestions":[],"followUpEmail":null}"#
        let model = model("past-summary", reply: LLMStub.chat(answer))
        model.summarize(try #require(store.getMeeting(id: "a")))
        #expect(await eventually { model.summarizing.isEmpty })
        if let problem = model.summaryErrors["a"] { Issue.record("\(problem)") }
        #expect(store.getSummary(meetingId: "a")?.overview == "Written again")
    }
}
