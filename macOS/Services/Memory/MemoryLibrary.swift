import Foundation

/// A memory source that the user turned on, and the spaces whose meetings may use it.
public struct MemoryConnection: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public var kind: MemorySourceKind
    public var name: String
    /// A file or folder path, or the service address for Honcho.
    public var location: String
    /// Empty means no space may use it, so a new connection shares nothing until the user picks one.
    public var spaceIds: Set<String>
    public var honchoWorkspace: String
    public var honchoPeer: String

    public init(
        id: String = UUID().uuidString,
        kind: MemorySourceKind,
        name: String,
        location: String,
        spaceIds: Set<String> = [],
        honchoWorkspace: String = "",
        honchoPeer: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.location = location
        self.spaceIds = spaceIds
        self.honchoWorkspace = honchoWorkspace
        self.honchoPeer = honchoPeer
    }

    /// Sources that exist in their usual places. They are offered to the user, never turned on.
    public static func detected(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [MemoryConnection] {
        let candidates: [(MemorySourceKind, String, String)] = [
            (.notes, "Hermes memory", ".hermes/memories"),
            (.notes, "Hermes SOUL.md", ".hermes/SOUL.md"),
            (.claudeSessions, "Claude sessions", ".claude/projects")
        ]
        return candidates.compactMap { kind, name, path in
            let url = home.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return MemoryConnection(id: "detected-\(path)", kind: kind, name: name, location: url.path)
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

/// Searches every memory source that the meeting's space may use.
public actor MemoryLibrary {
    private var connections: [MemoryConnection] = []
    private var indexes: [String: PassageIndex] = [:]
    private var honchoToken: String?
    private var generation = 0

    public init() {}

    /// Loads the local sources again. Call it when connections change and before a meeting starts.
    @discardableResult
    public func refresh(
        _ connections: [MemoryConnection],
        honchoToken: String?
    ) async -> [String: MemoryConnectionStatus] {
        generation += 1
        let current = generation
        // Connections and their spaces apply at once, so a removed source stops being searched now.
        self.connections = connections
        self.honchoToken = honchoToken
        let ids = Set(connections.map(\.id))
        indexes = indexes.filter { ids.contains($0.key) }

        var statuses: [String: MemoryConnectionStatus] = [:]
        for connection in connections {
            guard let source = Self.localSource(for: connection) else {
                statuses[connection.id] = .live
                continue
            }
            do {
                let index = try await Self.buildIndex(source)
                guard current == generation else { return statuses }
                indexes[connection.id] = index
                statuses[connection.id] = .ready(passages: index.count)
            } catch {
                guard current == generation else { return statuses }
                indexes[connection.id] = nil
                statuses[connection.id] = .failed(error.localizedDescription)
            }
        }
        return statuses
    }

    public func search(_ query: String, spaceId: String, limit: Int = 5) async -> MemorySearchResult {
        let allowed = connections.filter { $0.spaceIds.contains(spaceId) }
        let token = honchoToken
        var ranked: [Int: [MemoryPassage]] = [:]
        var failures: [String: String] = [:]

        for (position, connection) in allowed.enumerated() where connection.kind != .honcho {
            if let index = indexes[connection.id] {
                ranked[position] = index.search(query, limit: limit)
            } else {
                failures[connection.id] = "This source hasn't loaded."
            }
        }

        // What was said in the meeting can hold a credential too, so clean it before it leaves the app.
        let remoteQuery = CredentialRedactor.redact(query)
        await withTaskGroup(of: (Int, Result<[MemoryPassage], any Error>).self) { group in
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
            for await (position, result) in group {
                switch result {
                case .success(let passages): ranked[position] = passages.map(Self.cleaned)
                case .failure(let error): failures[allowed[position].id] = error.localizedDescription
                }
            }
        }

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
    private nonisolated static func buildIndex(_ source: any LocalMemorySource) async throws -> PassageIndex {
        PassageIndex(try await source.loadPassages().map(cleaned))
    }

    private nonisolated static func cleaned(_ passage: MemoryPassage) -> MemoryPassage {
        var passage = passage
        passage.title = CredentialRedactor.redact(passage.title)
        passage.text = CredentialRedactor.redact(passage.text)
        return passage
    }

    private static func localSource(for connection: MemoryConnection) -> (any LocalMemorySource)? {
        let url = URL(fileURLWithPath: (connection.location as NSString).expandingTildeInPath)
        switch connection.kind {
        case .notes: return NotesMemorySource(location: url)
        case .claudeSessions: return ClaudeSessionsMemorySource(location: url)
        case .chatGPTExport: return ChatGPTExportMemorySource(location: url)
        case .honcho, .facts: return nil
        }
    }
}
