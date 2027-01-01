import AppKit
import Foundation

/// A version of Sidebrief that was published on GitHub.
struct PublishedRelease: Decodable, Equatable, Sendable {
    struct Asset: Decodable, Equatable, Sendable {
        let name: String
        let browser_download_url: String
    }

    let tag_name: String
    let html_url: String
    let body: String?
    let assets: [Asset]

    var version: String { tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")) }

    /// The installer, or the page of the release when it has none. Only an address on GitHub counts.
    var download: URL? {
        let installer = assets.first { $0.name.lowercased().hasSuffix(".dmg") }?.browser_download_url
        return [installer, html_url].compactMap { $0.flatMap { URL(string: $0) } }
            .first { $0.scheme == "https" && $0.host() == "github.com" }
    }
}

/// Looks for a newer version on GitHub. The request holds nothing about the user or their meetings.
@MainActor
public final class UpdateCheckerService: ObservableObject {
    public static let shared = UpdateCheckerService()

    @Published public private(set) var isChecking = false
    @Published private(set) var newRelease: PublishedRelease?
    @Published public private(set) var statusMessage: String?
    @Published public var isPresentingUpdateSheet = false

    public let currentVersion: String
    private let defaults: UserDefaults
    private let session: URLSession
    private static let lastCheck = "last_update_check_date"
    private static let address = URL(string: "https://api.github.com/repos/KevinOBytes/sidebrief/releases/latest")!

    init(currentVersion: String? = nil, defaults: UserDefaults = AppDataLocation.defaults, session: URLSession = .shared) {
        self.currentVersion = currentVersion
            ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? SidebriefVersion.version
        self.defaults = defaults
        self.session = session
    }

    /// Looks once a day at most, and only when the user left this on. Shows something only when there is a new version.
    public func checkDaily(now: Date = Date()) async {
        guard defaults.object(forKey: SettingsKey.checksForUpdates) as? Bool ?? true else { return }
        if let last = defaults.object(forKey: Self.lastCheck) as? Date, now.timeIntervalSince(last) < 86_400 { return }
        await checkForUpdates()
    }

    public func checkForUpdates(userInitiated: Bool = false) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            var request = URLRequest(url: Self.address, timeoutInterval: 10)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let release = try JSONDecoder().decode(PublishedRelease.self, from: data)
            defaults.set(Date(), forKey: Self.lastCheck)
            if Self.isVersion(release.version, greaterThan: currentVersion) {
                newRelease = release
                statusMessage = "Version \(release.version) is available."
                if userInitiated { isPresentingUpdateSheet = true }
            } else {
                newRelease = nil
                statusMessage = "Sidebrief \(currentVersion) is the newest version."
            }
        } catch {
            if userInitiated { statusMessage = "GitHub couldn't be reached. Try again later." }
        }
    }

    public func downloadUpdate() {
        if let url = newRelease?.download { NSWorkspace.shared.open(url) }
    }

    nonisolated public static func isVersion(_ remote: String, greaterThan local: String) -> Bool {
        func parts(_ version: String) -> [Int] {
            version.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").compactMap { Int($0) }
        }
        let (new, old) = (parts(remote), parts(local))
        for index in 0..<max(new.count, old.count) {
            let (a, b) = (index < new.count ? new[index] : 0, index < old.count ? old[index] : 0)
            if a != b { return a > b }
        }
        return false
    }
}
