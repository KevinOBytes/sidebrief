import Combine
import Foundation
import Synchronization
import Testing
@testable import SidebriefCore

/// Audio the test controls instead of a microphone.
final class FakeAudio: MeetingAudio, @unchecked Sendable {
    let events: AsyncStream<CaptureEvent>
    let input: AsyncStream<CaptureEvent>.Continuation
    private let lock = NSLock()
    private var onAudio: (@Sendable (CapturedAudio) -> Void)?
    private(set) var tracks: [AudioTrack] = []
    private(set) var isStopped = false
    var startError: (any Error)?

    init() { (events, input) = AsyncStream.makeStream(of: CaptureEvent.self) }

    func start(meetingId: String, onAudio: @escaping @Sendable (CapturedAudio) -> Void) async throws -> [AudioTrack] {
        if let startError { throw startError }
        return lock.withLock {
            self.onAudio = onAudio
            tracks = [
                AudioTrack(id: "mic-\(meetingId)", meetingId: meetingId, sourceType: .microphone, deviceName: "Mic"),
                AudioTrack(id: "system-\(meetingId)", meetingId: meetingId, sourceType: .systemAudio, deviceName: "Mac")
            ]
            return tracks
        }
    }

    func setPaused(_ isPaused: Bool) {}
    func stop() async { lock.withLock { isStopped = true } }
}

/// Says one more sentence when a track ends, as real services do.
final class LateTranscriber: TranscriptionServiceProtocol, @unchecked Sendable {
    let eventStream: AsyncStream<TranscriptionEvent>
    let input: AsyncStream<TranscriptionEvent>.Continuation
    /// The tracks whose start is already in the stream.
    let started = Mutex<Set<String>>([])
    init() { (eventStream, input) = AsyncStream.makeStream(of: TranscriptionEvent.self) }
    func startSession(meetingId: String, track: AudioTrack) async throws {
        input.yield(.started(trackId: track.id))
        started.withLock { _ = $0.insert(track.id) }
    }
    func sendAudioChunk(trackId: String, pcmData: Data, sampleCount: Int, offsetMs: Int64) async throws {}
    func endSession(trackId: String) async throws {
        try await Task.sleep(for: .milliseconds(80))
        if trackId.hasPrefix("system-") { input.yield(.committed(segment: line("Last words", track: trackId, at: 9_000))) }
        input.yield(.closed(trackId: trackId))
    }
}

func line(_ text: String, track: String, at start: Int64, id: String = UUID().uuidString, speaker: String = "Speaker 1", isProvisional: Bool = false) -> TranscriptSegment {
    TranscriptSegment(
        id: id, meetingId: String(track.split(separator: "-", maxSplits: 1).last ?? ""), trackId: track, speakerLabel: speaker,
        text: text, startOffsetMs: start, endOffsetMs: start + 900, isProvisional: isProvisional
    )
}

