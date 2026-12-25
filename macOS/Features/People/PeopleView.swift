import AVFoundation
import SwiftUI

/// The people Sidebrief knows, and whose voices it can recognize.
struct PeopleView: View {
    @EnvironmentObject private var model: AppModel
    @State private var people: [SpeakerProfile] = []
    @State private var edited: SpeakerProfile?
    @State private var player: AVAudioPlayer?

    var body: some View {
        Form {
            Section {
                ForEach(people) { person in
                    HStack(spacing: 12) {
                        Initials(name: person.name)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(person.name)
                            Text(details(person)).font(.callout).foregroundStyle(.quiet)
                        }
                        Spacer()
                        if let sample = person.voiceSampleWavData {
                            Button("Play voice", systemImage: "play.circle") {
                                player = try? AVAudioPlayer(data: sample)
                                player?.play()
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                        }
                        Button("Edit") { edited = person }.accessibilityLabel("Edit \(person.name)")
                    }
                }
                Button("Add a person") { edited = SpeakerProfile(spaceId: model.activeSpace.id, name: "") }
            } footer: {
                Text("Name a speaker in a transcript and Sidebrief keeps a voice sample to recognize that person in this space. Voices are compared on this Mac. The match is a guess, so check names that matter.")
                    .foregroundStyle(.quiet)
            }
        }
        .formStyle(.grouped)
        .overlay {
            if people.isEmpty {
                ContentUnavailableView {
                    Label("No people yet", systemImage: "person.2")
                } description: {
                    Text("Select a speaker's name in a transcript to say who it is.")
                } actions: {
                    Button("Add a person") { edited = SpeakerProfile(spaceId: model.activeSpace.id, name: "") }
                }
                .background(.background)
            }
        }
        .navigationTitle("People in \(model.activeSpace.name)")
        .onAppear(perform: load)
        .onChange(of: model.activeSpace.id) { load() }
        .sheet(item: $edited, onDismiss: load) { PersonEditor(person: $0) }
    }

    private func load() {
        people = model.store.getSpeakerProfiles(spaceId: model.activeSpace.id)
    }

    private func details(_ person: SpeakerProfile) -> String {
        let role = [person.roleOrTitle, person.organization].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        let voice = person.voiceprint == nil ? "Voice not known. Give a speaker this name in a transcript to teach it." : "Voice known"
        return role.isEmpty ? voice : "\(role). \(voice)"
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

private struct PersonEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var person: SpeakerProfile

    var body: some View {
        Form {
            TextField("Name", text: $person.name)
            TextField("Role", text: text(\.roleOrTitle), prompt: Text("Optional"))
            TextField("Organization", text: text(\.organization), prompt: Text("Optional"))
            TextField("Notes", text: text(\.notesOrContext), prompt: Text("What helps when you talk to them"), axis: .vertical)
                .lineLimit(2...6)
            HStack {
                Button("Delete", role: .destructive) {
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

    private func finish() {
        SpeakerDiarizationService.shared.refreshKnownProfiles(spaceId: model.activeSpace.id)
        dismiss()
    }

    private func text(_ field: WritableKeyPath<SpeakerProfile, String?>) -> Binding<String> {
        Binding(get: { person[keyPath: field] ?? "" }, set: { person[keyPath: field] = $0.isEmpty ? nil : $0 })
    }
}
