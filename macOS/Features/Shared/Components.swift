import AppKit
import SwiftUI

/// One thing that is wrong, with the way to fix it when there is one.
struct NoticeRow: View {
    var icon = "exclamationmark.triangle.fill"
    let text: String
    var actionTitle: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.orange)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let actionTitle { Button(actionTitle, action: action).controlSize(.small) }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.1))
        .accessibilityElement(children: .combine)
    }
}

struct LevelMeter: View {
    let name: String
    let icon: String
    let level: Float
    let hasProblem: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: hasProblem ? "exclamationmark.triangle.fill" : icon)
                .foregroundStyle(hasProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .frame(width: 16)
            Capsule()
                .fill(.quaternary)
                .frame(width: 44, height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(.green).frame(width: 44 * CGFloat(min(1, max(0, level))))
                }
                .animation(.linear(duration: 0.1), value: level)
        }
        .help(name)
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(hasProblem ? "Not working" : "\(Int(level * 100)) percent")
    }
}

/// Lines of text that show who said them, when, and in what language it was translated.
struct TranscriptRow: View {
    let segment: TranscriptSegment
    /// False when the line above is by the same person.
    let showsSpeaker: Bool
    let size: CGFloat
    var onRename: ((String) -> Void)?
    var onSelect: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if showsSpeaker {
                HStack(spacing: 8) {
                    if let onRename, segment.speakerLabel != "You", !segment.isProvisional {
                        Button(segment.speakerLabel) { onRename(segment.speakerLabel) }
                            .buttonStyle(.plain)
                            .help("Name this speaker")
                    } else {
                        Text(segment.speakerLabel)
                    }
                    if let onSelect {
                        Button(MeetingFormat.offset(segment.startOffsetMs), action: onSelect)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Play from here")
                    } else {
                        Text(MeetingFormat.offset(segment.startOffsetMs)).foregroundStyle(.secondary)
                    }
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(SpeakerColorPalette.color(for: segment.speakerLabel))
                .padding(.top, 10)
            }
            Text(segment.text)
                .font(.system(size: size))
                .foregroundStyle(segment.isProvisional ? .secondary : .primary)
                .textSelection(.enabled)
            if let translation = segment.translation {
                Text(translation)
                    .font(.system(size: size))
                    .foregroundStyle(Color.accentColor)
                    .textSelection(.enabled)
                    .accessibilityLabel("Translation: \(translation)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum MeetingFormat {
    static func offset(_ milliseconds: Int64) -> String {
        duration(TimeInterval(milliseconds) / 1_000)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        return total >= 3_600
            ? String(format: "%d:%02d:%02d", total / 3_600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }

    static func cost(_ dollars: Double, isIncomplete: Bool = false) -> String {
        dollars.formatted(.currency(code: "USD").precision(.fractionLength(dollars < 1 ? 3 : 2))) + (isIncomplete ? "+" : "")
    }
}

enum PrivacySettings: String {
    case microphone = "Privacy_Microphone"
    case systemAudio = "Privacy_ScreenCapture"
    case speech = "Privacy_SpeechRecognition"
    case calendar = "Privacy_Calendars"

    @MainActor
    func open() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension View {
    /// Shows an error message until the user closes it.
    func errorAlert(_ title: String, message: Binding<String?>) -> some View {
        alert(title, isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK") {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

/// Asks for a person's name for a speaker label.
struct NameSpeakerView: View {
    let label: String
    let knownNames: [String]
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        Form {
            TextField("Name", text: $name, prompt: Text(label))
                .onSubmit(save)
            if !knownNames.isEmpty {
                Picker("People you know", selection: $name) {
                    Text("Choose").tag("")
                    ForEach(knownNames, id: \.self) { Text($0).tag($0) }
                }
            }
            Text("Sidebrief remembers this voice in this space and names it next time.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func save() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        onSave(name)
        dismiss()
    }
}

/// Lets a plain string drive a sheet.
struct SpeakerToName: Identifiable {
    let label: String
    var id: String { label }
}