@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<300 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@Suite("Live meeting")
@MainActor
struct LiveMeetingTests {
    private let store = LocalDatabaseStore(
        databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).sqlite")
    )
    private let settings = AppSettings(defaults: UserDefaults(suiteName: "live-tests-\(UUID().uuidString)")!)

    private func setup(
        _ transcriber: any TranscriptionServiceProtocol, key: String = "", reply: LLMStub.Reply = .init(body: "{}")
    ) -> MeetingSetup {
        MeetingSetup(
            space: ContextSpace(id: "space-test", name: "Test"),
            title: "Planning",
            settings: settings,
            assistant: MeetingAssistant(
                provider: .openrouter, apiKey: key, liveModel: "m", summaryModel: "m",
                session: LLMStub.session(key: key, reply: reply)
            ),
            transcriber: transcriber
        )
    }

    @Test("Stopping waits for the last words and saves everything")
    func stopKeepsEverything() async throws {
        let audio = FakeAudio()
        let live = LiveMeeting(audio: audio, store: store)
        await live.start(setup(LateTranscriber()))
        #expect(live.phase == .recording)
        let id = try #require(live.meeting?.id)
        // Saved from the first second, so a crash can't lose it.
        #expect(store.getMeeting(id: id)?.state == .recording)

        await live.stop()
        #expect(audio.isStopped)
        #expect(live.phase == .idle)
        #expect(live.segments.map(\.text) == ["Last words"])
        #expect(store.getTranscriptSegments(meetingId: id).map(\.text) == ["Last words"])
        #expect(store.getMeeting(id: id)?.state == .completed)
        #expect(store.getMeeting(id: id)?.title == "Planning")
    }

    @Test("A start that fails says why and leaves no meeting behind")
    func startFailure() async {
        let audio = FakeAudio()
        audio.startError = CaptureError.nothingToRecord(["No microphone was found."])
        let live = LiveMeeting(audio: audio, store: store)
        await live.start(setup(LateTranscriber()))
        #expect(live.phase == .idle)
        #expect(live.meeting == nil)
        #expect(live.startError?.contains("No microphone") == true)
        #expect(store.getMeetings().isEmpty)
    }

    @Test("A problem with one source is shown until it is over, and recording goes on")
    func showsProblems() async {
        let audio = FakeAudio()
        let live = LiveMeeting(audio: audio, store: store)
        await live.start(setup(LateTranscriber()))
        audio.input.yield(.problem(.systemAudio, "The Mac's audio stopped."))
        #expect(await eventually { live.problems[.systemAudio] != nil })
        #expect(live.phase == .recording)
        audio.input.yield(.problem(.systemAudio, nil))
        #expect(await eventually { live.problems[.systemAudio] == nil })
        await live.stop()
    }

    @Test("Sound levels and the clock don't redraw the meeting")
    func metersAreApart() async {
        let audio = FakeAudio()
        let live = LiveMeeting(audio: audio, store: store)
        await live.start(setup(LateTranscriber()))
        #expect(await eventually { live.elapsed >= 1 })
        var redraws = 0
        let watch = live.objectWillChange.sink { redraws += 1 }
        for step in 1...20 { audio.input.yield(.level(.microphone, AudioLevelMeter(linearLevel: Float(step) / 20))) }
        #expect(await eventually { live.meters.levels[.microphone]?.linearLevel == 1 && live.elapsed >= 2 })
        #expect(redraws == 0)
        watch.cancel()
        await live.stop()
        #expect(live.meters.levels.isEmpty)
    }

    @Test("Without an API key the meeting is still written down, and the reason is shown")
    func worksWithoutKey() async throws {
        let transcriber = LateTranscriber()
        let live = LiveMeeting(audio: FakeAudio(), store: store)
        await live.start(setup(transcriber))
        let id = try #require(live.meeting?.id)
        transcriber.input.yield(.committed(segment: line("What is the plan?", track: "system-\(id)", at: 100)))
        #expect(await eventually { live.problems[.suggestions]?.contains("API key") == true })
        #expect(live.suggestion == nil)
        #expect(live.segments.count == 1)
        await live.stop()
    }

    @Test("A question gets a suggestion, and a pinned one stays")
    func suggests() async throws {
        let answer = #"{"topic":"Plan","response":{"label":"Answer","text":"We start Monday.","reason":null},"alternatives":[],"evidence":[],"uncertainty":null,"followUps":[]}"#
        let transcriber = LateTranscriber()
        let live = LiveMeeting(audio: FakeAudio(), store: store)
        await live.start(setup(transcriber, key: "live-suggest", reply: LLMStub.chat(answer, extra: #","cost":0.01"#)))
        let id = try #require(live.meeting?.id)
        transcriber.input.yield(.committed(segment: line("What is the plan?", track: "system-\(id)", at: 100)))
        #expect(await eventually { live.suggestion != nil })
        let first = try #require(live.suggestion)
        #expect(first.primaryResponse.text == "We start Monday.")
        #expect(live.usage.estimatedCostUSD >= 0.01)
        #expect(store.getSuggestions(meetingId: id).map(\.id) == [first.id])

        live.pin(first)
        live.requestHelp()
        #expect(await eventually { live.suggestion?.id != first.id })
        #expect(live.pinnedSuggestion?.id == first.id)
        await live.stop()
    }

    @Test("Speaker names reach the screen, the database and the user's own names")
    func namesSpeakers() async throws {
        let transcriber = LateTranscriber()
        let live = LiveMeeting(audio: FakeAudio(), store: store)
        await live.start(setup(transcriber))
        let id = try #require(live.meeting?.id)
        let track = "system-\(id)"
        transcriber.input.yield(.committed(segment: line("Is it done? Almost.", track: track, at: 100, id: "one", speaker: "Others")))
        transcriber.input.yield(.relabeled(segmentId: "one", segments: [
            line("Is it done?", track: track, at: 100, id: "one"), line("Almost.", track: track, at: 900, id: "two", speaker: "Speaker 2")
        ]))
        #expect(await eventually { live.segments.count == 2 })
        live.renameSpeaker("Speaker 2", to: "Dana")
        transcriber.input.yield(.speakersMerged(from: "Speaker 1", into: "Speaker 2"))
        #expect(await eventually { live.segments.map(\.speakerLabel) == ["Dana", "Dana"] })
        #expect(store.getTranscriptSegments(meetingId: id).map(\.speakerLabel) == ["Dana", "Dana"])
        await live.stop()
    }

    @Test("What the microphone hears from the loudspeakers isn't the user's own line")
    func leavesOutEchoes() async throws {
        let transcriber = LateTranscriber()
        let live = LiveMeeting(audio: FakeAudio(), store: store)
        await live.start(setup(transcriber))
        let id = try #require(live.meeting?.id)
        let mic = "mic-\(id)", system = "system-\(id)"
        // Once the echo is finished first, and once the original is.
        transcriber.input.yield(.committed(segment: line("we could ship the button on Friday", track: mic, at: 1_100, speaker: "You")))
        transcriber.input.yield(.committed(segment: line("We could ship the button on Friday.", track: system, at: 1_000)))
        transcriber.input.yield(.committed(segment: line("And the search page in March", track: system, at: 5_000)))
        transcriber.input.yield(.committed(segment: line("and the search page in march", track: mic, at: 5_100, speaker: "You")))
        transcriber.input.yield(.committed(segment: line("I would rather wait for the tests", track: mic, at: 9_000, speaker: "You")))
        #expect(await eventually { live.segments.last?.text == "I would rather wait for the tests" })
        #expect(live.segments.map(\.speakerLabel) == ["Speaker 1", "Speaker 1", "You"])
        #expect(store.getTranscriptSegments(meetingId: id).count == 3)
        #expect(live.problems[.echo] != nil)
        await live.stop()
        #expect(live.problems[.echo] == nil)
    }

    @Test("Each side of the call shows its own transcription problem")
    func separatesProblems() async throws {
        let transcriber = LateTranscriber()
        let live = LiveMeeting(audio: FakeAudio(), store: store)
        await live.start(setup(transcriber))
        let id = try #require(live.meeting?.id)
        // The tracks start in the background, and a start ends the problem that came before it.
        #expect(await eventually { transcriber.started.withLock { $0.count } == 2 })
        transcriber.input.yield(.error(trackId: "system-\(id)", message: "Lost."))
        #expect(await eventually { live.problems[.transcription]?.contains("other people") == true })
        transcriber.input.yield(.started(trackId: "mic-\(id)"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(live.problems[.transcription] != nil)
        transcriber.input.yield(.started(trackId: "system-\(id)"))
        #expect(await eventually { live.problems[.transcription] == nil })
        await live.stop()
    }

    @Test("Questions can be asked during and after the meeting, and failures are shown")
    func answersQuestions() async {
        let live = LiveMeeting(audio: FakeAudio(), store: store)
        await live.start(setup(LateTranscriber(), key: "live-ask", reply: LLMStub.chat("On Friday.")))
        live.ask("When?")
        #expect(await eventually { live.chat.count == 2 && !live.isAnswering })
        #expect(live.chat.last?.text == "On Friday.")
        #expect(live.partialAnswer == nil)
        // Kept with the meeting, and gone with it.
        let id = live.meeting?.id ?? ""
        #expect(store.getChat(meetingId: id).map(\.text) == ["When?", "On Friday."])
        await live.stop()
        _ = LLMStub.session(key: "live-ask", reply: .init(status: 402, body: "{}"))
        live.ask("And now?")
        #expect(await eventually { live.chatError != nil })
        #expect(!live.isAnswering)
    }
}

@Suite("Transcript")
struct TranscriptAssemblerTests {
    @Test("Each side keeps its own unfinished line, and finished lines stand in the order they were said")
    func ordersLines() {
        var transcript = TranscriptAssembler()
        _ = transcript.apply(line("Hel", track: "mic-1", at: 1_000, id: "a", isProvisional: true))
        _ = transcript.apply(line("Goo", track: "system-1", at: 500, id: "b", isProvisional: true))
        _ = transcript.apply(line("Hello", track: "mic-1", at: 1_000, id: "a", isProvisional: true))
        #expect(transcript.segments.map(\.text) == ["Goo", "Hello"])
        _ = transcript.apply(line("Hello there", track: "mic-1", at: 1_000, id: "a"))
        _ = transcript.apply(line("Good morning", track: "system-1", at: 500, id: "b"))
        #expect(transcript.segments.map(\.text) == ["Good morning", "Hello there"])
    }

    @Test("A name given to a speaker also applies to what they say next")
    func renames() {
        var transcript = TranscriptAssembler()
        _ = transcript.apply(line("One", track: "system-1", at: 0))
        transcript.rename("Speaker 1", to: "Dna")
        transcript.rename("Dna", to: "Dana")
        let next = transcript.apply(line("Two", track: "system-1", at: 1))
        #expect(next.speakerLabel == "Dana")
        #expect(transcript.segments.map(\.speakerLabel) == ["Dana", "Dana"])
    }

    @Test("Translations are saved with the transcript")
    func storesTranslation() {
        let store = LocalDatabaseStore(
            databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("translation-\(UUID().uuidString).sqlite")
        )
        var segment = line("Danke", track: "system-m", at: 0, id: "x")
        segment.translation = "Thank you"
        store.saveTranscriptSegments([segment])
        #expect(store.getTranscriptSegments(meetingId: "m").first?.translation == "Thank you")
    }
}

@Suite("Live translation")
@MainActor
struct LiveTranslatorTests {
    @Test("Lines are translated in batches, and a failure is tried again")
    func batchesAndRetries() async {
        actor Service {
            var sizes: [Int] = []
            func answer(_ lines: [TranscriptSegment]) throws -> Billed<[String: String]> {
                sizes.append(lines.count)
                if sizes.count == 1 { throw LLMError.rateLimited(.openrouter) }
                return Billed(
                    value: Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0.text.uppercased()) }),
                    usage: LLMUsage(promptTokens: 1, completionTokens: 1, costUSD: nil)
                )
            }
        }
        let service = Service()
        let translator = LiveTranslator(retryDelay: .milliseconds(5)) { lines, _ in try await service.answer(lines) }
        var translated: [String: String] = [:]
        var problems: [String?] = []
        translator.onTranslated = { translated.merge($0) { $1 } }
        translator.onProblem = { problems.append($0) }

        translator.setLanguage("en", backlog: (0..<10).map { line("line \($0)", track: "t", at: Int64($0), id: "\($0)") })
        #expect(await eventually { translated.count == 10 })
        #expect(await service.sizes == [8, 8, 2])
        #expect(problems.count == 2 && problems.last! == nil)
    }
}

@Suite("Meetings in other languages")
@MainActor
struct ForeignMeetingTests {
    @Test("A long sentence is translated while it is being said, and the finished line gets its own translation")
    func previews() async {
        actor Service {
            var requests = 0
            func answer(_ lines: [TranscriptSegment]) -> Billed<[String: String]> {
                requests += 1
                return Billed(
                    value: Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0.text.uppercased()) }),
                    usage: LLMUsage(promptTokens: 1, completionTokens: 1, costUSD: nil)
                )
            }
        }
        let service = Service()
        let translator = LiveTranslator(previewGap: .zero, preview: { lines, _ in await service.answer(lines) }, translate: { lines, _ in await service.answer(lines) })
        var previews: [String] = []
        translator.onPreview = { previews.append($1) }
        translator.setLanguage("en", backlog: [])
        func say(_ text: String) { translator.addUnfinished(line(text, track: "system-m", at: 0, id: "a", isProvisional: true)) }
        say("wir müssen das")
        say("wir müssen das am Freitag")
        #expect(await eventually { previews.count == 1 })
        say("wir müssen das am Freitag noch einmal")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await service.requests == 1)

        var transcript = TranscriptAssembler()
        _ = transcript.apply(line("wir müssen", track: "system-m", at: 0, id: "a", isProvisional: true))
        let isShown = transcript.setPreview("we must", for: "a")
        #expect(isShown)
        let next = transcript.apply(line("wir müssen das", track: "system-m", at: 0, id: "a", isProvisional: true))
        #expect(next.translation == "we must")
        let finished = transcript.apply(line("Wir müssen das klären.", track: "system-m", at: 0, id: "a"))
        #expect(finished.translation == nil)
        let isLate = transcript.setPreview("too late", for: "a")
        #expect(!isLate)
    }

    @Test("A question in another language also searches in the user's own")
    func searchesInOwnLanguage() async {
        actor Queries {
            var all: [String] = []
            func add(_ query: String) { all.append(query) }
        }
        let queries = Queries()
        let coordinator = AssistanceCoordinator(
            meetingId: "m",
            assistant: MeetingAssistant(
                provider: .openrouter, apiKey: "foreign", liveModel: "m", summaryModel: "m",
                session: LLMStub.session(key: "foreign", reply: LLMStub.chat(#"{"lines":[{"number":1,"translation":"When does the release ship?"}]}"#))
            ),
            findMemory: { await queries.add($0); return [] }
        )
        coordinator.ownLanguage = "en"
        coordinator.handleCommittedSegment(line("Wann wird die neue Version eigentlich veröffentlicht?", track: "system-m", at: 0))
        for _ in 0..<200 where await queries.all.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(await queries.all.first?.hasSuffix("When does the release ship?") == true)

        #expect(!AssistanceCoordinator.isForeign("When does the release ship to our customers?", to: "en"))
        #expect(!AssistanceCoordinator.isForeign("Ja, genau.", to: "en"))
    }
}

@Suite("Recordings")
struct RecordingTests {
    private func tone(seconds: Double, amplitude: Int16) -> Data {
        Data((0..<Int(48_000 * seconds)).flatMap { _ in withUnsafeBytes(of: amplitude.littleEndian) { Array($0) } })
    }

    private func sample(_ wav: Data, frame: Int, side: Int) -> Int16 {
        wav.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 44 + (frame * 2 + side) * 2, as: Int16.self) }
    }

    @Test("Both sides are exported on their own channel, and a pause stays a pause")
    func exportsAlignedStereo() async throws {
        let meetingId = "export-\(UUID().uuidString)"
        let mic = try EncryptedChunkWriter(meetingId: meetingId, trackId: MeetingRecording.trackId(for: .microphone))
        let system = try EncryptedChunkWriter(meetingId: meetingId, trackId: MeetingRecording.trackId(for: .systemAudio))
        var chunks = try await mic.append(tone(seconds: 1, amplitude: 1_000), startMs: 0)
        // Nothing for two seconds, then more. The first second has to be saved on its own.
        chunks += try await mic.append(tone(seconds: 1, amplitude: 2_000), startMs: 3_000)
        chunks += try await mic.flush()
        chunks += try await system.append(tone(seconds: 1, amplitude: 500), startMs: 1_000)
        chunks += try await system.flush()
        #expect(chunks.map(\.startOffsetMs) == [0, 3_000, 1_000])

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(meetingId).wav")
        defer {
            try? FileManager.default.removeItem(at: url)
            MeetingRecording.delete(meetingId: meetingId)
        }
        #expect(try MeetingRecording.export(chunks, to: url) == 0)
        let wav = try Data(contentsOf: url)
        let expectedBytes = 44 + 4 * 48_000 * 4
        #expect(wav.count == expectedBytes)
        #expect(sample(wav, frame: 24_000, side: 0) == 1_000)
        #expect(sample(wav, frame: 24_000, side: 1) == 0)
        #expect(sample(wav, frame: 72_000, side: 0) == 0)
        #expect(sample(wav, frame: 72_000, side: 1) == 500)
        #expect(sample(wav, frame: 168_000, side: 0) == 2_000)
    }

    @Test("Audio that couldn't be saved is saved when the disk works again")
    func keepsAudioAfterFailure() async throws {
        let meetingId = "failure-\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(meetingId)
        let writer = try EncryptedChunkWriter(meetingId: meetingId, trackId: "mic-1", journalDirectory: folder)
        try FileManager.default.removeItem(at: folder)
        await #expect(throws: (any Error).self) { try await writer.append(tone(seconds: 2, amplitude: 100)) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = try await writer.append(tone(seconds: 2, amplitude: 100))
        #expect(saved.map(\.sampleCount) == [4 * 48_000])
        #expect(saved.first?.startOffsetMs == 0)
        try? FileManager.default.removeItem(at: folder)
        AudioKeychainManager.shared.deleteKey(for: meetingId)
    }

    @Test("Deleting a recording removes its files and its key")
    func deletesEverything() async throws {
        let meetingId = "delete-\(UUID().uuidString)"
        let writer = try EncryptedChunkWriter(meetingId: meetingId, trackId: "mic-1")
        _ = try await writer.append(tone(seconds: 2, amplitude: 100))
        #expect(FileManager.default.fileExists(atPath: MeetingRecording.directory(for: meetingId).path))
        MeetingRecording.delete(meetingId: meetingId)
        #expect(!FileManager.default.fileExists(atPath: MeetingRecording.directory(for: meetingId).path))
        #expect(throws: AudioKeyError.self) { try AudioKeychainManager.shared.existingKey(for: meetingId) }
    }
}

