import SwiftUI

struct MeetingDetailView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var live: LiveMeeting
    let meeting: Meeting

    private enum Tab {
        case summary
        case transcript
        case help
    }

    @AppStorage("live_text_scale_preference") private var scale = TextScalePreference.regular
    @State private var tab = Tab.summary
    @State private var title = ""
    @State private var segments: [TranscriptSegment] = []
    @State private var summary: MeetingSummary?
    @State private var chunks: [AudioChunk] = []
    @State private var suggestions: [SuggestionCard] = []
    @State private var chat: [ChatMessage] = []
    @State private var speaker: SpeakerToName?
    @State private var asksToDelete = false
    @State private var asksToDeleteRecording = false
    @State private var error: String?
    @State private var isExporting = false
    @State private var isFinding = false
    @State private var corrected: TranscriptSegment?
    @State private var isEditing = false
    @State private var asksToRewrite = false
    @State private var question = ""
    @StateObject private var player = RecordingPlayer()

    private var isRunning: Bool { live.isActive && live.meeting?.id == meeting.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                header
                Text(details).font(.callout).foregroundStyle(.quiet)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            if !chunks.isEmpty {
                PlayerBar(player: player).padding(.horizontal, 24).padding(.bottom, 12)
            }
            Divider()
            switch tab {
            case .summary: summaryView
            case .transcript: transcriptView
            case .help: helpView
            }
        }
        .onAppear(perform: load)
        .onDisappear { player.stop() }
        .onChange(of: model.summarizing) { summary = model.store.getSummary(meetingId: meeting.id) }
        .sheet(item: $speaker) { speaker in
            NameSpeakerView(
                label: speaker.label,
                knownNames: model.store.getSpeakerProfiles(spaceId: meeting.spaceId).map(\.name)
            ) { rename(speaker.label, to: $0) }
        }
        .sheet(item: $corrected) { segment in
            CorrectLineView(segment: segment, speakers: speakers(for: segment)) { text, speaker in
                model.store.correctSegment(segment, text: text, speaker: speaker)
                load()
            }
        }
        .sheet(isPresented: $isEditing) {
            if let summary { SummaryEditor(summary: summary, onSave: save) }
        }
        .confirmationDialog("Write the summary again?", isPresented: $asksToRewrite) {
            Button("Write it again") { model.summarize(meeting) }
        } message: {
            Text("The new summary takes the place of this one, with your changes and the actions you ticked off.")
        }
        .confirmationDialog("Delete \(meeting.title)?", isPresented: $asksToDelete) {
            Button("Delete meeting and recording", role: .destructive) { model.deleteMeeting(meeting) }
        } message: {
            Text("This can't be undone.")
        }
        .confirmationDialog("Delete the recording of \(meeting.title)?", isPresented: $asksToDeleteRecording) {
            Button("Delete recording", role: .destructive) {
                player.stop()
                model.deleteRecording(of: meeting)
                load()
            }
        } message: {
            Text("The transcript and the summary stay. This can't be undone.")
        }
        .errorAlert("That didn't work", message: $error)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(.title2.bold())
                .onSubmit { model.renameMeeting(meeting.id, to: title) }
            Spacer()
            Picker("View", selection: $tab) {
                Text("Summary").tag(Tab.summary)
                Text("Transcript").tag(Tab.transcript)
                Text("Assistant").tag(Tab.help)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button("Find", systemImage: "magnifyingglass") {
                isFinding = tab != .transcript || !isFinding
                tab = .transcript
            }
            .labelStyle(.iconOnly)
            .keyboardShortcut("f")
            .help("Find words in this transcript")
            if isExporting { ProgressView().controlSize(.small) }
            Menu("Export", systemImage: "square.and.arrow.up") {
                ForEach(MeetingExportFormat.allCases) { format in
                    Button(format.title) { export(format) }
                }
                Divider()
                Button("Recording (WAV, not encrypted)", action: exportRecording).disabled(chunks.isEmpty)
            }
            .fixedSize()
            Menu("Delete", systemImage: "trash") {
                Button("Delete the recording only") { asksToDeleteRecording = true }.disabled(chunks.isEmpty)
                Button("Delete the meeting", role: .destructive) { asksToDelete = true }
            }
                .labelStyle(.iconOnly)
                .fixedSize()
                .disabled(isRunning)
                .help(isRunning ? "Stop the meeting first" : "Delete this meeting")
        }
    }

    private var details: String {
        let start = meeting.actualStartTime ?? meeting.createdAt
        var parts = [start.formatted(date: .long, time: .shortened)]
        if let length = meeting.length { parts.append(length) }
        if let space = model.spaces.first(where: { $0.id == meeting.spaceId }), model.spaces.count > 1 { parts.append(space.name) }
        if meeting.estimatedCostUSD > 0 { parts.append("about \(MeetingFormat.cost(meeting.estimatedCostUSD))") }
        return parts.joined(separator: ", ")
    }

    // MARK: - Summary

    private var summaryView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let problem = model.summaryErrors[meeting.id] {
                    NoticeRow(text: "The summary couldn't be written. \(problem)").clipShape(.rect(cornerRadius: 8))
                }
                if model.summarizing.contains(meeting.id) {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Writing the summary").foregroundStyle(.quiet)
                    }
                } else if summary == nil, !segments.isEmpty, !isRunning {
                    Button("Write a summary") { model.summarize(meeting) }.buttonStyle(MainActionStyle())
                }
                if let summary {
                    SummarySections(summary: summary, onPlay: play, onTick: tick)
                    if !model.summarizing.contains(meeting.id), !isRunning {
                        HStack {
                            Button("Edit") { isEditing = true }
                            Button("Write it again") { asksToRewrite = true }
                        }
                    }
                }
                if segments.isEmpty { Text("Nothing was said in this meeting.").foregroundStyle(.quiet) }
            }
            .textSelection(.enabled)
            .frame(maxWidth: 680, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Transcript

    private var transcriptView: some View {
        TranscriptList(
            segments: segments,
            size: scale.transcriptBodySize,
            isFinding: $isFinding,
            onRename: { speaker = SpeakerToName(label: $0) },
            onSelect: chunks.isEmpty ? nil : { play($0.startOffsetMs) },
            onCorrect: isRunning ? nil : { corrected = $0 }
        )
        .overlay {
            if segments.isEmpty { ContentUnavailableView("Nothing was said", systemImage: "waveform") }
        }
    }

    // MARK: - Suggestions and questions

    private var helpView: some View {
        VStack(spacing: 0) {
            helpList
            Divider()
            HStack {
                TextField("Ask about this meeting", text: $question, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder).onSubmit(ask)
                Button("Ask", action: ask)
                    .disabled(isRunning || model.answering.contains(meeting.id) || question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
        }
    }

    private func ask() {
        guard !isRunning, !model.answering.contains(meeting.id), !question.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let asked = question
        question = ""
        Task {
            await model.ask(asked, about: meeting)
            chat = model.store.getChat(meetingId: meeting.id)
        }
        chat.append(ChatMessage(meetingId: meeting.id, sender: .user, text: asked))
    }

    private var helpList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if !chat.isEmpty {
                    section("Your questions") {
                        ForEach(chat) { message in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(message.sender == .user ? "You asked" : "Answer")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.quiet)
                                Text(message.text)
                            }
                        }
                        if model.answering.contains(meeting.id) { ProgressView().controlSize(.small).accessibilityLabel("Answering") }
                        if let problem = model.answerErrors[meeting.id] {
                            Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.caution)
                        }
                    }
                }
                if !suggestions.isEmpty {
                    section("Suggested responses") {
                        ForEach(suggestions) { card in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(card.createdAt.formatted(date: .omitted, time: .shortened)), \(card.detectedTopicOrQuestion)")
                                    .font(.callout)
                                    .foregroundStyle(.quiet)
                                Text(card.primaryResponse.text)
                                if let translation = card.primaryResponse.translation {
                                    Text(translation).foregroundStyle(.translated)
                                }
                                if !card.evidenceQuotes.isEmpty {
                                    Text("From \(Set(card.evidenceQuotes.map(\.sourceTitle)).sorted().joined(separator: ", "))")
                                        .font(.callout)
                                        .foregroundStyle(.quiet)
                                }
                            }
                        }
                    }
                }
                if chat.isEmpty, suggestions.isEmpty {
                    Text("There were no suggestions or questions in this meeting.").foregroundStyle(.quiet)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: 680, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    // MARK: - Actions

    private func load() {
        suggestions = model.store.getSuggestions(meetingId: meeting.id)
        chat = model.store.getChat(meetingId: meeting.id)
        title = meeting.title
        segments = model.store.getTranscriptSegments(meetingId: meeting.id).filter { !$0.isProvisional }
        summary = model.store.getSummary(meetingId: meeting.id)
        chunks = isRunning ? [] : model.store.getAudioChunks(meetingId: meeting.id)
        player.load(meetingId: meeting.id, chunks: chunks)
    }

    private func play(_ offsetMs: Int64) {
        do { try player.play(from: offsetMs) } catch { self.error = error.localizedDescription }
    }

    private func rename(_ label: String, to name: String) {
        model.nameSpeaker(label, to: name, in: meeting)
        segments = model.store.getTranscriptSegments(meetingId: meeting.id).filter { !$0.isProvisional }
    }

    private func speakers(for segment: TranscriptSegment) -> [String] {
        let known = model.store.getSpeakerProfiles(spaceId: meeting.spaceId).map(\.name)
        return Array(Set(segments.map(\.speakerLabel) + known + [SpeakerLabel.user, segment.speakerLabel])).sorted()
    }

    private func save(_ changed: MeetingSummary) {
        model.store.saveSummary(changed)
        summary = changed
    }

    private func tick(_ action: ActionItem) {
        guard var changed = summary, let index = changed.actionItems.firstIndex(where: { $0.id == action.id }) else { return }
        changed.actionItems[index].status = action.status == "completed" ? "pending" : "completed"
        save(changed)
    }

    private func export(_ format: MeetingExportFormat) {
        do {
            guard let data = MeetingExportService.shared.data(format, meeting: meeting, segments: segments, summary: summary) else {
                throw CocoaError(.fileWriteUnknown)
            }
            guard let url = SavePanel.ask(name: meeting.title, fileExtension: format.fileExtension) else { return }
            try data.write(to: url, options: .atomic)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func exportRecording() {
        guard let url = SavePanel.ask(name: meeting.title, fileExtension: "wav") else { return }
        isExporting = true
        let chunks = chunks
        Task {
            do {
                let unreadable = try await Task.detached { try MeetingRecording.export(chunks, to: url) }.value
                if unreadable > 0 { error = "\(unreadable) short pieces couldn't be read and are silent in the file." }
            } catch {
                self.error = error.localizedDescription
            }
            isExporting = false
        }
    }
}

private struct SummarySections: View {
    let summary: MeetingSummary
    let onPlay: (Int64) -> Void
    let onTick: (ActionItem) -> Void

    var body: some View {
        Text(summary.overview).font(.title3).lineSpacing(3)

        section("Key points", summary.keyPoints) { bullet($0) }
        section("Decisions", summary.decisions) { decision in
            VStack(alignment: .leading, spacing: 2) {
                Text(decision.status == "confirmed" ? decision.title : "\(decision.title) (\(decision.status))").fontWeight(.medium)
                if !decision.rationale.isEmpty { Text(decision.rationale).foregroundStyle(.quiet) }
                source(decision.evidenceQuote, at: decision.timestampOffsetMs)
            }
        }
        section("Actions", summary.actionItems) { action in
            let isDone = action.status == "completed"
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button { onTick(action) } label: {
                    Image(systemName: isDone ? "checkmark.circle.fill" : "circle").foregroundStyle(.quiet)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isDone ? "Mark \(action.task) as open" : "Mark \(action.task) as done")
                .help(isDone ? "Mark as open" : "Mark as done")
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.task).fontWeight(.medium)
                    let details = [action.assignee, action.dueDate.map { "due \($0)" }].compactMap { $0 }.joined(separator: ", ")
                    if !details.isEmpty { Text(details).foregroundStyle(.quiet) }
                    source(action.evidenceQuote, at: action.timestampOffsetMs)
                }
            }
        }
        section("Open questions", summary.unresolvedQuestions) { bullet($0) }

        if let email = summary.followUpEmailDraft, !email.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Follow-up email").font(.headline)
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(email, forType: .string)
                    }
                }
                Text(email)
            }
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\u{2022}").foregroundStyle(.quiet).accessibilityHidden(true)
            Text(text)
        }
    }

    @ViewBuilder
    private func section<Item: Hashable>(
        _ title: String, _ items: [Item], @ViewBuilder row: @escaping (Item) -> some View
    ) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                ForEach(items, id: \.self) { row($0) }
            }
        }
    }

    @ViewBuilder
    private func source(_ quote: String?, at offsetMs: Int64?) -> some View {
        if let quote, let offsetMs {
            Button("\u{201C}\(quote)\u{201D}, \(MeetingFormat.offset(offsetMs))") { onPlay(offsetMs) }
                .buttonStyle(.link)
                .multilineTextAlignment(.leading)
                .help("Play this moment")
        }
    }
}
