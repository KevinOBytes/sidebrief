import Foundation

/// Reads the latest issues and pull requests, and the Markdown documents, of repositories the user names.
struct GitHubMemorySource: RemoteMemorySource {
    /// Written as "owner/name".
    let repositories: [String]
    let token: String
    var session: URLSession = .shared

    private static let mostDocuments = 40

    private struct Issue: Decodable {
        struct User: Decodable { let login: String }
        struct PullRequest: Decodable { let merged_at: String? }
        let number: Int
        let title: String
        let body: String?
        let state: String
        let html_url: String
        let updated_at: String
        let user: User?
        let pull_request: PullRequest?
    }

    private struct Tree: Decodable {
        struct Item: Decodable {
            let path: String
            let type: String
            let size: Int?
        }
        let tree: [Item]
    }

    func passages() async throws -> [MemoryPassage] {
        guard !token.isEmpty else { throw MemorySourceError.refused("Add a GitHub token.") }
        guard !repositories.isEmpty else { throw MemorySourceError.refused("Add a repository, written as owner/name.") }
        var found: [MemoryPassage] = []
        for repository in repositories {
            guard Self.isName(repository) else {
                throw MemorySourceError.refused("\(repository) isn't a repository name. Write it as owner/name.")
            }
            try Task.checkCancellation()
            found += try await issues(of: repository)
            found += try await documents(of: repository)
        }
        return found
    }

    /// Separated by commas, spaces or lines, and also as a pasted address.
    static func names(in text: String) -> [String] {
        text.split { $0 == "," || $0.isWhitespace }.map { name in
            var name = String(name)
            for beginning in ["https://github.com/", "github.com/"] where name.lowercased().hasPrefix(beginning) {
                name = String(name.dropFirst(beginning.count))
            }
            return name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }.filter { !$0.isEmpty }
    }

    static func isName(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9-]+\/[A-Za-z0-9._-]+/) != nil && !text.hasSuffix("/..") && !text.hasSuffix("/.")
    }

    private func issues(of repository: String) async throws -> [MemoryPassage] {
        let data = try await get(
            "repos/\(repository)/issues", ["state": "all", "sort": "updated", "per_page": "100"], accept: "application/vnd.github+json"
        )
        guard let issues = try? JSONDecoder().decode([Issue].self, from: data) else { throw MemorySourceError.unreadable("GitHub's answer") }
        return issues.flatMap { issue in
            let kind = issue.pull_request == nil ? "issue" : "pull request"
            let state = issue.pull_request?.merged_at == nil ? issue.state : "merged"
            let author = issue.user.map { ", by \($0.login)" } ?? ""
            let text = "\(issue.title) (\(kind), \(state)\(author))\n\n\(issue.body ?? "")"
            return PassageText.split(text).prefix(4).enumerated().map { part, piece in
                MemoryPassage(
                    id: "github-\(repository)-\(issue.number)-\(part)", kind: .gitHub,
                    title: "GitHub, \(repository) \(kind) \(issue.number)", text: piece, origin: issue.html_url,
                    date: try? Date(issue.updated_at, strategy: .iso8601)
                )
            }
        }
    }

    private func documents(of repository: String) async throws -> [MemoryPassage] {
        // An empty repository has no files to list.
        guard let data = try? await get("repos/\(repository)/git/trees/HEAD", ["recursive": "1"], accept: "application/vnd.github+json"),
              let tree = try? JSONDecoder().decode(Tree.self, from: data) else { return [] }
        let paths = tree.tree.filter { item in
            item.type == "blob" && item.path.lowercased().hasSuffix(".md") && (item.size ?? 0) < 300_000 && !item.path.contains("node_modules/")
        }
        // The documents near the top usually say the most.
        .sorted { ($0.path.filter { $0 == "/" }.count, $0.path) < ($1.path.filter { $0 == "/" }.count, $1.path) }
        .prefix(Self.mostDocuments).map(\.path)
        var found: [MemoryPassage] = []
        for path in paths {
            try Task.checkCancellation()
            guard let data = try? await get("repos/\(repository)/contents/\(path)", [:], accept: "application/vnd.github.raw+json") else { continue }
            let address = URL(string: "https://github.com/\(repository)/blob/HEAD")!.appending(path: path)
            found += NotesMemorySource.passages(
                in: String(decoding: data, as: UTF8.self), file: address, date: nil, name: "\(path) in \(repository)"
            ).map {
                MemoryPassage(id: "github-\($0.id)", kind: .gitHub, title: $0.title, text: $0.text, origin: address.absoluteString)
            }
        }
        return found
    }

    private func get(_ path: String, _ query: [String: String], accept: String) async throws -> Data {
        var url = URL(string: "https://api.github.com")!.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return data
        case 401: throw MemorySourceError.refused("GitHub refused the token. It may have expired.")
        case 403, 429: throw MemorySourceError.refused("GitHub doesn't allow this now. The token may lack read access, or its hourly limit is used up.")
        case 404: throw MemorySourceError.refused("GitHub found no \(path.split(separator: "/").dropFirst().prefix(2).joined(separator: "/")). Check the name and what the token may read.")
        case let status: throw MemorySourceError.refused("GitHub answered with error \(status).")
        }
    }
}
