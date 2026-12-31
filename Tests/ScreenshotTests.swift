import AppKit
import SwiftUI
import Testing
@testable import SidebriefCore

/// Draws every screen with made-up data into PNG files, to look at the design without opening the app.
/// Run it with `SIDEBRIEF_SCREENSHOTS=<folder> swift test --filter ScreenshotTests`.
@Suite("Screenshots", .enabled(if: ProcessInfo.processInfo.environment["SIDEBRIEF_SCREENSHOTS"] != nil))
@MainActor
struct ScreenshotTests {
    private let store = LocalDatabaseStore(
        databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("screens-\(UUID().uuidString).sqlite")
    )

    private let answer = """
    {"topic":"When the export button ships","evidence":[{"quote":"The export button ships on Friday","memoryNumber":1}],"uncertainty":"Nobody has said who tells the customers.",
    "response":{"label":"Answer","text":"It ships on Friday. The Safari fix is merged, and Priya runs the last checks tomorrow.","translation":null,"reason":"The date is in your notes."},
    "alternatives":[{"label":"Ask first","text":"Friday works if we leave the PDF option for the next release. Is that acceptable for your customers?","translation":null,"reason":null}],"followUps":["Who signs off the release?"]}
    """

    @Test("Draw all screens")
    func drawAll() async throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDEBRIEF_SCREENSHOTS"]!, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApplication.shared.setActivationPolicy(.prohibited)

        let transcriber = LateTranscriber()
        let audio = FakeAudio()
        let live = LiveMeeting(audio: audio, store: store)
        let memory = MemorySettings(defaults: UserDefaults(suiteName: "screens-\(UUID().uuidString)")!, honchoToken: { "" }, detect: {
            [MemoryConnection(kind: .claudeSessions, name: "Claude sessions", location: "/example/.claude/projects", spaceIds: [])]
        })
        let model = AppModel(store: store, memory: memory, live: live)
        fill(model)

        func draw(_ name: String, _ width: CGFloat, _ height: CGFloat, @ViewBuilder _ view: () -> some View) async throws {
            let content = view().environmentObject(model).environmentObject(live).environmentObject(memory)
            for (scheme, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                try await render(AnyView(content), size: NSSize(width: width, height: height), look: look,
                                 to: folder.appendingPathComponent("\(name)-\(scheme).png"))
            }
        }

        try await draw("1-ready", 960, 700) { LiveMeetingView() }

