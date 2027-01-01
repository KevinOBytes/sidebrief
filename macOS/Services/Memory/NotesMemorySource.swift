import Foundation

/// Reads one Markdown file, or the Markdown files in a folder.
/// Each heading, and each entry between Hermes' "§" separators, becomes its own passage.
struct NotesMemorySource: LocalMemorySource {
    let location: URL
    var includesSubfolders = false
    /// Lowercase file names to keep, or nil for every Markdown file.
    var names: Set<String>?

    /// What AI tools call their instructions and memory.
    static let agentFileNames: Set<String> = [
        "agents.md", "claude.md", "gemini.md", "memory.md", "soul.md", "souls.md", "user.md"
    ]
    /// Folders full of other people's files.
    private static let skippedFolders: Set<String> = ["node_modules", "build", "dist", "vendor", "pods", "deriveddata", "venv", "target"]
    private static let deepest = 8
    private static let mostFiles = 2_000
    private static let largestFile = 1_000_000

    func passages(in file: URL) throws -> [MemoryPassage] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw MemorySourceError.unreadable(file.path)
        }
        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return Self.passages(in: text, file: file, date: modified, name: name(of: file))
    }

    func files() throws -> [URL] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory) else {
            throw MemorySourceError.notFound(location.path)
        }
        guard isDirectory.boolValue else { return [location] }
        guard includesSubfolders else {
            return try FileManager.default
                .contentsOfDirectory(at: location, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .filter(isWanted)
                .sorted { $0.path < $1.path }
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        guard let everything = FileManager.default.enumerator(
            at: location, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { throw MemorySourceError.unreadable(location.path) }
        var found: [URL] = []
        while let url = everything.nextObject() as? URL, found.count < Self.mostFiles {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if everything.level >= Self.deepest || Self.skippedFolders.contains(url.lastPathComponent.lowercased()) {
                    everything.skipDescendants()
                }
            } else if isWanted(url), (values?.fileSize ?? 0) <= Self.largestFile {
                found.append(url)
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    private func isWanted(_ file: URL) -> Bool {
        file.pathExtension.lowercased() == "md" && names?.contains(file.lastPathComponent.lowercased()) != false
    }

    /// Many projects have a file with the same name, so the project is part of the source that the user sees.
    private func name(of file: URL) -> String {
        guard includesSubfolders else { return file.lastPathComponent }
        var folder = file.deletingLastPathComponent()
        // Claude Code keeps its notes in "-Users-me-Projects-app/memory".
        if folder.lastPathComponent == "memory" { folder.deleteLastPathComponent() }
        let project = folder.lastPathComponent.hasPrefix("-")
            ? folder.lastPathComponent.split(separator: "-").last.map(String.init) ?? "" : folder.lastPathComponent
        return project.isEmpty ? file.lastPathComponent : "\(file.lastPathComponent) in \(project)"
    }

    static func passages(in text: String, file: URL, date: Date?, name: String? = nil) -> [MemoryPassage] {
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

        let name = name ?? file.lastPathComponent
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
