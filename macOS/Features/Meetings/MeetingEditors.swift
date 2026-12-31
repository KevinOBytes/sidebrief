import SwiftUI

/// Corrects what one line says, or who said it.
struct CorrectLineView: View {
    let segment: TranscriptSegment
    let speakers: [String]
    let onSave: (_ text: String, _ speaker: String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var speaker: String

    init(segment: TranscriptSegment, speakers: [String], onSave: @escaping (String, String) -> Void) {
        self.segment = segment
        self.speakers = speakers
        self.onSave = onSave
        _text = State(initialValue: segment.text)
        _speaker = State(initialValue: segment.speakerLabel)
    }

    var body: some View {
        Form {
            Picker("Said by", selection: $speaker) { ForEach(speakers, id: \.self) { Text($0).tag($0) } }
            TextField("Words", text: $text, axis: .vertical).lineLimit(3...10)
            Text("Only this line changes. Write the summary again if it should follow the correction.")
                .font(.callout).foregroundStyle(.quiet)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(text.trimmingCharacters(in: .whitespacesAndNewlines), speaker)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

/// Changes a summary by hand.
struct SummaryEditor: View {
    @State var summary: MeetingSummary
    let onSave: (MeetingSummary) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Overview") { long("Overview", $summary.overview) }
                Section("Key points, one on each line") { long("Key points", lines(\.keyPoints)) }
                Section("Decisions") {
                    ForEach($summary.decisions) { $decision in
                        HStack {
                            TextField("Decision", text: $decision.title, axis: .vertical).labelsHidden()
                            Picker("Status", selection: $decision.status) {
                                ForEach(["confirmed", "proposed", "rejected"], id: \.self) { Text($0.capitalized).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            remove(decision.title) { summary.decisions.removeAll { $0.id == decision.id } }
                        }
                    }
                    Button("Add a decision") { summary.decisions.append(DecisionItem(title: "", rationale: "")) }
                }
                Section("Actions") {
                    ForEach($summary.actionItems) { $action in
                        HStack {
                            TextField("Action", text: $action.task, axis: .vertical).labelsHidden()
                            TextField("Who", text: optional($action.assignee), prompt: .hint("Who")).labelsHidden().frame(width: 100)
                            TextField("When", text: optional($action.dueDate), prompt: .hint("When")).labelsHidden().frame(width: 100)
                            remove(action.task) { summary.actionItems.removeAll { $0.id == action.id } }
                        }
                    }
                    Button("Add an action") { summary.actionItems.append(ActionItem(task: "", status: "pending")) }
                }
                Section("Open questions, one on each line") { long("Open questions", lines(\.unresolvedQuestions)) }
                Section("Follow-up email") { long("Follow-up email", optional($summary.followUpEmailDraft)) }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(Self.cleaned(summary))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 640, height: 620)
    }

    /// Leaves out what was added and never filled in.
    static func cleaned(_ summary: MeetingSummary) -> MeetingSummary {
        func isFilled(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var summary = summary
        summary.keyPoints.removeAll { !isFilled($0) }
        summary.unresolvedQuestions.removeAll { !isFilled($0) }
        summary.decisions.removeAll { !isFilled($0.title) }
        summary.actionItems.removeAll { !isFilled($0.task) }
        return summary
    }

    private func long(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text, axis: .vertical).labelsHidden().lineLimit(2...12).multilineTextAlignment(.leading)
    }

    private func remove(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button("Remove \(name)", systemImage: "minus.circle", action: action).labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    private func lines(_ field: WritableKeyPath<MeetingSummary, [String]>) -> Binding<String> {
        Binding(
            get: { summary[keyPath: field].joined(separator: "\n") },
            set: { summary[keyPath: field] = $0.components(separatedBy: "\n") }
        )
    }

    private func optional(_ text: Binding<String?>) -> Binding<String> {
        Binding(get: { text.wrappedValue ?? "" }, set: { text.wrappedValue = $0.isEmpty ? nil : $0 })
    }
}

/// Asks one question about every meeting in a space.
struct AskMeetingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let space: ContextSpace
    @State private var question = ""
    @State private var answer: AppModel.MeetingsAnswer?
    @State private var problem: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ask your meetings in \(space.name)").font(.headline)
            HStack {
                TextField("Question", text: $question, prompt: .hint("For example, what did we decide about pricing"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(ask)
                Button("Ask", action: ask).disabled(isWorking || question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if isWorking { ProgressView().controlSize(.small).accessibilityLabel("Answering") }
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.caution) }
                    if let answer {
                        Text(answer.text).textSelection(.enabled)
                        if !answer.meetings.isEmpty { Text("Searched in").font(.callout.weight(.semibold)).foregroundStyle(.quiet) }
                        ForEach(answer.meetings) { meeting in
                            Button("\(meeting.title), \((meeting.actualStartTime ?? meeting.createdAt).formatted(date: .abbreviated, time: .omitted))") {
                                model.selectedMeetingId = meeting.id
                                dismiss()
                            }
                            .buttonStyle(.link)
                        }
                    } else if !isWorking, problem == nil {
                        Text("The parts of your transcripts and summaries that match the question are sent to your AI service.")
                            .foregroundStyle(.quiet)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 420)
    }

    private func ask() {
        guard !isWorking, !question.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isWorking = true
        problem = nil
        answer = nil
        Task {
            do { answer = try await model.ask(question, acrossMeetingsIn: space) } catch { problem = error.localizedDescription }
            isWorking = false
        }
    }
}
