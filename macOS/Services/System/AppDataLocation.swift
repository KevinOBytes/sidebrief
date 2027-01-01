import Foundation

/// Decides where Sidebrief keeps its files and secrets.
///
/// Only the app's own entry point turns on live data. Any other process that loads this
/// module, such as a test run or a preview, gets a new temporary folder and in-memory
/// secrets, so it can't read or change a person's meetings.
public enum AppDataLocation {
    private struct State {
        var isLive = false
        var directory: URL?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    public static var isLive: Bool {
        lock.withLock { state.isLive }
    }

    /// The folder that holds the database, recordings and audio journal.
    public static var directory: URL {
        lock.withLock {
            if let directory = state.directory { return directory }
            let directory = state.isLive ? liveDirectory : temporaryDirectory
            state.directory = directory
            return directory
        }
    }

    /// Call once, first thing at launch, and only from the app itself.
    public static func useLiveData() {
        lock.withLock {
            precondition(
                state.directory == nil || state.isLive,
                "useLiveData() must run before anything opens Sidebrief's data."
            )
            state.isLive = true
        }
    }

    /// Settings that tests must not share with the app, or with an earlier test run.
    static var defaults: UserDefaults {
        isLive ? .standard : UserDefaults(suiteName: temporarySuite) ?? .standard
    }

    private static let temporarySuite = "sidebrief-temporary-\(UUID().uuidString)"

    static func secretStorage(service: String) -> SecretStorage {
        isLive ? KeychainSecretStorage(service: service) : InMemorySecretStorage()
    }

    private static var liveDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sidebrief", isDirectory: true)
    }

    private static var temporaryDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("Sidebrief-\(UUID().uuidString)", isDirectory: true)
    }
}
