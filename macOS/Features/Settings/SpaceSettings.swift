import SwiftUI

/// Spaces keep kinds of meetings apart: each has its own instructions, words, people, facts and memory.
struct SpaceSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var selected: String?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(model.spaces, selection: $selected) { Text($0.name).tag($0.id) }
                Divider()
                Button("New space", systemImage: "plus") {
                    let space = ContextSpace(name: "New space", allowedProviders: ContextSpace.defaultSpaces[0].allowedProviders)
                    model.save(space)
                    selected = space.id
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 150, idealWidth: 160, maxWidth: 220)

            if let space = model.spaces.first(where: { $0.id == selected }) {
                SpaceEditor(space: space).id(space.id)
            } else {
                Text("Choose a space").foregroundStyle(.quiet).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { selected = selected ?? model.activeSpace.id }
    }
}

private struct SpaceEditor: View {
    @EnvironmentObject private var model: AppModel
    @State var space: ContextSpace
    @State private var words: [CustomVocabularyItem] = []
    @State private var newWord = ""
    @State private var asksToDelete = false
    /// A shorter time that would delete recordings, until the user confirms it.
    @State private var shorter: (days: Int, recordings: Int)?

    private static let providers = [
        ("elevenlabs", "ElevenLabs"), ("openrouter", "OpenRouter"), ("openai", "OpenAI"), ("anthropic", "Anthropic"),
        ("groq", "Groq")
    ]

    var body: some View {
        Form {
            TextField("Name", text: $space.name)
            Section {
                TextField("Instructions", text: $space.customPrompt, axis: .vertical)
                    .lineLimit(3...8)
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
            } header: {
                Text("Instructions")
            } footer: {
                Text("What the assistant should know about these meetings, and how it should answer. What is true in every meeting belongs in About you.").footnote()
            }
            Section("Services this space may use") {
                ForEach(Self.providers, id: \.0) { id, name in
                    Toggle(name, isOn: Binding(
                        get: { space.allowedProviders.contains(id) },
                        set: { isOn in
                            space.allowedProviders.removeAll { $0 == id }
                            if isOn { space.allowedProviders.append(id) }
                        }
                    ))
                }
            }
            Section {
                Picker("Keep recordings", selection: Binding(get: { space.retentionDays }, set: keepRecordings)) {
                    Text("Until I delete them").tag(0)
                    ForEach(Array(Set([7, 30, 90, 365, space.retentionDays])).filter { $0 > 0 }.sorted(), id: \.self) {
                        Text("For \($0) days").tag($0)
                    }
                }
            } footer: {
                Text("Older recordings are deleted for good. Transcripts and summaries stay.").footnote()
            }
            Section {
                ForEach(words) { word in
                    LabeledContent(word.phrase) {
                        Button("Remove", systemImage: "minus.circle") {
                            model.store.deleteVocabularyItem(id: word.id)
                            loadWords()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(word.phrase)")
                    }
                }
                HStack {
                    TextField("New word", text: $newWord, prompt: .hint("A name, product or term"))
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addWord)
                    Button("Add", action: addWord).disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Vocabulary")
            } footer: {
                Text("Names and terms the transcription should get right.").footnote()
            }
            if model.spaces.count > 1, space.id != ContextSpace.defaultSpaces[0].id {
                Button("Delete this space", role: .destructive) { asksToDelete = true }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: loadWords)
        .onChange(of: space) {
            if ContextSpace.isValidSpaceId(space.id), !space.name.trimmingCharacters(in: .whitespaces).isEmpty { model.save(space) }
        }
        .confirmationDialog(
            "Delete \(shorter?.recordings ?? 0) older recordings now?",
            isPresented: Binding(get: { shorter != nil }, set: { if !$0 { shorter = nil } })
        ) {
            Button("Delete recordings", role: .destructive) {
                guard let shorter else { return }
                space.retentionDays = shorter.days
                model.save(space)
                model.deleteExpiredRecordings()
            }
        } message: {
            Text("They are older than the time you chose. This can't be undone. Their transcripts and summaries stay.")
        }
        .confirmationDialog("Delete \(space.name)?", isPresented: $asksToDelete) {
            Button("Delete space", role: .destructive) { model.delete(space) }
        } message: {
            Text(AppSettings.backendURL() == nil
                ? "Its meetings stay in the list of all meetings."
                : "Its meetings stay on this Mac, in the list of all meetings. The copies on your server are deleted.")
        }
    }

    private func keepRecordings(for days: Int) {
        let old = days > 0 ? model.expiredRecordings(in: space, days: days).count : 0
        if old == 0 { space.retentionDays = days } else { shorter = (days, old) }
    }

    private func loadWords() {
        words = model.store.getVocabulary(spaceId: space.id)
    }

    private func addWord() {
        let word = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        model.store.saveVocabularyItem(CustomVocabularyItem(spaceId: space.id, phrase: word))
        newWord = ""
        loadWords()
    }
}
