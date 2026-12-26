import Foundation

/// Reads what the user and Claude said in local Claude Code sessions.
/// Tool calls, tool output, hidden reasoning and sub-agent work are left out.
struct ClaudeSessionsMemorySource: LocalMemorySource {
    /// The `projects` folder, with one folder of `.jsonl` files for each project.
    let location: URL
    var maximumSessions = 100
    var maximumFileSize = 50_000_000

    private struct Line: Decodable {
        struct Message: Decodable {
            let role: String
            let content: Content
        }

        enum Content: Decodable {
            case text(String)
            case blocks([Block])

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let text = try? container.decode(String.self) {
                    self = .text(text)
                } else {
                    self = .blocks(try container.decode([Block].self))
                }
            }

            var spokenText: String {
                switch self {
                case .text(let text): text
                case .blocks(let blocks):
                    blocks.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n\n")
                }
            }
        }

        struct Block: Decodable {
            let type: String
            let text: String?
        }

        let type: String
        let message: Message?
        let isSidechain: Bool?
        let isMeta: Bool?
        let cwd: String?
        let timestamp: String?
        let uuid: String?
    }

    func loadPassages() async throws -> [MemoryPassage] {
        guard FileManager.default.fileExists(atPath: location.path) else {
            throw MemorySourceError.notFound(location.path)
        }
        var passages: [MemoryPassage] = []
        for file in try newestSessions() {
            try Task.checkCancellation()
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
            passages += Self.passages(in: data, file: file)
        }
        return passages
    }

    private func newestSessions() throws -> [URL] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let projects = try FileManager.default.contentsOfDirectory(at: location, includingPropertiesForKeys: nil)
        let sessions = projects.flatMap { project in
            (try? FileManager.default.contentsOfDirectory(at: project, includingPropertiesForKeys: Array(keys))) ?? []
        }
        return sessions
            .filter { $0.pathExtension == "jsonl" }
            .compactMap { file -> (URL, Date)? in
                guard let values = try? file.resourceValues(forKeys: keys),
                      (values.fileSize ?? 0) <= maximumFileSize else { return nil }
                return (file, values.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(maximumSessions)
            .map(\.0)
    }

    static func passages(in data: Data, file: URL) -> [MemoryPassage] {
        let decoder = JSONDecoder()
        return data.split(separator: UInt8(ascii: "\n")).enumerated().flatMap { index, bytes -> [MemoryPassage] in
            // The format isn't documented and changes, so lines that don't fit are skipped.
            guard let line = try? decoder.decode(Line.self, from: Data(bytes)),
                  line.type == "user" || line.type == "assistant",
                  line.isSidechain != true, line.isMeta != true,
                  let message = line.message else { return [] }

            let text = message.content.spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
            // Text that opens with a tag was added by the tool, not typed by the user.
            guard text.count >= 20, !text.hasPrefix("<") else { return [] }

            let project = line.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
            let speaker = message.role == "assistant" ? "Claude" : "You"
            return PassageText.split(text).enumerated().map { part, piece in
                MemoryPassage(
                    id: "\(file.path)#\(line.uuid ?? String(index))-\(part)",
                    kind: .claudeSessions,
                    title: project.map { "Claude session in \($0) (\(speaker))" } ?? "Claude session (\(speaker))",
                    text: piece,
                    origin: file.path,
                    date: line.timestamp.flatMap(parseDate)
                )
            }
        }
    }

    private static func parseDate(_ text: String) -> Date? {
        (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }
}
