import Foundation

/// Reads one Markdown file, or every Markdown file directly inside a folder.
/// Each heading, and each entry between Hermes' "§" separators, becomes its own passage.
struct NotesMemorySource: LocalMemorySource {
    let location: URL

    func loadPassages() async throws -> [MemoryPassage] {
        try files().flatMap { file in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else {
                throw MemorySourceError.unreadable(file.path)
            }
            let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return Self.passages(in: text, file: file, date: modified)
        }
    }

    private func files() throws -> [URL] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory) else {
            throw MemorySourceError.notFound(location.path)
        }
        guard isDirectory.boolValue else { return [location] }
        return try FileManager.default
            .contentsOfDirectory(at: location, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.path < $1.path }
    }

    static func passages(in text: String, file: URL, date: Date?) -> [MemoryPassage] {
        var sections: [(heading: String?, body: [String])] = [(nil, [])]
        var isInCodeBlock = false

        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { isInCodeBlock.toggle() }

            if !isInCodeBlock, trimmed.hasPrefix("§") {
                let remainder = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                sections.append((sections[sections.count - 1].heading, remainder.isEmpty ? [] : [remainder]))
            } else if !isInCodeBlock, let heading = headingText(trimmed) {
                sections.append((heading, []))
            } else {
                sections[sections.count - 1].body.append(line)
            }
        }

        let name = file.lastPathComponent
        let bodies = sections.flatMap { section in
            PassageText.split(section.body.joined(separator: "\n")).map { (section.heading, $0) }
        }
        return bodies.enumerated().map { index, item in
            MemoryPassage(
                id: "\(file.path)#\(index)",
                kind: .notes,
                title: item.0.map { "\(name), \($0)" } ?? name,
                text: item.1,
                origin: file.path,
                date: date
            )
        }
    }

    private static func headingText(_ line: String) -> String? {
        let marks = line.prefix { $0 == "#" }
        guard (1...6).contains(marks.count), line.dropFirst(marks.count).first == " " else { return nil }
        return line.dropFirst(marks.count).trimmingCharacters(in: .whitespaces)
    }
}
