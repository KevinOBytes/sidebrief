import Foundation

/// Copies finished meetings and facts to the user's own server, one way.
///
/// The outbox in the local database says what still has to go. An entry leaves it only after the
/// server confirmed that item, so a lost connection or a refused item never loses anything.
@MainActor
public final class SyncEngine: ObservableObject {
    public static let shared = SyncEngine()

    public typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    @Published public private(set) var status: SyncStatus = .idle

    private let store: LocalDatabaseStore
    /// Nil while the user hasn't set up a server, and then nothing is sent.
    private let backendURL: () -> URL?
    private let token: @MainActor () -> String
    private let send: Send
    private var isRunning = false
    private var changedWhileRunning = false

    public init(
        store: LocalDatabaseStore = .shared,
        backendURL: @escaping () -> URL? = { AppSettings.backendURL() },
        token: (@MainActor () -> String)? = nil,
        send: Send? = nil
    ) {
        self.store = store
        self.backendURL = backendURL
        self.token = token ?? { CredentialStore.shared.value(for: .server) }
        self.send = send ?? { try await URLSession.shared.data(for: $0, delegate: RefuseRedirects()) }
    }

    public func syncInBackground() {
        Task { await sync() }
    }

    public func sync() async {
        if isRunning {
            changedWhileRunning = true
            return
        }
        isRunning = true
        defer { isRunning = false }
        repeat {
            changedWhileRunning = false
            await sendOutbox()
        } while changedWhileRunning
    }

    private func sendOutbox() async {
        guard let url = backendURL()?.appendingPathComponent("api/v1/sync") else { return }
        let token = self.token()
        let pending = store.getPendingOutboxEntries()
        guard !token.isEmpty else {
            status = .waiting(items: pending.count, reason: "Add the server's access token.")
            return
        }

        var batches = Self.batches(of: pending)
        var remaining = pending.count
        var refusal: String?
        while !batches.isEmpty {
            status = .syncing(remaining: remaining)
            let batch = batches.removeFirst()
            switch await post(batch, to: url, token: token) {
            case .saved:
                store.markOutboxSuccess(ids: batch.map(\.id))
                remaining -= batch.count
            case .refused(let reason):
                // The server takes all of a batch or nothing. Alone, the good items still get through.
                if batch.count > 1 {
                    batches = batch.map { [$0] } + batches
                } else {
                    refusal = reason
                }
            case .unavailable(let reason):
                status = .waiting(items: remaining, reason: reason)
                return
            }
        }
        status = refusal.map { SyncStatus.waiting(items: remaining, reason: $0) } ?? .synced(Date())
    }

    /// Deletions go first, then facts, then one request for each meeting, because a transcript can be long.
    nonisolated static func batches(of entries: [LocalDatabaseStore.OutboxEntry]) -> [[LocalDatabaseStore.OutboxEntry]] {
        let spaces = Dictionary(grouping: entries, by: \.spaceId)
        return spaces.keys.sorted().flatMap { space -> [[LocalDatabaseStore.OutboxEntry]] in
            let all = spaces[space] ?? []
            let deletions = all.filter { [.deletedMeeting, .deletedFact, .deletedSpace].contains($0.kind) }
            let facts = all.filter { $0.kind == .fact }
            let meetings = all.filter { $0.kind == .meeting }
            return pieces(deletions, of: 200) + pieces(facts, of: 200) + pieces(meetings, of: 1)
        }
    }

    nonisolated private static func pieces<Item>(_ items: [Item], of size: Int) -> [[Item]] {
        stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }

    private enum Outcome {
        case saved
        /// This batch can't be accepted as it is. Others can.
        case refused(String)
        /// Nothing can be sent now.
        case unavailable(String)
    }

    private func post(_ batch: [LocalDatabaseStore.OutboxEntry], to url: URL, token: String) async -> Outcome {
        guard let spaceId = batch.first?.spaceId else { return .saved }
        let store = self.store
        let body: Data?
        do {
            body = try await Task.detached {
                let payload = SyncPayload(entries: batch, spaceId: spaceId, store: store)
                return payload.isEmpty ? nil : try payload.encoded()
            }.value
        } catch {
            return .refused("An item could not be prepared.")
        }
        guard let body else { return .saved }

        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        do {
            let (_, response) = try await send(request)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200...299: return .saved
            case 401, 403: return .unavailable("The server did not accept the access token.")
            case 400, 413, 422: return .refused("The server refused an item.")
            case 300...399: return .unavailable("The server's address points somewhere else.")
            case let code: return .unavailable("The server answered with an error (\(code)).")
            }
        } catch {
            return .unavailable("The server could not be reached.")
        }
    }
}

/// A redirect would send the transcript to an address the user never entered.
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
