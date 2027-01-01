import Foundation
import Testing
@testable import SidebriefCore

/// A service the test controls: it hands out scripted messages and records what was sent.
private final class ScriptedSocket: RealtimeSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var sentTexts: [String] = []
    private let messages: AsyncThrowingStream<String, any Error>
    private let input: AsyncThrowingStream<String, any Error>.Continuation
    private var iterator: AsyncThrowingStream<String, any Error>.AsyncIterator
    let refusedStatus: Int?
    /// What the service answers when it is asked for the final text.
    var finalText: String?

    init(refusedStatus: Int? = nil) {
        self.refusedStatus = refusedStatus
        (messages, input) = AsyncThrowingStream.makeStream(of: String.self)
        iterator = messages.makeAsyncIterator()
    }

    var sent: [String] { lock.withLock { sentTexts } }

    func say(_ type: String, _ text: String = "") {
        input.yield(#"{"message_type":"\#(type)","text":"\#(text)"}"#)
    }

    func sayRaw(_ json: String) { input.yield(json) }

    func fail(_ type: String) { input.yield(#"{"message_type":"\#(type)","error":"details"}"#) }
    func drop() { input.finish(throwing: URLError(.networkConnectionLost)) }

    func send(_ text: String) async throws {
        lock.withLock { sentTexts.append(text) }
        if text.contains(#""commit":true"#), let finalText { say("committed_transcript", finalText) }
    }

    func receive() async throws -> String {
        guard let text = try await iterator.next() else { throw URLError(.networkConnectionLost) }
        return text
    }

    func close() { input.finish() }
}

private final class Service: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [ScriptedSocket]
    private(set) var connections = 0

    init(_ sockets: [ScriptedSocket]) { waiting = sockets }

    func connect() -> any RealtimeSocket {
        lock.withLock {
            connections += 1
            return waiting.isEmpty ? ScriptedSocket() : waiting.removeFirst()
        }
    }
}

private actor Events {
    private(set) var all: [TranscriptionEvent] = []
    func add(_ event: TranscriptionEvent) { all.append(event) }

    var committed: [String] { all.compactMap { if case .committed(let segment) = $0 { segment.text } else { nil } } }
    var errors: [String] { all.compactMap { if case .error(_, let message) = $0 { message } else { nil } } }
    var relabeled: [[TranscriptSegment]] { all.compactMap { if case .relabeled(_, let lines) = $0 { lines } else { nil } } }
    var starts: Int { all.filter { if case .started = $0 { true } else { false } }.count }
}

private func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<300 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@Suite("ElevenLabs connection")
struct TranscriptionConnectionTests {
    private let track = AudioTrack(id: "system-1", meetingId: "m", sourceType: .systemAudio, deviceName: "Mac")

    /// A tenth of a second that is loud enough to count as speech.
    private let speech = Data((0..<4_800).flatMap { index -> [UInt8] in
        let sample = Int16(sin(Double(index) * 0.05) * 8_000)
        return withUnsafeBytes(of: sample.littleEndian) { Array($0) }
    })

    private func start(_ sockets: [ScriptedSocket]) async throws -> (ElevenLabsStreamingSTTAdapter, Events, Service) {
        let service = Service(sockets)
        let adapter = ElevenLabsStreamingSTTAdapter(
            apiKey: "key",
            timing: .init(finalText: .seconds(2), firstRetry: .milliseconds(5), longestRetry: .milliseconds(20)),
            connect: { _ in service.connect() }
        )
        let events = Events()
        let stream = adapter.eventStream
        Task { for await event in stream { await events.add(event) } }
        try await adapter.startSession(meetingId: "m", track: track)
        return (adapter, events, service)
    }

    private func speak(_ adapter: ElevenLabsStreamingSTTAdapter, at offsetMs: Int64) async throws {
        try await adapter.sendAudioChunk(trackId: track.id, pcmData: speech, sampleCount: 4_800, offsetMs: offsetMs)
    }

    @Test("Audio waits until the service says the session has started")
    func waitsForSession() async throws {
        let socket = ScriptedSocket()
        let (adapter, events, _) = try await start([socket])
        try await speak(adapter, at: 0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(socket.sent.isEmpty)
        #expect(await events.starts == 0)

        socket.say("session_started")
        #expect(await eventually { !socket.sent.isEmpty })
        #expect(await events.starts == 1)
        #expect(socket.sent[0].contains(speech.base64EncodedString()))
    }

    @Test("Stopping asks for the last words and waits for them")
    func keepsLastWords() async throws {
        let socket = ScriptedSocket()
        socket.finalText = "see you on Friday"
        let (adapter, events, _) = try await start([socket])
        socket.say("session_started")
        try await speak(adapter, at: 1_000)
        try await adapter.endSession(trackId: track.id)
        #expect(await eventually { await events.committed == ["see you on Friday"] })
        #expect(socket.sent.last?.contains(#""commit":true"#) == true)
    }

    @Test("A lost connection comes back, and neither audio nor visible words are lost")
    func reconnects() async throws {
        let first = ScriptedSocket(), second = ScriptedSocket()
        let (adapter, events, service) = try await start([first, second])
        first.say("session_started")
        try await speak(adapter, at: 0)
        first.say("partial_transcript", "we should")
        #expect(await eventually { await events.all.count >= 2 })
        first.drop()
        #expect(await eventually { service.connections == 2 })
        #expect(await events.committed == ["we should"])
        #expect(await events.errors.count == 1)

        try await speak(adapter, at: 3_000)
        #expect(second.sent.isEmpty)
        second.say("session_started")
        #expect(await eventually { !second.sent.isEmpty })
        #expect(await events.starts == 2)
    }

    @Test("A refused key stops the retries and says why", arguments: ["auth_error", "quota_exceeded", "unaccepted_terms"])
    func stopsForGood(type: String) async throws {
        let socket = ScriptedSocket()
        let (_, events, service) = try await start([socket])
        socket.fail(type)
        #expect(await eventually { await events.errors.count == 1 })
        try await Task.sleep(for: .milliseconds(60))
        #expect(service.connections == 1)
    }

    @Test("A key refused before the session opens is reported the same way")
    func refusedHandshake() async throws {
        let socket = ScriptedSocket(refusedStatus: 401)
        let (_, events, service) = try await start([socket])
        socket.drop()
        #expect(await eventually { await events.errors.contains { $0.contains("refused the API key") } })
        #expect(service.connections == 1)
    }

    @Test("Nobody gets a name while a sentence is unfinished, and repeated words stay")
    func keepsWhatWasSaid() async throws {
        let socket = ScriptedSocket()
        let (adapter, events, _) = try await start([socket])
        socket.say("session_started")
        try await speak(adapter, at: 0)
        socket.say("partial_transcript", "yes")
        socket.say("committed_transcript", "Yes.")
        socket.say("committed_transcript", "Yes, I agree.")
        #expect(await eventually { await events.committed == ["Yes.", "Yes, I agree."] })
        let labels = await events.all.compactMap { event -> String? in
            if case .provisional(let segment) = event { segment.speakerLabel } else { nil }
        }
        #expect(labels == ["Others"])
    }

    @Test("Words appear at once, and the names of the speakers follow")
    func labelsSpeakers() async throws {
        let socket = ScriptedSocket()
        let (adapter, events, _) = try await start([socket])
        socket.say("session_started")
        try await speak(adapter, at: 2_000)
        socket.sayRaw(#"{"message_type":"committed_transcript","segment_index":0,"text":"Is it done? Almost."}"#)
        #expect(await eventually { await events.committed == ["Is it done? Almost."] })
        socket.sayRaw("""
        {"message_type":"diarized_transcript","segment_index":0,"text":"Is it done? Almost.","words":[
        {"text":"Is","type":"word","start":1.0,"speaker_id":"speaker_4"},{"text":" ","type":"spacing"},
        {"text":"it","type":"word","start":1.2,"speaker_id":null},{"text":" ","type":"spacing"},
        {"text":"done?","type":"word","start":1.4,"speaker_id":"speaker_4"},{"text":" ","type":"spacing"},
        {"text":"Almost.","type":"word","start":2.0,"speaker_id":"speaker_0"}]}
        """)
        #expect(await eventually { await !events.relabeled.isEmpty })
        let lines = await events.relabeled[0]
        #expect(lines.map(\.text) == ["Is it done?", "Almost."])
        #expect(lines.map(\.speakerLabel) == ["Speaker 1", "Speaker 2"])
        #expect(lines[0].id != lines[1].id)
        #expect(lines[0].startOffsetMs <= lines[1].startOffsetMs)

        socket.sayRaw(#"{"message_type":"speakers_merged","from_speaker_id":"speaker_0","to_speaker_id":"speaker_4"}"#)
        #expect(await eventually {
            await events.all.contains { if case .speakersMerged(from: "Speaker 2", into: "Speaker 1") = $0 { true } else { false } }
        })
    }

    @Test("Speaker numbers go on after a new session, and joined speakers stay joined")
    func numbersSpeakers() {
        var numbers = SpeakerNumbers()
        #expect(numbers.label(for: "a") == "Speaker 1")
        #expect(numbers.label(for: "b") == "Speaker 2")
        #expect(numbers.merge("b", into: "a")?.into == "Speaker 1")
        #expect(numbers.label(for: "b") == "Speaker 1")
        #expect(numbers.merge("a", into: "c") == nil)
        #expect(numbers.label(for: "c") == "Speaker 1")
        numbers.startSession()
        #expect(numbers.label(for: "a") == "Speaker 3")
    }

    @Test("Only the other side of the call asks who is speaking")
    func asksForSpeakers() throws {
        let adapter = ElevenLabsStreamingSTTAdapter(apiKey: "k")
        let others = try #require(adapter.makeRequest(sampleRate: 48_000, labelsSpeakers: true).url?.absoluteString)
        #expect(others.contains("model_id=scribe_v3_live") && others.contains("diarize=true"))
        #expect(try !#require(adapter.makeRequest(sampleRate: 48_000).url?.absoluteString).contains("diarize"))
    }

    @Test("The check in Settings opens a live session, sends no audio and explains a refusal")
    func checksKey() async throws {
        func adapter(_ socket: ScriptedSocket) -> ElevenLabsStreamingSTTAdapter {
            ElevenLabsStreamingSTTAdapter(apiKey: "key", timing: .init(), connect: { _ in socket })
        }
        let good = ScriptedSocket()
        good.say("session_started")
        try await adapter(good).check()
        #expect(good.sent.isEmpty)

        let refused = ScriptedSocket(refusedStatus: 401)
        refused.drop()
        await #expect { try await adapter(refused).check() } throws: { $0.localizedDescription.contains("refused the API key") }

        let empty = ScriptedSocket()
        empty.fail("quota_exceeded")
        await #expect { try await adapter(empty).check() } throws: { $0.localizedDescription.contains("credit") }

        await #expect(throws: (any Error).self) { try await adapter(ScriptedSocket()).check(within: .milliseconds(20)) }
    }

    @Test("The request names the format, the language and the vocabulary")
    func request() throws {
        let adapter = ElevenLabsStreamingSTTAdapter(apiKey: "secret", languageCode: "de", vocabulary: ["Honcho", "Hermes"])
        let request = adapter.makeRequest(sampleRate: 48_000)
        let url = try #require(request.url)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.contains(URLQueryItem(name: "audio_format", value: "pcm_48000")))
        #expect(items.contains(URLQueryItem(name: "language_code", value: "de")))
        #expect(items.filter { $0.name == "keyterms" }.compactMap(\.value) == ["Honcho", "Hermes"])
        #expect(request.value(forHTTPHeaderField: "xi-api-key") == "secret")
        #expect(ElevenLabsStreamingSTTAdapter.accepted(Array(repeating: String(repeating: "a", count: 300), count: 9)).count == 3)
    }
}
