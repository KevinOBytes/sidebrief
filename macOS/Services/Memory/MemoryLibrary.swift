import Foundation

/// A memory source that the user turned on, and the spaces whose meetings may use it.
public struct MemoryConnection: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public var kind: MemorySourceKind
    public var name: String
    /// A file or folder path, the service address for Honcho, the repositories for GitHub, or the channels for Slack.
    public var location: String
    /// Empty means no space may use it, so a new connection shares nothing until the user picks one.
    public var spaceIds: Set<String>
    public var honchoWorkspace: String
    public var honchoPeer: String
    /// Optional, because connections saved by earlier versions don't have it.
    public var includesSubfolders: Bool?

    public init(
        id: String = UUID().uuidString,
        kind: MemorySourceKind,
        name: String,
        location: String,
        spaceIds: Set<String> = [],
        honchoWorkspace: String = "",
        honchoPeer: String = "",
        includesSubfolders: Bool? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.location = location
        self.spaceIds = spaceIds
        self.honchoWorkspace = honchoWorkspace
        self.honchoPeer = honchoPeer
        self.includesSubfolders = includesSubfolders
    }

    /// Sources that exist in their usual places. They are offered to the user, never turned on.
    public static func detected(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [MemoryConnection] {
        let candidates: [(id: String, kind: MemorySourceKind, name: String, path: String)] = [
            (".hermes/memories", .notes, "Hermes memory", ".hermes/memories"),
            (".hermes/SOUL.md", .notes, "Hermes SOUL.md", ".hermes/SOUL.md"),
            (".claude/projects", .claudeSessions, "Claude sessions", ".claude/projects"),
            ("claude-memory", .notes, "Claude memory files", ".claude/projects"),
            ("claude-instructions", .notes, "CLAUDE.md for all projects", ".claude/CLAUDE.md"),
            ("codex-instructions", .notes, "Codex AGENTS.md", ".codex/AGENTS.md")
        ] + ["AGENTS.md", "MEMORY.md", "SOUL.md", "SOULS.md"].map { ("home-\($0)", .notes, "\($0) in your home folder", $0) }
            + ["Projects", "Developer", "Code", "src", "repos"].map { ("projects-\($0)", .agentFiles, "Agent files in \($0)", $0) }
        return candidates.compactMap { candidate in
            let url = home.appendingPathComponent(candidate.path)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return MemoryConnection(
                id: "detected-\(candidate.id)", kind: candidate.kind, name: candidate.name, location: url.path,
                includesSubfolders: candidate.id == "claude-memory" ? true : nil
            )
        }
    }
}

public enum MemoryConnectionStatus: Sendable, Equatable {
    case ready(passages: Int)
    /// Reached live for each search, so there is no count.
    case live
    case failed(String)
}

public struct MemorySearchResult: Sendable {
    public var passages: [MemoryPassage]
    /// What went wrong, keyed by connection, so that missing memory never looks like no memory.
    public var failures: [String: String]
}

/// The keys for the services that need one. They stay out of the connections, which are saved as plain settings.
public struct MemoryTokens: Sendable, Equatable {
    var honcho = ""
    var gitHub = ""
    var slack = ""
}

