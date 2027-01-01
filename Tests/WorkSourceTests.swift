import Foundation
import Testing
@testable import SidebriefCore

/// Answers like GitHub and Slack without a network, for the token "good".
private final class WorkStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var paths: [String] = []
    static var requests: [String] { lock.withLock { paths } }

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WorkStub.self]
        return URLSession(configuration: configuration)
    }

    private static let answers = [
        "/repos/me/app/issues": """
        [{"number":7,"title":"Export button","body":"Ships on Friday","state":"closed","html_url":"https://github.com/me/app/pull/7",
          "updated_at":"2026-12-01T10:00:00Z","user":{"login":"lena"},"pull_request":{"merged_at":"2026-12-01T10:00:00Z"}}]
        """,
        "/repos/me/app/git/trees/HEAD": #"{"tree":[{"path":"docs/PLAN.md","type":"blob","size":10},{"path":"main.swift","type":"blob","size":10}]}"#,
        "/repos/me/app/contents/docs/PLAN.md": "# Launch\nFalcon launches in March",
        "/api/conversations.list": #"{"ok":true,"channels":[{"id":"C1","name":"releases"},{"id":"C2","name":"random"}],"response_metadata":{"next_cursor":""}}"#,
        "/api/users.list": #"{"ok":true,"members":[{"id":"U1","name":"lena","profile":{"display_name":"Lena"}}]}"#,
        "/api/conversations.history": """
        {"ok":true,"messages":[{"ts":"1798000060.000100","user":"U1","text":"Yes, see <https://example.com|the plan>"},
         {"ts":"1798000000.000100","user":"U1","text":"<@U1> asks: does Falcon launch in March?"},
         {"ts":"1798000001.000100","user":"U1","text":"joined","subtype":"channel_join"}]}
        """
    ]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        Self.lock.withLock { Self.paths.append(url.path) }
        let isAllowed = request.value(forHTTPHeaderField: "Authorization") == "Bearer good"
        let isSlack = url.host() == "slack.com"
        let answer = isAllowed ? Self.answers[url.path] : isSlack ? #"{"ok":false,"error":"invalid_auth"}"# : nil
        let status = answer != nil ? 200 : isAllowed ? 404 : 401
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((answer ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("Work sources", .serialized)
struct WorkSourceTests {
    @Test("GitHub issues, pull requests and documents become passages with their address")
    func readsGitHub() async throws {
        let found = try await GitHubMemorySource(repositories: ["me/app"], token: "good", session: WorkStub.session).passages()
        #expect(found.map(\.title) == ["GitHub, me/app pull request 7", "docs/PLAN.md in me/app, Launch"])
        #expect(found[0].text == "Export button (pull request, merged, by lena)\n\nShips on Friday")
        #expect(found.map(\.origin) == ["https://github.com/me/app/pull/7", "https://github.com/me/app/blob/HEAD/docs/PLAN.md"])
    }

    @Test("Repository names are read from what people paste, and can't reach another address")
    func repositoryNames() {
        #expect(GitHubMemorySource.names(in: "me/app, https://github.com/me/web/\nx/y") == ["me/app", "me/web", "x/y"])
        for bad in ["app", "me/app/../../user", "me/..", "me/app?x=1", ""] { #expect(!GitHubMemorySource.isName(bad), "\(bad)") }
    }

    @Test("Slack messages keep their order and get readable names")
    func readsSlack() async throws {
        let found = try await SlackMemorySource(channels: ["releases"], token: "good", session: WorkStub.session).passages()
        #expect(found.map(\.title) == ["Slack, #releases"])
        #expect(found.first?.text == "Lena: @Lena asks: does Falcon launch in March?\n\nLena: Yes, see the plan")
        await #expect(throws: MemorySourceError.self) {
            try await SlackMemorySource(channels: ["secret"], token: "good", session: WorkStub.session).passages()
        }
    }

    @Test("Work sources are searched on this Mac, only in their space, and are forgotten when the token is refused")
    func searchesCopies() async {
        let library = MemoryLibrary(session: WorkStub.session)
        let connections = [
            MemoryConnection(id: "g", kind: .gitHub, name: "GitHub", location: "me/app", spaceIds: ["work"]),
            MemoryConnection(id: "s", kind: .slack, name: "Slack", location: "#releases", spaceIds: ["work"])
        ]
        let good = MemoryTokens(gitHub: "good", slack: "good")
        #expect(await library.refresh(connections, tokens: good) == ["g": .ready(passages: 2), "s": .ready(passages: 1)])
        let before = WorkStub.requests.count
        #expect(Set(await library.search("Falcon launch March", spaceId: "work").passages.map(\.kind)) == [.gitHub, .slack])
        #expect(await library.search("Falcon launch March", spaceId: "home").passages.isEmpty)
        await library.refresh(connections, tokens: good)
        #expect(WorkStub.requests.count == before)

        let refused = await library.refresh(connections, tokens: MemoryTokens(gitHub: "bad", slack: "bad"))
        #expect(refused["s"] == .failed("Slack refused the token."))
        #expect(await library.search("Falcon launch March", spaceId: "work").passages.isEmpty)
    }
}
