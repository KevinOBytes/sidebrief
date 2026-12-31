import Testing
import Foundation
@testable import SidebriefCore

@Suite("Memory Source Tests")
struct MemorySourceTests {
    private let file = URL(fileURLWithPath: "/tmp/example/MEMORY.md")

    @MainActor
    private func withFolder(_ body: @MainActor (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    private func passage(_ id: String, _ text: String) -> MemoryPassage {
        MemoryPassage(id: id, kind: .notes, title: "", text: text, origin: "")
    }

    @Test("Headings and Hermes separators split notes into titled passages")
    func splitsNotes() {
        let text = "Intro\n# Deploy\nUse staging first\n```\n# not a heading\n```\n§\nSecond entry"
        let passages = NotesMemorySource.passages(in: text, file: file, date: nil)

        #expect(passages.map(\.title) == ["MEMORY.md", "MEMORY.md, Deploy", "MEMORY.md, Deploy"])
        #expect(passages[1].text.contains("# not a heading"))
        #expect(passages[2].text == "Second entry")
    }

    @Test("Agent files are found in every project, and other files and packages are left alone")
    func findsAgentFiles() async throws {
        try await withFolder { folder in
            for (path, text) in [
                ("app/AGENTS.md", "Falcon uses Swift"), ("app/README.md", "Falcon readme"), ("web/docs/SOULS.md", "Falcon speaks plainly"),
                ("web/node_modules/pkg/CLAUDE.md", "Falcon of somebody else"), (".hidden/MEMORY.md", "Falcon hidden")
            ] {
                let file = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: file)
            }
            let source = NotesMemorySource(location: folder, includesSubfolders: true, names: NotesMemorySource.agentFileNames)
            let passages = try source.files().flatMap(source.passages)
            #expect(passages.map(\.title) == ["AGENTS.md in app", "SOULS.md in docs"])
            #expect(try NotesMemorySource(location: folder).files().isEmpty)
        }
    }

    @Test("Sources in their usual places are offered, and Claude's notes apart from its sessions")
    @MainActor
    func offersSources() async throws {
        try await withFolder { home in
            let memory = home.appendingPathComponent(".claude/projects/-Users-me-Projects-app/memory/MEMORY.md")
            for file in [memory, home.appendingPathComponent(".codex/AGENTS.md"), home.appendingPathComponent("Projects/app/AGENTS.md")] {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("Falcon launches in March".utf8).write(to: file)
            }
            let settings = MemorySettings(
                defaults: UserDefaults(suiteName: "offers-\(UUID().uuidString)")!, honchoToken: { "" }, detect: { MemoryConnection.detected(home: home) }
            )
            #expect(settings.suggestions().map(\.name) == ["Claude sessions", "Claude memory files", "Codex AGENTS.md", "Agent files in Projects"])

            var notes = settings.suggestions()[1]
            notes.spaceIds = ["work"]
            settings.save(notes)
            await settings.reload().value
            #expect(settings.suggestions().map(\.name) == ["Claude sessions", "Codex AGENTS.md", "Agent files in Projects"])
            let found = await settings.finder(for: "work", facts: [])("When does Falcon launch? It launches soon.")
            #expect(found.map(\.title) == ["MEMORY.md in app"])
        }
    }

    @Test("Connections saved by earlier versions still open")
    func opensOldConnections() throws {
        let old = #"{"id":"a","kind":"notes","name":"Notes","location":"/notes","spaceIds":["work"],"honchoWorkspace":"","honchoPeer":""}"#
        #expect(try JSONDecoder().decode(MemoryConnection.self, from: Data(old.utf8)).includesSubfolders == nil)
    }

    @Test("A Honcho server is recognized, and nothing else on its port")
    func recognizesHoncho() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HonchoStub.self]
        let session = URLSession(configuration: configuration)
        #expect(await HonchoClient.workspaces(at: "http://127.0.0.1:8000", token: "good", session: session) == ["hermes"])
        #expect(await HonchoClient.workspaces(at: "http://127.0.0.1:8000", token: "bad", session: session) == [])
        #expect(await HonchoClient.workspaces(at: "http://127.0.0.1:9000", token: "good", session: session) == nil)
    }

    @Test("Long text is split without losing any of it")
    func splitsLongText() {
        let pieces = PassageText.split(String(repeating: "a", count: 25), limit: 10)
        #expect(pieces.map(\.count) == [10, 10, 5])
    }

    @Test("Claude sessions keep the conversation and drop tool output, sub-agents and broken lines")
    func readsClaudeSessions() {
        let lines = """
        {"type":"user","cwd":"/work/app","uuid":"1","timestamp":"2026-12-01T10:00:00.000Z","message":{"role":"user","content":"Please move the database to Neon"}}
        {"type":"assistant","cwd":"/work/app","uuid":"2","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"The database now runs on Neon."}]}}
        {"type":"user","uuid":"3","message":{"role":"user","content":[{"type":"tool_result","content":"tool output that must not appear"}]}}
        {"type":"assistant","isSidechain":true,"uuid":"4","message":{"role":"assistant","content":"sub-agent text that must not appear"}}
        {"type":"user","uuid":"5","message":{"role":"user","content":"<system>added by the tool, not typed</system>"}}
        not json
        """
        let passages = ClaudeSessionsMemorySource.passages(in: Data(lines.utf8), file: file)

        #expect(passages.map(\.text) == ["Please move the database to Neon", "The database now runs on Neon."])
        #expect(passages.map(\.title) == ["Claude session in app (You)", "Claude session in app (Claude)"])
        #expect(passages[0].date != nil)
    }

    @Test("A ChatGPT export keeps messages in order and skips images and system text")
    func readsChatGPTExport() throws {
        let json = """
        [{"title":"Pricing","mapping":{
          "b":{"message":{"id":"b","author":{"role":"assistant"},"create_time":2,"content":{"parts":["Annual plans reduce churn the most."]}}},
          "a":{"message":{"id":"a","author":{"role":"user"},"create_time":1,"content":{"parts":[{"asset_pointer":"x"},"Which pricing plan reduces churn?"]}}},
          "s":{"message":{"id":"s","author":{"role":"system"},"create_time":0,"content":{"parts":["system text that must not appear"]}}},
          "root":{"message":null}}}]
        """
        let passages = try ChatGPTExportMemorySource.passages(in: Data(json.utf8), file: file)
        #expect(passages.map(\.title) == ["ChatGPT, Pricing (You)", "ChatGPT, Pricing (ChatGPT)"])
        #expect(throws: MemorySourceError.self) {
            try ChatGPTExportMemorySource.passages(in: Data("{}".utf8), file: file)
        }
    }

    @Test("Credentials are removed and ordinary words stay")
    func redactsCredentials() {
        let secret = "abcdefghij0123456789"
        for text in ["sk-\(secret)", "ghp_\(secret)", "password = \(secret)", "Bearer \(secret)",
                     "postgres://admin:\(secret)@db.example.com/app"] {
            #expect(!CredentialRedactor.redact(text).contains(secret), "\(text)")
        }
        let prose = "The skills-and-procedures-handbook covers token limits and password rules."
        #expect(CredentialRedactor.redact(prose) == prose)
    }

    @Test("Search ranks the best match first and ignores chance matches")
    func ranksPassages() {
        let index = PassageIndex([
            passage("weak", "The budget meeting moved to Friday"),
            passage("best", "Budget approval for Neon database costs"),
            passage("other", "Lunch menu")
        ])
        #expect(index.search("What about the Neon database budget?", limit: 5).map(\.id) == ["best"])
        #expect(index.search("lunch", limit: 5).map(\.id) == ["other"])
        #expect(index.search("what is the", limit: 5).isEmpty)
    }

    @Test("A meeting only sees sources that its space may use")
    func respectsSpaces() async throws {
        try await withFolder { folder in
            let notes = folder.appendingPathComponent("MEMORY.md")
            try Data("Project Falcon launches in March".utf8).write(to: notes)
            let connection = MemoryConnection(
                id: "notes", kind: .notes, name: "Notes", location: notes.path, spaceIds: ["work"]
            )
            let library = MemoryLibrary()
            let statuses = await library.refresh([connection], honchoToken: nil)

            #expect(statuses["notes"] == .ready(passages: 1))
            #expect(await library.search("Falcon launches", spaceId: "work").passages.count == 1)
            #expect(await library.search("Falcon launches", spaceId: "personal").passages.isEmpty)

            await library.refresh([], honchoToken: nil)
            #expect(await library.search("Falcon launches", spaceId: "work").passages.isEmpty)
        }
    }

    @Test("Only files that changed are read again")
    func readsChangesOnly() async throws {
        final class Counted: LocalMemorySource, @unchecked Sendable {
            let folder: URL
            var read: [String] = []
            init(_ folder: URL) { self.folder = folder }
            func files() throws -> [URL] { try NotesMemorySource(location: folder).files() }
            func passages(in file: URL) throws -> [MemoryPassage] {
                read.append(file.lastPathComponent)
                return try NotesMemorySource(location: folder).passages(in: file)
            }
        }
        try await withFolder { folder in
            let (a, b) = (folder.appendingPathComponent("a.md"), folder.appendingPathComponent("b.md"))
            try Data("Falcon launches in March".utf8).write(to: a)
            try Data("Lunch is at noon".utf8).write(to: b)
            let source = Counted(folder)
            let first = try await MemoryLibrary.load(source, reusing: nil)
            let second = try await MemoryLibrary.load(source, reusing: first)
            #expect(source.read == ["a.md", "b.md"])
            #expect(second.index.count == 2)

            try Data("Falcon launches in early April".utf8).write(to: a)
            let third = try await MemoryLibrary.load(source, reusing: second)
            #expect(source.read == ["a.md", "b.md", "a.md"])
            #expect(third.index.search("Falcon launches", limit: 5).map(\.text) == ["Falcon launches in early April"])

            try FileManager.default.removeItem(at: a)
            let fourth = try await MemoryLibrary.load(source, reusing: third)
            #expect(fourth.index.search("Falcon launches", limit: 5).isEmpty)
        }
    }

    @Test("A missing source is reported as a failure")
    func reportsMissingSource() async {
        let connection = MemoryConnection(
            id: "gone", kind: .notes, name: "Gone", location: "/nonexistent/MEMORY.md", spaceIds: ["work"]
        )
        let library = MemoryLibrary()
        let statuses = await library.refresh([connection], honchoToken: nil)

        guard case .failed = statuses["gone"] else {
            Issue.record("Expected a failure, got \(String(describing: statuses["gone"]))")
            return
        }
        #expect(await library.search("anything here", spaceId: "work").failures["gone"] != nil)
    }

    @Test("Honcho accepts plain http only on this Mac")
    func checksHonchoAddress() throws {
        for address in ["http://127.0.0.1:8000", "http://localhost:8000", "https://honcho.example.com"] {
            _ = try HonchoClient(address: address, workspace: "w", peer: nil, token: nil)
        }
        for address in ["http://honcho.example.com", "http://127.0.0.1.example.com", "file:///etc", ""] {
            #expect(throws: MemorySourceError.self) {
                try HonchoClient(address: address, workspace: "w", peer: nil, token: nil)
            }
        }
    }

    @Test("Honcho answers become passages, and a refused token is an error")
    func searchesHoncho() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HonchoStub.self]
        let session = URLSession(configuration: configuration)

        let client = try HonchoClient(
            address: "http://127.0.0.1:8000", workspace: "w", peer: "kevin", token: "good", session: session
        )
        let passages = try await client.search("deadline", limit: 3)
        #expect(passages.map(\.text) == ["Prefers short answers", "The deadline is Friday"])

        let refused = try HonchoClient(
            address: "http://127.0.0.1:8000", workspace: "w", peer: nil, token: "bad", session: session
        )
        await #expect(throws: MemorySourceError.notAuthorized) {
            try await refused.search("deadline", limit: 3)
        }
    }
}

/// Answers like Honcho for the token "good", without a network.
private final class HonchoStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let isAllowed = request.value(forHTTPHeaderField: "Authorization") == "Bearer good"
        let bodies = [
            "/v3/workspaces/list": #"{"items":[{"id":"hermes"}],"total":1}"#,
            "/v3/workspaces/w/search": #"[{"id":"m1","content":"The deadline is Friday","peer_id":"kevin","session_id":"s"}]"#,
            "/v3/workspaces/w/peers/kevin/representation": #"{"representation":"Prefers short answers"}"#
        ]
        let isAbout = request.url!.path == "/openapi.json"
        let title = request.url!.port == 8000 ? "Honcho API" : "Something else"
        let body = isAbout ? #"{"info":{"title":"\#(title)"}}"# : bodies[request.url!.path]
        let status = !isAllowed && !isAbout ? 401 : body == nil ? 404 : 200
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((status == 200 ? body ?? "{}" : "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
