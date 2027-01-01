import AppKit
import SwiftUI

/// One thing that is wrong, with the way to fix it when there is one.
struct NoticeRow: View {
    var icon = "exclamationmark.triangle.fill"
    let text: String
    var actionTitle: String?
    /// Puts the button below the text, for places without room beside it.
    var isNarrow = false
    var action: () -> Void = {}

    var body: some View {
        let layout = isNarrow
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.caution)
            layout {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let actionTitle { Button(actionTitle, action: action).controlSize(.small) }
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.1))
        .accessibilityElement(children: .contain)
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
                .foregroundStyle(hasProblem ? AnyShapeStyle(.caution) : AnyShapeStyle(.quiet))
                .frame(width: 16)
            Capsule()
                .fill(.quaternary)
                .frame(width: 44, height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(.green).frame(width: hasProblem ? 0 : 44 * CGFloat(min(1, max(0, level))))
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
    var query = ""
    var isCurrentMatch = false
    var onRename: ((String) -> Void)?
    var onSelect: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if showsSpeaker {
                HStack(spacing: 8) {
                    Group {
                        if let onRename, segment.speakerLabel != "You", !segment.isProvisional {
                            Button(segment.speakerLabel) { onRename(segment.speakerLabel) }
                                .buttonStyle(.plain)
                                .help("Name this speaker")
                        } else {
                            Text(segment.speakerLabel)
                        }
                    }
                    .foregroundStyle(SpeakerColorPalette.color(for: segment.speakerLabel))
                    if let onSelect {
                        Button(MeetingFormat.offset(segment.startOffsetMs), action: onSelect)
                            .buttonStyle(.plain)
                            .foregroundStyle(.quiet)
                            .help("Play from here")
                    } else {
                        Text(MeetingFormat.offset(segment.startOffsetMs)).foregroundStyle(.quiet)
                    }
                }
                .font(.callout.weight(.semibold))
                .padding(.top, 10)
            }
            Text(TranscriptSearch.marked(segment.text, query: query))
                .font(.system(size: size))
                .foregroundStyle(segment.isProvisional ? AnyShapeStyle(.quiet) : AnyShapeStyle(.primary))
                .textSelection(.enabled)
            if let translation = segment.translation {
                Text(TranscriptSearch.marked(translation, query: query))
                    .font(.system(size: size))
                    .foregroundStyle(.translated)
                    .textSelection(.enabled)
                    .accessibilityLabel("Translation: \(translation)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isCurrentMatch ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 4))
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
        if dollars > 0, dollars < 0.01 { return isIncomplete ? "$0.01+" : "under $0.01" }
        return dollars.formatted(.currency(code: "USD").precision(.fractionLength(2))) + (isIncomplete ? "+" : "")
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
            TextField("Name", text: $name, prompt: .hint(label))
                .onSubmit(save)
            if !knownNames.isEmpty {
                Picker("People you know", selection: $name) {
                    Text("Choose").tag("")
                    ForEach(knownNames, id: \.self) { Text($0).tag($0) }
                }
            }
            Text("The name applies to this whole meeting. The person is also added to People in this space.")
                .font(.callout)
                .foregroundStyle(.quiet)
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

extension MeetingProblem {
    /// The place in System Settings that solves this problem, when there is one.
    func settings(for text: String) -> PrivacySettings? {
        switch self {
        case .microphone: .microphone
        case .systemAudio: .systemAudio
        case .transcription where text.contains("Speech Recognition"): .speech
        default: nil
        }
    }
}

/// A problem in a running meeting, with a button that opens the right place to solve it.
struct ProblemRow: View {
    let problem: MeetingProblem
    let text: String
    var isNarrow = false

    var body: some View {
        let settings = problem.settings(for: text)
        NoticeRow(text: text, actionTitle: settings == nil ? nil : "Open System Settings", isNarrow: isNarrow) { settings?.open() }
    }
}

extension Meeting {
    /// How long the meeting took, or nil while it runs or when that isn't known.
    var length: String? {
        guard let actualStartTime, let actualEndTime, actualEndTime > actualStartTime else { return nil }
        return MeetingFormat.duration(actualEndTime.timeIntervalSince(actualStartTime))
    }
}