/// Searches every memory source that the meeting's space may use.
public actor MemoryLibrary {
    private var connections: [MemoryConnection] = []
    /// Kept by source and not by connection, so that a connection moved to another place never searches the old one.
    private var loaded: [Source: LoadedSource] = [:]
    private var isLoading = false
    private var honchoToken: String?
    /// When each service was read, because their content is copied again only after a while.
    private var copied: [Source: (index: PassageIndex, at: Date, token: String)] = [:]
    private let session: URLSession
    static let copyAge: TimeInterval = 600
    private var generation = 0

    private struct Source: Hashable {
        let kind: MemorySourceKind
        let location: String
        let includesSubfolders: Bool

        init(_ connection: MemoryConnection) {
            includesSubfolders = connection.includesSubfolders == true
            kind = connection.kind
            location = connection.location
        }
    }

    struct LoadedFile: Sendable {
        let modified: Date?
        let size: Int?
        let passages: [MemoryPassage]
    }

    struct LoadedSource: Sendable {
        let files: [URL: LoadedFile]
        let index: PassageIndex
    }

    public init(session: URLSession = .shared) { self.session = session }

    @discardableResult
    func refresh(_ connections: [MemoryConnection], honchoToken: String?) async -> [String: MemoryConnectionStatus] {
        await refresh(connections, tokens: MemoryTokens(honcho: honchoToken ?? ""))
    }

    /// Loads what changed in the local sources. Call it when connections change and when a meeting starts.
    @discardableResult
    public func refresh(
        _ connections: [MemoryConnection],
        tokens: MemoryTokens,
        now: Date = Date()
    ) async -> [String: MemoryConnectionStatus] {
        generation += 1
        let current = generation
        // Connections and their spaces apply at once, so a removed source stops being searched now.
        self.connections = connections
        honchoToken = tokens.honcho
        let sources = Set(connections.map(Source.init))
        loaded = loaded.filter { sources.contains($0.key) }
        copied = copied.filter { sources.contains($0.key) }
        isLoading = true
        defer { if current == generation { isLoading = false } }

        var statuses: [String: MemoryConnectionStatus] = [:]
        for connection in connections {
            if let (service, token) = remoteSource(for: connection, tokens: tokens) {
                let key = Source(connection)
                do {
                    if let old = copied[key], old.token == token, now.timeIntervalSince(old.at) < Self.copyAge {
                        statuses[connection.id] = .ready(passages: old.index.count)
                        continue
                    }
                    let index = PassageIndex(try await service.passages().map(Self.cleaned))
                    guard current == generation else { return statuses }
                    copied[key] = (index, now, token)
                    statuses[connection.id] = .ready(passages: index.count)
                } catch {
                    guard current == generation else { return statuses }
                    // What was refused must not be found any more. A lost connection leaves the last copy in place.
                    if error is MemorySourceError { copied[key] = nil }
                    statuses[connection.id] = .failed(error.localizedDescription)
                }
                continue
            }
            guard let source = Self.localSource(for: connection) else {
                statuses[connection.id] = .live
                continue
            }
            do {
                let result = try await Self.load(source, reusing: loaded[Source(connection)])
                guard current == generation else { return statuses }
                loaded[Source(connection)] = result
                statuses[connection.id] = .ready(passages: result.index.count)
            } catch {
                guard current == generation else { return statuses }
                loaded[Source(connection)] = nil
                statuses[connection.id] = .failed(error.localizedDescription)
            }
        }
        return statuses
    }

    /// - Parameter patience: How long to wait for a service. Someone is waiting for an answer, so a slow one is left out.
    public func search(
        _ query: String, spaceId: String, limit: Int = 5, patience: Duration = .seconds(2)
    ) async -> MemorySearchResult {
        let allowed = connections.filter { $0.spaceIds.contains(spaceId) }
        let token = honchoToken
        var ranked: [Int: [MemoryPassage]] = [:]
        var failures: [String: String] = [:]

        for (position, connection) in allowed.enumerated() where connection.kind != .honcho {
            if let index = loaded[Source(connection)]?.index ?? copied[Source(connection)]?.index {
                ranked[position] = index.search(query, limit: limit)
            } else {
                failures[connection.id] = isLoading ? "Still being read." : "This source hasn't loaded."
            }
        }

        // What was said in the meeting can hold a credential too, so clean it before it leaves the app.
        let remoteQuery = CredentialRedactor.redact(query)
        var waiting = Set(allowed.indices.filter { allowed[$0].kind == .honcho })
        if !waiting.isEmpty { await withTaskGroup(of: (Int, Result<[MemoryPassage], any Error>)?.self) { group in
            for (position, connection) in allowed.enumerated() where connection.kind == .honcho {
                group.addTask {
                    do {
                        let client = try HonchoClient(
                            address: connection.location,
                            workspace: connection.honchoWorkspace,
                            peer: connection.honchoPeer,
                            token: token
                        )
                        return (position, .success(try await client.search(remoteQuery, limit: limit)))
                    } catch {
                        return (position, .failure(error))
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: patience)
                return nil
            }
            while !waiting.isEmpty, let next = await group.next() {
                guard let (position, result) = next else {
                    for position in waiting {
                        failures[allowed[position].id] = "It took too long, so the latest answer doesn't use it."
                    }
                    break
                }
                waiting.remove(position)
                switch result {
                case .success(let passages): ranked[position] = passages.map(Self.cleaned)
                case .failure(let error): failures[allowed[position].id] = error.localizedDescription
                }
            }
            group.cancelAll()
        } }

        let lists = ranked.sorted { $0.key < $1.key }.map(\.value)
        return MemorySearchResult(passages: Self.interleave(lists, limit: limit), failures: failures)
    }

    /// Scores from different sources can't be compared, so take the best of each in turn.
    static func interleave(_ lists: [[MemoryPassage]], limit: Int) -> [MemoryPassage] {
        var result: [MemoryPassage] = []
        var seen: Set<String> = []
        for rank in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where rank < list.count && seen.insert(list[rank].text).inserted {
                result.append(list[rank])
                if result.count == limit { return result }
            }
        }
        return result
    }

    /// Runs away from the actor, so a search during a long load still answers.
    /// Files that didn't change since the last time aren't read again.
    nonisolated static func load(
        _ source: any LocalMemorySource, reusing previous: LoadedSource?
    ) async throws -> LoadedSource {
        var files: [URL: LoadedFile] = [:]
        var passages: [MemoryPassage] = []
        var hasChanges = previous == nil
        for file in try source.files() {
            try Task.checkCancellation()
            // Noted before reading, so that a change made meanwhile is picked up next time.
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            if let known = previous?.files[file], values != nil,
               known.modified == values?.contentModificationDate, known.size == values?.fileSize {
                files[file] = known
            } else {
                hasChanges = true
                files[file] = LoadedFile(
                    modified: values?.contentModificationDate, size: values?.fileSize,
                    passages: try source.passages(in: file).map(cleaned)
                )
            }
            passages += files[file]?.passages ?? []
        }
        if let previous, !hasChanges, files.count == previous.files.count { return previous }
        return LoadedSource(files: files, index: PassageIndex(passages))
    }

    private nonisolated static func cleaned(_ passage: MemoryPassage) -> MemoryPassage {
        var passage = passage
        passage.title = CredentialRedactor.redact(passage.title)
        passage.text = CredentialRedactor.redact(passage.text)
        return passage
    }

    private func remoteSource(for connection: MemoryConnection, tokens: MemoryTokens) -> (any RemoteMemorySource, String)? {
        switch connection.kind {
        case .gitHub:
            let source = GitHubMemorySource(repositories: GitHubMemorySource.names(in: connection.location), token: tokens.gitHub, session: session)
            return (source, tokens.gitHub)
        case .slack:
            let source = SlackMemorySource(channels: SlackMemorySource.names(in: connection.location), token: tokens.slack, session: session)
            return (source, tokens.slack)
        default: return nil
        }
    }

    private static func localSource(for connection: MemoryConnection) -> (any LocalMemorySource)? {
        let url = URL(fileURLWithPath: (connection.location as NSString).expandingTildeInPath)
        switch connection.kind {
        case .notes: return NotesMemorySource(location: url, includesSubfolders: connection.includesSubfolders == true)
        case .agentFiles:
            return NotesMemorySource(location: url, includesSubfolders: true, names: NotesMemorySource.agentFileNames)
        case .claudeSessions: return ClaudeSessionsMemorySource(location: url)
        case .chatGPTExport: return ChatGPTExportMemorySource(location: url)
        case .honcho, .gitHub, .slack, .facts, .meetings: return nil
        }
    }
}
