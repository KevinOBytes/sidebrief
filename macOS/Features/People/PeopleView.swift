import AVFoundation
import SwiftUI

/// The people Sidebrief knows. What is written about them helps the assistant.
struct PeopleView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var voices: VoiceLibrary
    @State private var people: [SpeakerProfile] = []
    @State private var edited: SpeakerProfile?
    @State private var player: AVAudioPlayer?

    var body: some View {
        Page(
            title: "People",
            about: "Who you meet in this space. The assistant uses their role and your notes when it helps you. Name a speaker in a transcript to add that person here."
        ) {
            RowGroup(model.spaces.count > 1 ? "People in \(model.activeSpace.name)" : "Names and notes") {
                ForEach(people) { person in
                    HStack(spacing: 12) {
                        Initials(name: person.name)
                        DetailRow(title: person.name, detail: details(person)) {
                            if let sample = person.voiceSampleWavData {
                                Button("Play voice", systemImage: "play.circle") {
                                    player = try? AVAudioPlayer(data: sample)
                                    player?.play()
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .help("Play the voice sample")
                            }
                            Button("Edit") { edited = person }.accessibilityLabel("Edit \(person.name)")
                        }
                    }
                }
                if people.isEmpty {
                    Text("Nobody yet. In a transcript, click a speaker's name to say who it is.").foregroundStyle(.quiet)
                }
            } accessory: {
                Button("Add") { edited = SpeakerProfile(spaceId: model.activeSpace.id, name: "") }.accessibilityLabel("Add a person")
            }
        }
        .navigationTitle("People")
        .onAppear(perform: load)
        .onChange(of: model.activeSpace.id) { load() }
        .sheet(item: $edited, onDismiss: load) { PersonEditor(voices: voices, person: $0) }
    }

    private func load() {
        people = model.store.getSpeakerProfiles(spaceId: model.activeSpace.id)
    }

    private func details(_ person: SpeakerProfile) -> String {
        let role = [person.roleOrTitle, person.organization].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        let about = role.isEmpty ? person.notesOrContext ?? "No details yet" : role
        return about + (voices.state(of: person) == .ready ? ", voice recognized" : "")
    }
}

/// The first letters of a name, in the color the person has in transcripts.
private struct Initials: View {
    let name: String

    var body: some View {
        let color = SpeakerColorPalette.color(for: name)
        Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased())
            .font(.callout.weight(.semibold))
            .foregroundStyle(color)
            .frame(width: 32, height: 32)
            .background(color.opacity(0.12), in: .circle)
            .accessibilityHidden(true)
    }
}

struct PersonEditor: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var voices: VoiceLibrary
    @Environment(\.dismiss) private var dismiss
    @State var person: SpeakerProfile

    var body: some View {
        Form {
            TextField("Name", text: $person.name)
            TextField("Role", text: text(\.roleOrTitle), prompt: .hint("Optional"))
            TextField("Organization", text: text(\.organization), prompt: .hint("Optional"))
            TextField("Notes", text: text(\.notesOrContext), prompt: .hint("What helps when you talk to them"), axis: .vertical)
                .lineLimit(2...6)
            if isSaved {
                Toggle("Recognize this voice in later meetings", isOn: Binding(
                    get: { voices.state(of: person) != .off },
                    set: { isOn in Task { await voices.setAllowed(isOn, for: person) } }
                ))
                switch voices.state(of: person) {
                case .learning: ProgressView("Listening to your recordings").controlSize(.small)
                case .waiting(let reason): Text(reason).font(.callout).foregroundStyle(.caution).fixedSize(horizontal: false, vertical: true)
                case .off, .ready: EmptyView()
                }
                Text("Sidebrief then keeps a voice profile of this person, encrypted on this Mac, and suggests the name when a speaker sounds alike. Ask them first: in some places you need their consent. The first time, a model of 8 MB is downloaded from Hugging Face. Recognizing voices needs ElevenLabs as the transcription service. Turning this off deletes the profile.")
                    .font(.callout).footnote()
            }
            HStack {
                Button("Delete", role: .destructive) {
                    voices.forget(person)
                    model.store.deleteSpeakerProfile(id: person.id)
                    finish()
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    person.updatedAt = Date()
                    model.store.saveSpeakerProfile(person)
                    finish()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(person.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    /// A voice belongs to a saved person, so the switch comes after the first save.
    private var isSaved: Bool { model.store.getSpeakerProfiles(spaceId: person.spaceId).contains { $0.id == person.id } }

    private func finish() {
        dismiss()
    }

    private func text(_ field: WritableKeyPath<SpeakerProfile, String?>) -> Binding<String> {
        Binding(get: { person[keyPath: field] ?? "" }, set: { person[keyPath: field] = $0.isEmpty ? nil : $0 })
    }
}
