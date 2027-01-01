import Foundation

/// The memory sources the user connected, kept between launches, and the library that searches them.
@MainActor
public final class MemorySettings: ObservableObject {
    public static let shared = MemorySettings(defaults: AppDataLocation.defaults)

    @Published public private(set) var connections: [MemoryConnection]
    @Published public private(set) var statuses: [String: MemoryConnectionStatus] = [:]
    @Published public private(set) var isLoading = false
    /// What went wrong in the latest search, or nil.
    @Published public private(set) var searchProblem: String?

    /// A Honcho server that runs on this Mac and isn't connected.
    @Published private(set) var foundHoncho: MemoryConnection?

    private let defaults: UserDefaults
    private let library = MemoryLibrary()
    private let honchoToken: @MainActor () -> String
    private let workTokens: @MainActor () -> (gitHub: String, slack: String)
    private let detect: () -> [MemoryConnection]
    private var loading: Task<Void, Never>?

    private static let key = "memory_connections"

    init(
        defaults: UserDefaults,
        honchoToken: @escaping @MainActor () -> String = { CredentialStore.shared.value(for: .honcho) },
        workTokens: @escaping @MainActor () -> (gitHub: String, slack: String) = {
            (CredentialStore.shared.value(for: .gitHub), CredentialStore.shared.value(for: .slack))
        },
        detect: @escaping () -> [MemoryConnection] = {
            MemoryConnection.detected(home: FileManager.default.homeDirectoryForCurrentUser)
        }
    ) {
        self.defaults = defaults
        self.honchoToken = honchoToken
        self.workTokens = workTokens
        self.detect = detect
        connections = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([MemoryConnection].self, from: $0) } ?? []
    }

    public func save(_ connection: MemoryConnection) {
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        persist()
    }

    public func remove(id: String) {
        connections.removeAll { $0.id == id }
        statuses[id] = nil
        persist()
    }

    /// Sources found in their usual places that aren't connected yet.
    public func suggestions() -> [MemoryConnection] {
        // Claude Code keeps its sessions and its notes in one folder, so the place alone doesn't say what is connected.
        func key(_ connection: MemoryConnection) -> String { "\(connection.kind.rawValue) \(connection.location)" }
        let used = Set(connections.map(key))
        let honcho = connections.contains { $0.kind == .honcho } ? nil : foundHoncho
        return detect().filter { !used.contains(key($0)) } + [honcho].compactMap { $0 }
    }

    /// Asks the usual address of a Honcho server on this Mac whether one is there.
    func lookForHoncho() async {
        // Tests and pictures must not talk to a server that runs on this Mac.
        guard AppDataLocation.isLive, !connections.contains(where: { $0.kind == .honcho }) else { return }
        let address = "http://127.0.0.1:8000"
        let workspaces = await HonchoClient.workspaces(at: address, token: honchoToken())
        foundHoncho = workspaces.map {
            MemoryConnection(id: "detected-honcho", kind: .honcho, name: "Honcho", location: address, honchoWorkspace: $0.first ?? "")
        }
    }

    /// Reads the sources again, so that notes written since the last meeting are found.
    @discardableResult
    public func reload() -> Task<Void, Never> {
        loading?.cancel()
        isLoading = true
        let connections = connections
        let work = workTokens()
        let tokens = MemoryTokens(honcho: honchoToken(), gitHub: work.gitHub, slack: work.slack)
        let task = Task {
            let statuses = await library.refresh(connections, tokens: tokens)
            guard !Task.isCancelled else { return }
            self.statuses = statuses
            self.isLoading = false
        }
        loading = task
        return task
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(connections), forKey: Self.key)
        reload()
    }

    /// Returns a search for one space: its saved facts first, then its past meetings and the sources it may use.
    /// - Parameter pastMeetings: Reads the earlier meetings. It runs away from the main thread, and only once.
    func finder(
        for spaceId: String, facts: [MemoryFact], pastMeetings: @escaping @Sendable () -> [MemoryPassage] = { [] }
    ) -> @Sendable (String) async -> [MemoryPassage] {
        let passages = facts.map { fact in
            MemoryPassage(
                id: "fact-\(fact.id)",
                kind: .facts,
                title: "Saved fact, \(fact.category)",
                text: CredentialRedactor.redact("\(fact.key): \(fact.value)"),
                origin: "Sidebrief",
                date: fact.updatedAt
            )
        }
        let pinned = zip(facts, passages).filter { $0.0.isPinned }.prefix(5).map(\.1)
        let index = PassageIndex(passages)
        let meetings = Task.detached(priority: .utility) { PassageIndex(pastMeetings()) }
        return { [library, weak self] query in
            let saved = pinned + index.search(query, limit: 3).filter { !pinned.contains($0) }
            let result = await library.search(query, spaceId: spaceId, limit: 5)
            await self?.note(result.failures)
            return await saved + meetings.value.search(query, limit: 2) + result.passages
        }
    }

    private func note(_ failures: [String: String]) {
        let problem = connections.compactMap { connection in
            failures[connection.id].map { "\(connection.name): \($0)" }
        }.joined(separator: " ")
        let shown = problem.isEmpty ? nil : problem
        if searchProblem != shown { searchProblem = shown }
    }
}
