import Foundation

/// Reads the latest messages of the channels the user names.
struct SlackMemorySource: RemoteMemorySource {
    /// Without the "#".
    let channels: [String]
    let token: String
    var session: URLSession = .shared

    private struct Channel: Decodable {
        let id: String
        let name: String?
    }

    private struct Member: Decodable {
        struct Profile: Decodable { let display_name: String? }
        let id: String
        let name: String?
        let real_name: String?
        let profile: Profile?

        var shownName: String {
            [profile?.display_name, real_name, name].compactMap { $0 }.first { !$0.isEmpty } ?? "Someone"
        }
    }

    private struct Message: Decodable {
        let ts: String
        let user: String?
        let text: String?
        let subtype: String?
    }

    private struct Answer: Decodable {
        struct Next: Decodable { let next_cursor: String? }
        let ok: Bool
        let error: String?
        let channels: [Channel]?
        let members: [Member]?
        let messages: [Message]?
        let response_metadata: Next?
    }

    static func names(in text: String) -> [String] {
        text.split { $0 == "," || $0.isWhitespace }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#")).lowercased() }
            .filter { !$0.isEmpty }
    }

    func passages() async throws -> [MemoryPassage] {
        guard !token.isEmpty else { throw MemorySourceError.refused("Add a Slack token.") }
        guard !channels.isEmpty else { throw MemorySourceError.refused("Add the name of a channel.") }
        let known = try await all("conversations.list", ["types": "public_channel,private_channel", "exclude_archived": "true"], \.channels)
        let missing = channels.filter { name in !known.contains { $0.name == name } }
        guard missing.isEmpty else {
            throw MemorySourceError.refused("Slack found no channel named \(missing.joined(separator: ", ")). Check the name and the token's permissions.")
        }
        // Messages hold ids, not names. Without the right to read names the messages are still useful.
        let members = (try? await all("users.list", [:], \.members)) ?? []
        let names = Dictionary(members.map { ($0.id, $0.shownName) }) { first, _ in first }
        var found: [MemoryPassage] = []
        for channel in known where channel.name.map(channels.contains) == true {
            try Task.checkCancellation()
            let answer = try await call("conversations.history", ["channel": channel.id, "limit": "200"])
            found += Self.passages(answer.messages ?? [], channel: channel, names: names)
        }
        return found
    }

    /// Single messages say little, so those that follow each other are kept together.
    private static func passages(_ messages: [Message], channel: Channel, names: [String: String]) -> [MemoryPassage] {
        // Joining and leaving a channel are messages too. Slack marks them with a subtype.
        let spoken = messages.filter { $0.subtype == nil && $0.text?.isEmpty == false }.sorted { $0.ts < $1.ts }
        var groups: [[Message]] = []
        for message in spoken {
            let length = groups.last?.reduce(0) { $0 + ($1.text?.count ?? 0) } ?? 0
            let gap = (Double(message.ts) ?? 0) - (groups.last?.last.flatMap { Double($0.ts) } ?? 0)
            if groups.isEmpty || gap > 3_600 || length + (message.text?.count ?? 0) > PassageText.maximumLength {
                groups.append([message])
            } else {
                groups[groups.count - 1].append(message)
            }
        }
        return groups.flatMap { group in
            let text = group.map { "\(names[$0.user ?? ""] ?? "Someone"): \(readable($0.text ?? "", names: names))" }.joined(separator: "\n\n")
            let first = group[0]
            return PassageText.split(text).enumerated().map { part, piece in
                MemoryPassage(
                    id: "slack-\(channel.id)-\(first.ts)-\(part)", kind: .slack, title: "Slack, #\(channel.name ?? channel.id)", text: piece,
                    origin: "https://slack.com/archives/\(channel.id)/p\(first.ts.filter(\.isNumber))",
                    date: Double(first.ts).map(Date.init(timeIntervalSince1970:))
                )
            }
        }
    }

    /// Slack writes people as <@U1> and links as <address|words>.
    static func readable(_ text: String, names: [String: String]) -> String {
        text.replacing(/<([^>|]+)(?:\|([^>]*))?>/) { match in
            let target = String(match.1)
            if target.hasPrefix("@") { return "@" + (names[String(target.dropFirst())] ?? "someone") }
            return match.2.map(String.init) ?? target
        }
        .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }

    private func all<Item>(_ method: String, _ query: [String: String], _ items: KeyPath<Answer, [Item]?>) async throws -> [Item] {
        var found: [Item] = []
        var cursor = ""
        // Ten pages of 200 are enough to find a channel without a very large workspace holding up a meeting.
        for _ in 0..<10 {
            let answer = try await call(method, query.merging(["limit": "200", "cursor": cursor].filter { !$0.value.isEmpty }) { first, _ in first })
            found += answer[keyPath: items] ?? []
            cursor = answer.response_metadata?.next_cursor ?? ""
            if cursor.isEmpty { break }
        }
        return found
    }

    private func call(_ method: String, _ query: [String: String]) async throws -> Answer {
        let url = URL(string: "https://slack.com/api")!.appending(path: method)
            .appending(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 429 {
            throw MemorySourceError.refused("Slack asks to wait before reading more. Try again in a minute.")
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw MemorySourceError.unreadable("Slack's answer") }
        guard answer.ok else {
            let reason = switch answer.error {
            case "invalid_auth", "not_authed", "token_revoked", "token_expired", "account_inactive": "Slack refused the token."
            case "missing_scope": "The Slack token lacks a permission. It needs channels:read, channels:history and users:read, and groups:read and groups:history for private channels."
            case "not_in_channel": "Add the Slack app to the channel first."
            case let error: "Slack answered with \(error ?? "an error")."
            }
            throw MemorySourceError.refused(reason)
        }
        return answer
    }
}