@Suite("Settings")
@MainActor
struct SettingsTests {
    @Test("Settings fall back to working defaults")
    func defaults() {
        let defaults = UserDefaults(suiteName: "settings-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        #expect(settings.transcription == .appleSpeech)
        #expect(settings.liveModel == ModelCatalog.defaultModel(for: .openrouter))
        #expect(settings.translationLanguage == nil)
        #expect(settings.automaticModel == settings.liveModel)
        defaults.set("openai/gpt-6-luna", forKey: SettingsKey.automaticModel(.openrouter))
        #expect(AppSettings(defaults: defaults).automaticModel == "openai/gpt-6-luna")
        #expect(AppSettings(defaults: defaults).liveModel == ModelCatalog.defaultModel(for: .openrouter))
        defaults.set(true, forKey: SettingsKey.isTranslating)
        #expect(AppSettings(defaults: defaults).translationLanguage == "en")
    }

    @Test("Memory connections are kept, and only the chosen space can search them")
    func memoryConnections() async throws {
        let suite = "memory-\(UUID().uuidString)"
        let notes = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).md")
        try "# Release\nThe export button ships on Friday.".write(to: notes, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: notes) }

        let memory = MemorySettings(defaults: UserDefaults(suiteName: suite)!, honchoToken: { "" })
        memory.save(MemoryConnection(kind: .notes, name: "Notes", location: notes.path, spaceIds: ["work"]))
        await memory.reload().value
        let reopened = MemorySettings(defaults: UserDefaults(suiteName: suite)!, honchoToken: { "" })
        #expect(reopened.connections == memory.connections)

        let fact = MemoryFact(spaceId: "work", key: "Tone", value: "Keep answers short", isPinned: true)
        let found = await memory.finder(for: "work", facts: [fact])("When does the export button ship?")
        #expect(found.map(\.kind) == [.facts, .notes])

        let store = LocalDatabaseStore(
            databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).sqlite")
        )
        for (id, space) in [("a", "work"), ("b", "home")] {
            store.saveMeeting(Meeting(id: id, spaceId: space, title: "Budget \(space)", state: .completed))
            store.saveSummary(MeetingSummary(meetingId: id, overview: "The travel budget is frozen until June."))
        }
        let past = await memory.finder(for: "work", facts: []) { PastMeetings.passages(in: store, spaceId: "work") }("Is the travel budget frozen?")
        #expect(past.map(\.kind) == [.meetings])
        #expect(past.first?.title.hasPrefix("Budget work") == true)

        let other = await memory.finder(for: "home", facts: [])("When does the export button ship?")
        #expect(other.isEmpty)
    }
}