        let assistant = MeetingAssistant(
            provider: .openrouter, apiKey: "screens", liveModel: "m", summaryModel: "m",
            session: LLMStub.session(key: "screens", reply: LLMStub.chat(answer, extra: #","cost":0.012"#))
        )
        await live.start(MeetingSetup(
            space: model.activeSpace, title: "Release planning",
            settings: AppSettings(defaults: UserDefaults(suiteName: "screens-settings")!), assistant: assistant, transcriber: transcriber,
            findMemory: { _ in [MemoryPassage(id: "1", kind: .notes, title: "MEMORY.md, Releases", text: "The export button ships on Friday.", origin: "/notes")] }
        ))
        let id = try #require(live.meeting?.id)
        for segment in conversation(id) { transcriber.input.yield(.committed(segment: segment)) }
        transcriber.input.yield(.provisional(segment: line("Then let us also", track: "system-\(id)", at: 31_000, speaker: "Speaker", isProvisional: true)))
        audio.input.yield(.level(.microphone, AudioLevelMeter(linearLevel: 0.3)))
        audio.input.yield(.level(.systemAudio, AudioLevelMeter(linearLevel: 0.7)))
        #expect(await eventually { live.suggestion != nil && live.segments.count == 6 })
        try await draw("2-live", 1_160, 740) { LiveMeetingView() }

        audio.input.yield(.problem(.systemAudio, "Sidebrief can't hear the other people yet. Turn it on in System Settings, Privacy & Security, Screen & System Audio Recording, then reopen Sidebrief."))
        #expect(await eventually { live.problems[.systemAudio] != nil })
        try await draw("3-live-problem", 1_160, 740) { LiveMeetingView() }
        try await draw("4-floating-panel", 400, 420) { FloatingAssistantView() }
        await live.stop()

        model.reloadMeetings()
        model.selectedMeetingId = "past"
        try await draw("5-meetings", 1_160, 740) { MeetingsView() }
        try await draw("5b-transcript", 860, 620) {
            TranscriptList(
                segments: store.getTranscriptSegments(meetingId: "past"), size: 13.5,
                isFinding: .constant(true), onRename: { _ in }
            )
        }
        try await draw("6-memory", 860, 640) { MemoryView() }
        for kind in [MemorySourceKind.gitHub, .slack, .notes] {
            try await draw("6b-connect-\(kind.rawValue)", 480, 560) { ConnectionEditor(connection: .new(kind, spaceId: model.activeSpace.id)) }
        }
        try await draw("7-people", 860, 500) { PeopleView(voices: model.voices) }
        let priya = try #require(store.getSpeakerProfiles(spaceId: model.activeSpace.id).first { $0.name == "Priya" })
        try await draw("7b-person", 440, 460) { PersonEditor(voices: model.voices, person: priya) }
        let past = try #require(store.getMeeting(id: "past"))
        try await draw("5c-correct-line", 480, 260) {
            CorrectLineView(segment: store.getTranscriptSegments(meetingId: past.id)[1], speakers: ["Lena", "Priya", "You"]) { _, _ in }
        }
        try await draw("5d-edit-summary", 640, 620) { SummaryEditor(summary: store.getSummary(meetingId: past.id)!) { _ in } }
        try await draw("5e-ask-meetings", 560, 420) { AskMeetingsView(space: model.activeSpace) }
        try await draw("8a-settings-general", 620, 760) { GeneralSettings() }
        try await draw("8-settings-transcription", 620, 520) { TranscriptionSettings() }
        try await draw("9-settings-assistant", 620, 900) { AssistantSettings() }
        try await draw("9b-settings-profile", 620, 520) { ProfileSettings() }
        try await draw("10-settings-audio", 620, 760) { AudioSettings() }
        try await draw("11-settings-spaces", 620, 900) { SpaceSettings() }
        try await draw("12-first-run", 600, 580) { OnboardingView {} }
        model.section = .live
        live.clear()
        UserDefaults.standard.set(true, forKey: SettingsKey.hasCompletedOnboarding)
        try await draw("13-main-window", 1_160, 760) { MainView() }
        UserDefaults.standard.removeObject(forKey: SettingsKey.hasCompletedOnboarding)
    }

    private func render(_ view: AnyView, size: NSSize, look: NSAppearance.Name, to url: URL) async throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: look)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        window.layoutIfNeeded()
        // Lists and scroll views need a moment to lay out their rows.
        try await Task.sleep(for: .milliseconds(600))
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        try #require(image.representation(using: .png, properties: [:])).write(to: url)
        window.close()
    }

    private func conversation(_ id: String) -> [TranscriptSegment] {
        let system = "system-\(id)", mic = "mic-\(id)"
        var german = line("Können wir das auch auf Deutsch anbieten?", track: system, at: 14_000, speaker: "Lena")
        german.translation = "Can we also offer this in German?"
        return [
            line("Thanks for joining. Let's go through what is left for the release.", track: mic, at: 0, speaker: "You"),
            line("The Safari fix is merged. I still have to test the large files.", track: system, at: 6_000, speaker: "Priya"),
            german,
            line("Yes, the texts are already translated.", track: mic, at: 19_000, speaker: "You"),
            line("When does the export button ship?", track: system, at: 25_000, speaker: "Lena")
        ]
    }

    private func fill(_ model: AppModel) {
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        store.saveMeeting(Meeting(
            id: "past", spaceId: model.activeSpace.id, title: "Release planning", actualStartTime: start,
            actualEndTime: start.addingTimeInterval(1_860), state: .completed, estimatedCostUSD: 0.41
        ))
        store.saveMeeting(Meeting(
            id: "older", spaceId: model.activeSpace.id, title: "Interview with a customer", actualStartTime: start.addingTimeInterval(-90_000),
            actualEndTime: start.addingTimeInterval(-88_000), state: .completed
        ))
        store.saveTranscriptSegments(conversation("past").map { segment in
            var segment = segment
            segment.isProvisional = false
            return segment
        })
        store.saveSummary(MeetingSummary(
            meetingId: "past",
            overview: "The team agreed to ship the export button on Friday. The Safari fix is merged, and large files still have to be tested.",
            keyPoints: ["The Safari fix is merged", "German texts are ready"],
            decisions: [DecisionItem(title: "Ship on Friday", rationale: "All blockers are fixed.", evidenceQuote: "The Safari fix is merged", timestampOffsetMs: 6_000)],
            actionItems: [ActionItem(task: "Test the export with large files", assignee: "Priya", dueDate: "Thursday", status: "pending")],
            unresolvedQuestions: ["Who tells the customers?"],
            followUpEmailDraft: "Hi all,\n\nWe ship the export button on Friday. Priya tests large files on Thursday."
        ))
        model.save(MemoryFact(spaceId: model.activeSpace.id, key: "Tone", value: "Short answers, no jargon", isPinned: true))
        model.memory.save(MemoryConnection(kind: .notes, name: "Hermes memory", location: "/nowhere", spaceIds: [model.activeSpace.id]))
        store.saveSpeakerProfile(SpeakerProfile(spaceId: model.activeSpace.id, name: "Priya", roleOrTitle: "Engineer"))
        store.saveSpeakerProfile(SpeakerProfile(spaceId: model.activeSpace.id, name: "Lena", roleOrTitle: "Product", organization: "Example GmbH"))
        model.reloadMeetings()
    }
}
