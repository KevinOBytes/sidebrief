import Foundation

public enum MemorySourceKind: String, Codable, Sendable {
    /// Facts saved in Sidebrief itself.
    case facts
    /// Earlier meetings in the same space.
    case meetings
    /// Markdown notes such as MEMORY.md, AGENTS.md, SOUL.md or Hermes memory files.
    case notes
    /// The files that AI tools read in each project: AGENTS.md, CLAUDE.md, MEMORY.md and SOUL.md.
    case agentFiles
    case claudeSessions
    case chatGPTExport
    case honcho
    /// Issues, pull requests and Markdown documents of chosen repositories.
    case gitHub
    /// The latest messages of chosen channels.
    case slack

    /// The kinds a user can connect.
    public static let connectable: [MemorySourceKind] = [.notes, .agentFiles, .claudeSessions, .chatGPTExport, .honcho, .gitHub, .slack]

    public var displayName: String {
        switch self {
        case .facts: "Saved facts"
        case .meetings: "Past meetings"
        case .notes: "Notes"
        case .agentFiles: "Agent files in projects"
        case .claudeSessions: "Claude sessions"
        case .chatGPTExport: "ChatGPT export"
        case .honcho: "Honcho"
        case .gitHub: "GitHub"
        case .slack: "Slack"
        }
    }
}

/// A short piece of remembered text, with where it really came from.
public struct MemoryPassage: Identifiable, Sendable, Hashable {
    public let id: String
    public let kind: MemorySourceKind
    /// What the user sees as the citation, such as "MEMORY.md, Deploy steps".
    public var title: String
    public var text: String
    /// The file or service address that holds the original.
    public let origin: String
    public let date: Date?

    public init(id: String, kind: MemorySourceKind, title: String, text: String, origin: String, date: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.origin = origin
        self.date = date
    }
}

/// Files that are read in full and searched on this Mac.
protocol LocalMemorySource: Sendable {
    func files() throws -> [URL]
    func passages(in file: URL) throws -> [MemoryPassage]
}

public enum MemorySourceError: LocalizedError, Equatable {
    case notFound(String)
    case unreadable(String)
    case invalidAddress(String)
    case notAuthorized
    case service(status: Int)
    /// A work service said no, in words for the user.
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let path): "Nothing was found at \(path)."
        case .unreadable(let path): "\(path) isn't in a format Sidebrief can read."
        case .invalidAddress(let address):
            "\(address) can't be used. Use https, or http for a service on this Mac."
        case .notAuthorized: "Honcho refused the access token. Check it in Settings."
        case .service(let status): "Honcho answered with error \(status)."
        case .refused(let reason): reason
        }
    }
}

/// Work content that is copied into memory from a service and then searched on this Mac, so what is said in a meeting
/// never goes to that service. Nothing is written to the disk, and nothing is changed at the service.
protocol RemoteMemorySource: Sendable {
    func passages() async throws -> [MemoryPassage]
}

enum PassageText {
    static let maximumLength = 1_200

    /// Splits long text at paragraph breaks, and mid-paragraph only when one is too long by itself.
    static func split(_ text: String, limit: Int = maximumLength) -> [String] {
        var pieces: [String] = []
        var current = ""

        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { pieces.append(trimmed) }
            current = ""
        }

        for paragraph in text.components(separatedBy: "\n\n") {
            if !current.isEmpty, current.count + paragraph.count > limit { flush() }
            var rest = Substring(paragraph)
            while rest.count > limit {
                current = String(rest.prefix(limit))
                flush()
                rest = rest.dropFirst(limit)
            }
            current += (current.isEmpty ? "" : "\n\n") + rest
        }
        flush()
        return pieces
    }
}
