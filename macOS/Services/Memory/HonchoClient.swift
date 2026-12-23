import Foundation

/// Searches a Honcho memory service, which may run on this Mac in Docker.
struct HonchoClient: Sendable {
    let baseURL: URL
    let workspace: String
    /// When set, Honcho's own conclusions about this person are searched as well.
    let peer: String?
    let token: String?
    private let session: URLSession

    init(address: String, workspace: String, peer: String?, token: String?, session: URLSession = .shared) throws {
        guard let url = URL(string: address), let host = url.host(percentEncoded: false), !host.isEmpty,
              url.scheme == "https" || (url.scheme == "http" && Self.isThisMac(host)) else {
            throw MemorySourceError.invalidAddress(address)
        }
        self.baseURL = url
        self.workspace = workspace
        self.peer = peer.flatMap { $0.isEmpty ? nil : $0 }
        self.token = token.flatMap { $0.isEmpty ? nil : $0 }
        self.session = session
    }

    /// Plain http would expose the token and the meeting's words on a network.
    private static func isThisMac(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1"].contains(host)
    }

    private struct Message: Decodable {
        let id: String
        let content: String
        let peer_id: String?
        let session_id: String?
    }

    private struct Representation: Decodable {
        let representation: String
    }

    func search(_ query: String, limit: Int) async throws -> [MemoryPassage] {
        async let messages = searchMessages(query, limit: limit)
        async let conclusions = searchConclusions(query, limit: limit)
        return try await conclusions + messages
    }

    private func searchMessages(_ query: String, limit: Int) async throws -> [MemoryPassage] {
        let data = try await post(["search"], body: ["query": query, "limit": limit])
        return try decode([Message].self, from: data).map { message in
            MemoryPassage(
                id: "honcho-\(workspace)-\(message.id)",
                kind: .honcho,
                title: message.peer_id.map { "Honcho, message from \($0)" } ?? "Honcho message",
                text: String(message.content.prefix(PassageText.maximumLength)),
                origin: baseURL.absoluteString
            )
        }
    }

    private func searchConclusions(_ query: String, limit: Int) async throws -> [MemoryPassage] {
        guard let peer else { return [] }
        let data = try await post(
            ["peers", peer, "representation"],
            body: ["search_query": query, "search_top_k": limit, "max_conclusions": limit]
        )
        let text = try decode(Representation.self, from: data).representation
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return [MemoryPassage(
            id: "honcho-\(workspace)-\(peer)-representation",
            kind: .honcho,
            title: "Honcho, what it concluded about \(peer)",
            text: String(text.prefix(PassageText.maximumLength)),
            origin: baseURL.absoluteString
        )]
    }

    private func post(_ path: [String], body: [String: any Sendable]) async throws -> Data {
        // appending(component:) escapes "/" so that a name can't reach another route.
        let url = (["v3", "workspaces", workspace] + path).reduce(baseURL) { $0.appending(component: $1) }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw MemorySourceError.notAuthorized }
        guard (200..<300).contains(status) else { throw MemorySourceError.service(status: status) }
        return data
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw MemorySourceError.unreadable("Honcho's answer")
        }
    }
}
