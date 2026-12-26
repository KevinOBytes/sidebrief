import Foundation

/// Reads the `conversations.json` file from a ChatGPT data export, or a folder that holds it.
struct ChatGPTExportMemorySource: LocalMemorySource {
    let location: URL

    private struct Conversation: Decodable {
        struct Node: Decodable { let message: Message? }
        struct Author: Decodable { let role: String }

        struct Content: Decodable {
            let parts: [Part]?
        }

        /// A part is text, or an object for an image or file, which is skipped.
        struct Part: Decodable {
            let text: String?
            init(from decoder: Decoder) throws {
                text = try? decoder.singleValueContainer().decode(String.self)
            }
        }

        struct Message: Decodable {
            let id: String?
            let author: Author
            let content: Content?
            let create_time: Double?
        }

        let title: String?
        let mapping: [String: Node]
    }

    func loadPassages() async throws -> [MemoryPassage] {
        try files().flatMap { file in
            try Self.passages(in: Data(contentsOf: file, options: .mappedIfSafe), file: file)
        }
    }

    private func files() throws -> [URL] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory) else {
            throw MemorySourceError.notFound(location.path)
        }
        guard isDirectory.boolValue else { return [location] }
        let files = try FileManager.default
            .contentsOfDirectory(at: location, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("conversations") && $0.pathExtension == "json" }
            .sorted { $0.path < $1.path }
        guard !files.isEmpty else {
            throw MemorySourceError.notFound(location.appendingPathComponent("conversations.json").path)
        }
        return files
    }

    static func passages(in data: Data, file: URL) throws -> [MemoryPassage] {
        guard let conversations = try? JSONDecoder().decode([Conversation].self, from: data) else {
            throw MemorySourceError.unreadable(file.path)
        }
        return conversations.flatMap { conversation in
            conversation.mapping
                .sorted { ($0.value.message?.create_time ?? 0, $0.key) < ($1.value.message?.create_time ?? 0, $1.key) }
                .flatMap { nodeId, node -> [MemoryPassage] in
                    guard let message = node.message,
                          message.author.role == "user" || message.author.role == "assistant" else { return [] }
                    let text = (message.content?.parts ?? []).compactMap(\.text).joined(separator: "\n\n")
                    guard text.count >= 20 else { return [] }

                    let speaker = message.author.role == "assistant" ? "ChatGPT" : "You"
                    return PassageText.split(text).enumerated().map { part, piece in
                        MemoryPassage(
                            id: "\(file.path)#\(message.id ?? nodeId)-\(part)",
                            kind: .chatGPTExport,
                            title: "ChatGPT, \(conversation.title ?? "Untitled") (\(speaker))",
                            text: piece,
                            origin: file.path,
                            date: message.create_time.map(Date.init(timeIntervalSince1970:))
                        )
                    }
                }
        }
    }
}
