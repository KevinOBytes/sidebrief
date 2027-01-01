import Foundation
import Testing
@testable import SidebriefCore

@Suite("Copy to the user's server")
@MainActor
struct SyncTests {
    /// Stands in for the server: records each request and answers with the given status code.
    final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [URLRequest] = []
        private let answer: @Sendable ([String: Any]) -> Int

        init(answer: @escaping @Sendable ([String: Any]) -> Int = { _ in 200 }) { self.answer = answer }

        var requests: [URLRequest] { lock.withLock { stored } }
        var bodies: [[String: Any]] { requests.map(Self.body) }

        static func body(_ request: URLRequest) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
        }

        func receive(_ request: URLRequest) -> (Data, URLResponse) {
            lock.withLock { stored.append(request) }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: answer(Self.body(request)), httpVersion: nil, headerFields: nil
            )!
            return (Data("{}".utf8), response)
        }
    }

    private let store = LocalDatabaseStore(
        databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
    )

    private func engine(_ server: Server, address: String? = "https://example.test", token: String = "secret") -> SyncEngine {
        SyncEngine(
            store: store,
            backendURL: { address.flatMap(URL.init(string:)) },
            token: { token },
            send: { server.receive($0) }
        )
    }

    private func saveMeeting(_ id: String = "m1", state: MeetingState = .completed) {
        store.saveMeeting(Meeting(id: id, spaceId: "space-work", title: "Plan", state: state))
    }

    private func line(_ id: String, track: String, provisional: Bool = false) -> TranscriptSegment {
        TranscriptSegment(
            id: id, meetingId: "m1", trackId: track, speakerLabel: "You", text: "Hello",
            translation: "Hallo", startOffsetMs: 0, endOffsetMs: 900, isProvisional: provisional
        )
    }

    @Test("A finished meeting goes out whole, with the token, and leaves the outbox")
    func sendsMeeting() async throws {
        saveMeeting()
        store.saveTranscriptSegments([
            line("s1", track: "mic-1"), line("s2", track: "system-1"), line("s3", track: "mic-1", provisional: true)
        ])
        store.saveSummary(MeetingSummary(id: "sum", meetingId: "m1", overview: "We agreed."))
        #expect(store.getPendingOutboxEntries().count == 1)

        let server = Server()
        let engine = engine(server)
        await engine.sync()

        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.url?.path == "/api/v1/sync")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        let meeting = try #require((server.bodies[0]["meetings"] as? [[String: Any]])?.first)
        let tracks = try #require(meeting["tracks"] as? [[String: String]])
        let lines = try #require(meeting["segments"] as? [[String: Any]])
        #expect(tracks.map { $0["sourceType"] } == ["microphone", "systemAudio"])
        #expect(lines.map { $0["id"] as? String } == ["s1", "s2"])
        #expect(lines.first?["translation"] as? String == "Hallo")
        #expect((meeting["summary"] as? [String: Any])?["overview"] as? String == "We agreed.")
        #expect(store.getPendingOutboxEntries().isEmpty)
        guard case .synced = engine.status else {
            Issue.record("Expected a finished copy, got \(engine.status)")
            return
        }
    }

    @Test("A meeting that is still running stays on this Mac")
    func skipsRunningMeeting() async {
        saveMeeting(state: .recording)
        store.saveTranscriptSegments([line("s1", track: "mic-1")])
        #expect(store.getPendingOutboxEntries().isEmpty)
        saveMeeting()
        #expect(store.getPendingOutboxEntries().map(\.entityId) == ["m1"])
    }

    @Test("Nothing is sent without an address or a token")
    func needsServer() async {
        saveMeeting()
        let server = Server()
        await engine(server, address: nil).sync()
        let withoutToken = engine(server, token: "")
        await withoutToken.sync()
        #expect(server.requests.isEmpty)
        #expect(withoutToken.status == .waiting(items: 1, reason: "Add the server's access token."))
        #expect(store.getPendingOutboxEntries().count == 1)
    }

    @Test("A failed copy is kept and sent again", arguments: [401, 500, 503])
    func retries(code: Int) async {
        saveMeeting()
        let failing = engine(Server { _ in code })
        await failing.sync()
        guard case .waiting(1, _) = failing.status else {
            Issue.record("Expected one waiting item, got \(failing.status)")
            return
        }
        #expect(store.getPendingOutboxEntries().count == 1)
        await engine(Server()).sync()
        #expect(store.getPendingOutboxEntries().isEmpty)
    }

    @Test("One refused fact doesn't hold back the others")
    func isolatesRefusedItem() async {
        for id in ["good", "bad", "fine"] {
            store.saveMemoryFact(MemoryFact(id: id, spaceId: "space-work", key: id, value: "v"))
        }
        let server = Server { body in
            let facts = body["facts"] as? [[String: Any]] ?? []
            return facts.contains { $0["id"] as? String == "bad" } ? 400 : 200
        }
        let engine = engine(server)
        await engine.sync()
        #expect(store.getPendingOutboxEntries().map(\.entityId) == ["bad"])
        #expect(engine.status == .waiting(items: 1, reason: "The server refused an item."))
    }

    @Test("A deleted meeting is sent as a deletion and never as content")
    func sendsDeletion() async throws {
        saveMeeting()
        store.deleteMeeting(id: "m1", spaceId: "space-work")
        #expect(store.getPendingOutboxEntries().map(\.kind) == [.deletedMeeting])
        let server = Server()
        await engine(server).sync()
        let body = try #require(server.bodies.first)
        #expect(body["tombstones"] as? [[String: String]] == [["id": "m1", "type": "meeting"]])
        #expect((body["meetings"] as? [Any])?.isEmpty == true)
    }

    @Test("An edit made while its older copy is being sent is not lost")
    func keepsNewerEdit() async {
        saveMeeting()
        let sent = store.getPendingOutboxEntries()
        store.saveMeeting(Meeting(id: "m1", spaceId: "space-work", title: "New title", state: .completed))
        store.markOutboxSuccess(ids: sent.map(\.id))
        #expect(store.getPendingOutboxEntries().count == 1)
    }
}
