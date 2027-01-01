import AppKit
import Carbon
import Foundation
import SQLite3
import Testing
@testable import SidebriefCore

@Suite("Settings that limit what the app does")
@MainActor
struct ControlTests {
    private let store = LocalDatabaseStore(
        databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("control-\(UUID().uuidString).sqlite")
    )
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "control-\(UUID().uuidString)")! }

    @Test("Suggestions come every ten seconds until the user asks for none")
    func suggestionInterval() {
        let defaults = defaults()
        #expect(AppSettings(defaults: defaults).suggestionInterval == 10)
        defaults.set(0.0, forKey: SettingsKey.suggestionInterval)
        #expect(AppSettings(defaults: defaults).suggestionInterval == 0)
        defaults.set(2.0, forKey: SettingsKey.suggestionInterval)
        #expect(AppSettings(defaults: defaults).suggestionInterval == 10)
    }

    @Test("Nothing is suggested by itself when the user wants to ask, has paused, or reached the limit", arguments: ["ask", "paused", "limit"])
    func onlyWhenAsked(reason: String) async {
        let searches = Searches()
        let key = "control-\(reason)"
        let coordinator = AssistanceCoordinator(
            meetingId: "m",
            assistant: MeetingAssistant(
                provider: .openrouter, apiKey: key, liveModel: "m", summaryModel: "m",
                session: LLMStub.session(key: key, reply: LLMStub.chat("{}"))
            ),
            questionPause: .milliseconds(1),
            findMemory: { _ in await searches.add(); return [] }
        )
        switch reason {
        case "ask": coordinator.evaluationCadenceSeconds = 0
        case "paused": coordinator.isPaused = true
        default: coordinator.isOverLimit = true
        }
        coordinator.handleProvisionalSegment(line("When does the export button ship", track: "system-m", at: 0, isProvisional: true))
        coordinator.handleCommittedSegment(line("When does the export button ship?", track: "system-m", at: 0))
        coordinator.handleCommittedSegment(line("We decided to go with the second plan.", track: "system-m", at: 2_000))
        coordinator.checkPeriodicCadence()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await searches.count == 0)

        coordinator.requestImmediateHelp()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await searches.count == 1)
    }

    private actor Searches {
        var count = 0
        func add() { count += 1 }
    }

    @Test("The limit stops translation and says so, and the transcript goes on")
    func spendingLimit() async throws {
        let defaults = defaults()
        defaults.set(5.0, forKey: SettingsKey.monthlyLimit)
        defaults.set(true, forKey: SettingsKey.isTranslating)
        let transcriber = LateTranscriber()
        let live = LiveMeeting(audio: FakeAudio(), store: store)
        await live.start(MeetingSetup(
            space: ContextSpace(id: "space-test", name: "Test"), settings: AppSettings(defaults: defaults),
            assistant: MeetingAssistant(provider: .openrouter, apiKey: "", liveModel: "m", summaryModel: "m"),
            transcriber: transcriber, spentThisMonth: 5
        ))
        #expect(live.isOverLimit)
        #expect(live.problems[.spending]?.contains("reached") == true)
        let id = try #require(live.meeting?.id)
        transcriber.input.yield(.committed(segment: line("Guten Tag zusammen", track: "system-\(id)", at: 0)))
        #expect(await eventually { live.segments.count == 1 })
        #expect(live.problems[.translation] == nil)

        defaults.set(50.0, forKey: SettingsKey.monthlyLimit)
        live.apply(settings: AppSettings(defaults: defaults), assistant: MeetingAssistant(provider: .openrouter, apiKey: "", liveModel: "m", summaryModel: "m"))
        #expect(!live.isOverLimit && live.problems[.spending] == nil)
        await live.stop()
    }

    @Test("Spending is counted by month and survives deleting the meeting")
    func countsSpending() {
        let december = Date(timeIntervalSince1970: 1_797_000_000), november = december.addingTimeInterval(-40 * 86_400)
        store.addSpending(1.25, at: december)
        store.addSpending(0.5, at: december)
        store.addSpending(9, at: november)
        #expect(store.spending(inMonthOf: december) == 1.75)

        store.saveMeeting(Meeting(id: "paid", spaceId: "space-work", title: "Paid", state: .completed))
        store.addCost(LLMUsage(promptTokens: 10, completionTokens: 5, costUSD: 0.2), toMeeting: "paid")
        #expect(store.getMeeting(id: "paid")?.estimatedCostUSD == 0.2)
        store.deleteMeeting(id: "paid", spaceId: "space-work")
        #expect(store.spending() >= 0.2)
    }

    @Test("Only recordings older than their space keeps them expire, and none by default")
    func expiredRecordings() {
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        func meeting(_ id: String, _ space: String, daysAgo: Double, _ state: MeetingState = .completed) -> Meeting {
            Meeting(id: id, spaceId: space, title: id, actualEndTime: now.addingTimeInterval(-daysAgo * 86_400), state: state)
        }
        let meetings = [
            meeting("old", "short", daysAgo: 31), meeting("new", "short", daysAgo: 29), meeting("running", "short", daysAgo: 31, .recording),
            meeting("silent", "short", daysAgo: 31), meeting("kept", "forever", daysAgo: 900), meeting("orphan", "deleted", daysAgo: 900)
        ]
        let expired = MeetingRecording.expired(
            meetings, spaces: [ContextSpace(id: "short", name: "Short", retentionDays: 30), ContextSpace(id: "forever", name: "Forever")],
            withAudio: ["old", "new", "running", "kept", "orphan"], now: now
        )
        #expect(expired.map(\.id) == ["old"])
    }

    @Test("The 365 days that earlier versions saved without asking delete nothing")
    func forgetsHiddenRetention() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-\(UUID().uuidString).sqlite")
        var db: OpaquePointer?
        do {
            let old = LocalDatabaseStore(databaseURL: url)
            old.saveContextSpace(ContextSpace(id: "space-old", name: "Old", retentionDays: 365))
        }
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        sqlite3_exec(db, "PRAGMA user_version = 0;", nil, nil, nil)
        sqlite3_close(db)

        let updated = LocalDatabaseStore(databaseURL: url)
        #expect(updated.getContextSpace(id: "space-old")?.retentionDays == 0)
        updated.saveContextSpace(ContextSpace(id: "space-old", name: "Old", retentionDays: 365))
        #expect(LocalDatabaseStore(databaseURL: url).getContextSpace(id: "space-old")?.retentionDays == 365)
    }

    @Test("Deleting a recording keeps the transcript")
    func keepsTranscript() {
        store.saveTranscriptSegments([line("Still here", track: "system-keep", at: 0)])
        store.saveAudioChunk(AudioChunk(
            trackId: "system-keep", meetingId: "keep", sequenceNumber: 0, streamEpoch: 0, startOffsetMs: 0, endOffsetMs: 2_000,
            sampleCount: 96_000, byteCount: 192_072, checksumSha256: "", encryptionNonceHex: "", localEncryptedFilePath: "/nowhere"
        ))
        #expect(store.recordingSizes() == ["keep": 192_072])
        store.deleteAudioChunks(meetingId: "keep")
        #expect(store.recordingSizes().isEmpty)
        #expect(store.getTranscriptSegments(meetingId: "keep").count == 1)
    }

    @Test("A shortcut needs a modifier, has a readable name and is remembered")
    func shortcuts() {
        #expect(KeyShortcut.standard.name == "Control-Option-Space")
        #expect(KeyShortcut(keyCode: UInt16(kVK_ANSI_K), flags: [], characters: "k") == nil)
        #expect(KeyShortcut(keyCode: UInt16(kVK_ANSI_K), flags: .shift, characters: "k") == nil)
        let chosen = KeyShortcut(keyCode: UInt16(kVK_ANSI_K), flags: [.command, .shift], characters: "k")
        #expect(chosen?.name == "Shift-Command-K")

        let defaults = defaults()
        GlobalHotKey(defaults: defaults).change(to: chosen!)
        #expect(GlobalHotKey(defaults: defaults).shortcut == chosen)
    }

    @Test("A new version on GitHub is offered, and only an address on GitHub is opened")
    func findsRelease() throws {
        func release(_ url: String) throws -> PublishedRelease {
            try JSONDecoder().decode(PublishedRelease.self, from: Data("""
            {"tag_name":"v1.2.0","html_url":"https://github.com/KevinOBytes/sidebrief/releases/tag/v1.2.0","body":null,"extra":1,
             "assets":[{"name":"notes.txt","browser_download_url":"https://github.com/x"},{"name":"Sidebrief.dmg","browser_download_url":"\(url)"}]}
            """.utf8))
        }
        let good = try release("https://github.com/KevinOBytes/sidebrief/releases/download/v1.2.0/Sidebrief.dmg")
        #expect(good.version == "1.2.0")
        #expect(good.download?.lastPathComponent == "Sidebrief.dmg")
        #expect(try release("https://example.com/Sidebrief.dmg").download?.lastPathComponent == "v1.2.0")
    }
}
