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

    private let defaults: UserDefaults
    private let library = MemoryLibrary()
    private let honchoToken: @MainActor () -> String
    private let detect: () -> [MemoryConnection]
    private var loading: Task<Void, Never>?

    private static let key = "memory_connections"

    init(
        defaults: UserDefaults,
        honchoToken: @escaping @MainActor () -> String = { CredentialStore.shared.value(for: .honcho) },
        detect: @escaping () -> [MemoryConnection] = {
            MemoryConnection.detected(home: FileManager.default.homeDirectoryForCurrentUser)
        }
    ) {
        self.defaults = defaults
        self.honchoToken = honchoToken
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
        let used = Set(connections.map(\.location))
        return detect().filter { !used.contains($0.location) }
    }

    /// Reads the sources again, so that notes written since the last meeting are found.
    @discardableResult
    public func reload() -> Task<Void, Never> {
        loading?.cancel()
        isLoading = true
        let connections = connections
        let token = honchoToken()
        let task = Task {
            let statuses = await library.refresh(connections, honchoToken: token)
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
