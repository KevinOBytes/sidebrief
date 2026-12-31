import SwiftUI

/// What Sidebrief may remember: sources on this Mac, and facts the user typed in.
struct MemoryView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var memory: MemorySettings
    @State private var editedConnection: MemoryConnection?
    @State private var editedFact: MemoryFact?

    var body: some View {
        Page(
            title: "Memory",
            about: "Your notes, past AI sessions and earlier meetings in the same space help Sidebrief answer. They are searched on this Mac, and only short matching passages go to your AI model, with likely passwords and keys removed."
        ) {
            sources
            facts
        }
        .navigationTitle("Memory")
        .sheet(item: $editedConnection) { ConnectionEditor(connection: $0) }
        .sheet(item: $editedFact) { FactEditor(fact: $0) }
    }

    private var sources: some View {
        let found = memory.suggestions()
        return RowGroup("Sources") {
            ForEach(memory.connections) { connection in
                ConnectionRow(connection: connection) { editedConnection = connection }
            }
            ForEach(found) { source in
                DetailRow(title: source.name, detail: "Found at \((source.location as NSString).abbreviatingWithTildeInPath)") {
                    Button("Connect") {
                        var connection = source
                        connection.spaceIds = [model.activeSpace.id]
                        editedConnection = connection
                    }
                    .accessibilityLabel("Connect \(source.name)")
                }
            }
            if memory.connections.isEmpty, found.isEmpty {
                Text("No sources yet. Add notes, Claude sessions, a ChatGPT export or a Honcho server.").foregroundStyle(.quiet)
            }
        } accessory: {
            if memory.isLoading {
                ProgressView().controlSize(.small).accessibilityLabel("Reading the sources")
            } else if !memory.connections.isEmpty {
                Button("Read again") { memory.reload() }
                    .help("Read all sources again. This also happens when a meeting starts.")
            }
            Menu("Add") {
                ForEach(MemorySourceKind.connectable, id: \.self) { kind in
                    Button(kind.displayName) { editedConnection = .new(kind, spaceId: model.activeSpace.id) }
                }
            }
            .fixedSize()
            .accessibilityLabel("Add a source")
        }
    }

    private var facts: some View {
        RowGroup(model.spaces.count > 1 ? "Facts in \(model.activeSpace.name)" : "Facts") {
            ForEach(model.facts) { fact in
                DetailRow(title: fact.key, detail: fact.value) {
                    if fact.isPinned { Image(systemName: "pin.fill").foregroundStyle(.quiet).accessibilityLabel("Always used").help("Used in every suggestion") }
                    Button("Edit") { editedFact = fact }.accessibilityLabel("Edit \(fact.key)")
                }
                .contextMenu { Button("Delete", role: .destructive) { model.deleteFact(fact) } }
            }
            if model.facts.isEmpty {
                Text("Nothing yet. Add what the assistant should always know, such as a product name or a launch date.")
                    .foregroundStyle(.quiet)
            }
        } accessory: {
            Button("Add") { editedFact = MemoryFact(spaceId: model.activeSpace.id, key: "", value: "", source: "manual") }
                .accessibilityLabel("Add a fact")
        }
    }
}

private struct ConnectionRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var memory: MemorySettings
    let connection: MemoryConnection
    let onEdit: () -> Void

    var body: some View {
        DetailRow(title: connection.name, detail: status, isProblem: hasProblem) {
            Button("Edit", action: onEdit).accessibilityLabel("Edit \(connection.name)")
        }
        .help((connection.location as NSString).abbreviatingWithTildeInPath)
    }

    private var hasProblem: Bool {
        if case .failed = memory.statuses[connection.id] { return true }
        return connection.spaceIds.isEmpty
    }

    private var status: String {
        if connection.spaceIds.isEmpty { return "No space uses this source" }
        let spaces = model.spaces.filter { connection.spaceIds.contains($0.id) }.map(\.name).joined(separator: ", ")
        return switch memory.statuses[connection.id] {
        case .ready(let passages): "\(passages.formatted()) passages, used in \(spaces)"
        case .live: "Searched when it is needed, used in \(spaces)"
        case .failed(let problem): problem
        case nil: "Reading"
        }
    }
}

extension MemoryConnection {
    static func new(_ kind: MemorySourceKind, spaceId: String) -> MemoryConnection {
        MemoryConnection(
            kind: kind,
            name: kind.displayName,
            location: kind == .honcho ? "http://127.0.0.1:8000" : "",
            spaceIds: [spaceId]
        )
    }
}

private struct ConnectionEditor: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var memory: MemorySettings
    @Environment(\.dismiss) private var dismiss
    @State var connection: MemoryConnection
    @Credential(.honcho) private var honchoToken

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $connection.name)
                    if connection.kind == .honcho {
                        TextField("Address", text: $connection.location)
                        TextField("Workspace", text: $connection.honchoWorkspace)
                        TextField("Your peer name", text: $connection.honchoPeer, prompt: Text("Optional"))
                        SecureField("Access token", text: $honchoToken, prompt: Text("Only if your server needs one"))
                    } else {
                        LabeledContent(connection.kind == .chatGPTExport ? "File" : "File or folder") {
                            HStack {
                                Text(connection.location.isEmpty ? "None" : (connection.location as NSString).abbreviatingWithTildeInPath)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Button("Choose", action: choose)
                            }
                        }
                    }
                } footer: {
                    Text(help).font(.callout).footnote()
                }
                Section("Spaces that may use it") {
                    ForEach(model.spaces) { space in
                        Toggle(space.name, isOn: Binding(
                            get: { connection.spaceIds.contains(space.id) },
                            set: { isOn in
                                if isOn { connection.spaceIds.insert(space.id) } else { connection.spaceIds.remove(space.id) }
                            }
                        ))
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if memory.connections.contains(where: { $0.id == connection.id }) {
                    Button("Disconnect", role: .destructive) {
                        memory.remove(id: connection.id)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    memory.save(connection)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isComplete)
            }
            .padding(16)
        }
        .frame(width: 480, height: 440)
    }

    private var isComplete: Bool {
        !connection.name.isEmpty && !connection.location.isEmpty
            && (connection.kind != .honcho || !connection.honchoWorkspace.isEmpty)
    }

    private var help: String {
        switch connection.kind {
        case .facts, .meetings: ""
        case .notes: "Choose a Markdown file such as MEMORY.md, AGENTS.md or SOUL.md, or a folder that holds them."
        case .claudeSessions: "Choose the folder where Claude Code keeps its sessions, usually ~/.claude/projects."
        case .chatGPTExport: "In ChatGPT, open Settings, Data controls, Export data. Unpack the file you get by email and choose conversations.json."
        case .honcho: "Searches run against your own Honcho server while you talk. The search words come from the meeting."
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = connection.kind != .claudeSessions
        panel.canChooseDirectories = connection.kind != .chatGPTExport
        // The sources live in folders whose names start with a dot.
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url { connection.location = url.path }
    }
}

private struct FactEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var fact: MemoryFact

    var body: some View {
        Form {
            TextField("Topic", text: $fact.key, prompt: Text("Launch date"))
            TextField("What to remember", text: $fact.value, axis: .vertical).lineLimit(3...8)
            Toggle("Use in every suggestion", isOn: $fact.isPinned)
            HStack {
                if model.facts.contains(where: { $0.id == fact.id }) {
                    Button("Delete", role: .destructive) {
                        model.deleteFact(fact)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    fact.updatedAt = Date()
                    model.save(fact)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(fact.key.isEmpty || fact.value.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
