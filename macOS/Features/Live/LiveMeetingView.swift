import SwiftUI

/// The meeting that is running: the transcript on the left and help on the right.
struct LiveMeetingView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var live: LiveMeeting
    @State private var isFinding = false

    var body: some View {
        VStack(spacing: 0) {
            if live.meeting == nil {
                ReadyView()
            } else {
                LiveHeader()
                Divider()
                notices
                HSplitView {
                    LiveTranscript(isFinding: $isFinding).frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                    AssistantPane().frame(minWidth: 320, idealWidth: 380, maxWidth: 560, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle(live.meeting?.title ?? "Live meeting")
        .toolbar(removing: live.meeting == nil ? .title : nil)
        .toolbar { toolbar }
    }

    private var notices: some View {
        VStack(spacing: 1) {
            ForEach(shownProblems, id: \.0) { problem, text in
                ProblemRow(problem: problem, text: text)
            }
        }
    }

    /// Suggestion problems are shown beside the suggestions.
    private var shownProblems: [(MeetingProblem, String)] {
        [.microphone, .systemAudio, .transcription, .translation, .memory].compactMap { problem in
            live.problems[problem].map { (problem, $0) }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if live.meeting != nil {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Find", systemImage: "magnifyingglass") { isFinding.toggle() }
                    .keyboardShortcut("f")
                    .help("Find words in this transcript")
                if live.isActive {
                    Button("Floating panel", systemImage: "pip.enter") { model.toggleFloatingPanel() }
                        .help("Show or hide suggestions over other apps. The panel can be visible when you share your screen.")
                }
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            switch live.phase {
            case .idle:
                if live.meeting != nil {
                    Button("New meeting", systemImage: "plus") { live.clear() }.labelStyle(.titleAndIcon)
                }
            case .starting:
                ProgressView().controlSize(.small)
            case .recording:
                Button("Pause", systemImage: "pause.fill") { live.pause() }.labelStyle(.titleAndIcon)
                stopButton
            case .paused:
                Button("Resume", systemImage: "play.fill") { live.resume() }.labelStyle(.titleAndIcon)
                stopButton
            case .finishing:
                ProgressView().controlSize(.small)
                Text("Saving the last words")
            }
        }
    }

    private var stopButton: some View {
        Button("Stop", systemImage: "stop.fill") { model.stopMeeting() }
            .labelStyle(.titleAndIcon)
            .foregroundStyle(.recording)
    }
}

/// Before a meeting: what is about to happen and one button to start it.
private struct ReadyView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var live: LiveMeeting
    @ObservedObject private var calendar = CalendarService.shared
    @State private var title = ""
    @State private var agenda = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Start a meeting").font(.largeTitle.bold())
                    Text("Sidebrief records your microphone and the Mac's sound, writes down what is said and helps you answer. Tell the others that you are recording.")
                        .foregroundStyle(.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let error = live.startError { NoticeRow(text: error).clipShape(.rect(cornerRadius: 10)) }

                VStack(alignment: .leading, spacing: 20) {
                    form
                    Button {
                        model.startMeeting(title: title, agenda: agenda)
                    } label: {
                        Label("Start recording", systemImage: "record.circle")
                    }
                    .buttonStyle(MainActionStyle.record)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(live.isActive)
                }

                upcoming
                recent
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 36)
            .frame(maxWidth: .infinity)
        }
    }

    private var form: some View {
        VStack(spacing: 0) {
            row("Title") { TextField("Title", text: $title, prompt: Text("Optional")) }
            Divider().padding(.leading, 14)
            row("Agenda") {
                TextField("Agenda", text: $agenda, prompt: Text("Optional, helps the summary"), axis: .vertical).lineLimit(1...6)
            }
            Divider().padding(.leading, 14)
            if model.spaces.count > 1 {
                row("Space") { SpacePicker().fixedSize() }
                Divider().padding(.leading, 14)
            }
            row("Translate into") { TranslationPicker().fixedSize() }
        }
        .textFieldStyle(.plain)
        .labelsHidden()
        .card()
    }

    private func row(_ title: String, @ViewBuilder field: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).foregroundStyle(.quiet).frame(width: 96, alignment: .leading)
            field().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 42)
    }

    @ViewBuilder
    private var recent: some View {
        if !model.meetings.isEmpty {
            list("Recent meetings", Array(model.meetings.prefix(4))) { meeting in
                Button {
                    model.selectedMeetingId = meeting.id
                    model.section = .meetings
                } label: {
                    HStack {
                        Text(meeting.title).lineLimit(1)
                        Spacer()
                        Text((meeting.actualStartTime ?? meeting.createdAt).formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.quiet)
                        Image(systemName: "chevron.right").font(.callout).foregroundStyle(.quiet)
                    }
                    .frame(minHeight: 42)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var upcoming: some View {
        if !calendar.hasCalendarAccess {
            Button("Show meetings from your calendar") { calendar.requestAccess { _ in } }.buttonStyle(.link)
        } else if !calendar.upcomingEvents.isEmpty {
            list("Next in your calendar", Array(calendar.upcomingEvents.prefix(4))) { event in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(event.title).lineLimit(1)
                        Text(event.formattedTimeRange).font(.callout).foregroundStyle(.quiet)
                    }
                    Spacer()
                    Button("Start") { model.startMeeting(title: event.title, agenda: event.notes ?? "") }
                        .accessibilityLabel("Start \(event.title)")
                }
                .frame(minHeight: 50)
            }
        }
    }

    private func list<Item: Identifiable>(
        _ title: String, _ items: [Item], @ViewBuilder row: @escaping (Item) -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            VStack(spacing: 0) {
                ForEach(items) { item in
                    if item.id != items.first?.id { Divider() }
                    row(item)
                }
            }
            .padding(.horizontal, 14)
            .card()
        }
    }
}

/// Turns live translation on and picks the language.
struct TranslationPicker: View {
    @EnvironmentObject private var live: LiveMeeting
    @AppStorage(SettingsKey.isTranslating) private var isTranslating = false
    @AppStorage(SettingsKey.translationLanguage) private var language = "en"

    var body: some View {
        Picker("Translate into", selection: Binding(
            get: { isTranslating ? language : "" },
            set: { choice in
                isTranslating = !choice.isEmpty
                if !choice.isEmpty { language = choice }
                live.setTranslation(choice.isEmpty ? nil : choice)
            }
        )) {
            Text("Off").tag("")
            Divider()
            ForEach(LanguageChoice.all) { Text($0.name).tag($0.id) }
        }
    }
}

private struct LiveHeader: View {
    @EnvironmentObject private var live: LiveMeeting
    @State private var title = ""
    @State private var showsCost = false

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "circle.fill")
                .font(.system(size: 9))
                .foregroundStyle(statusColor)
                .symbolEffect(.pulse, isActive: live.phase == .recording)
                .accessibilityLabel(status)
            Text(live.phase == .idle ? "Finished" : MeetingFormat.duration(live.elapsed))
                .monospacedDigit()
                .foregroundStyle(.quiet)
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(.headline)
                .onSubmit { live.rename(title: title) }
                .frame(maxWidth: .infinity)
            if live.isActive {
                LevelMeter(
                    name: "Your microphone", icon: "mic.fill",
                    level: live.levels[.microphone]?.linearLevel ?? 0, hasProblem: live.problems[.microphone] != nil
                )
                LevelMeter(
                    name: "The other people", icon: "speaker.wave.2.fill",
                    level: live.levels[.systemAudio]?.linearLevel ?? 0, hasProblem: live.problems[.systemAudio] != nil
                )
            }
            TranslationPicker().fixedSize()
            Button(MeetingFormat.cost(live.usage.estimatedCostUSD, isIncomplete: live.usage.isCostIncomplete)) { showsCost = true }
                .buttonStyle(.plain)
                .monospacedDigit()
                .foregroundStyle(.quiet)
                .help("What this meeting has cost so far")
                .popover(isPresented: $showsCost) { CostView(usage: live.usage) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .onAppear { title = live.meeting?.title ?? "" }
        .onChange(of: live.meeting?.id) { title = live.meeting?.title ?? "" }
    }

    private var status: String {
        switch live.phase {
        case .idle: "Finished"
        case .starting: "Starting"
        case .recording: "Recording"
        case .paused: "Paused"
        case .finishing: "Finishing"
        }
    }

    private var statusColor: Color {
        switch live.phase {
        case .recording: .red
        case .paused: .yellow
        default: .secondary
        }
    }
}

private struct CostView: View {
    let usage: TokenUsage

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
            GridRow { Text("Requests to the AI model"); Text(usage.queryCount.formatted()) }
            GridRow { Text("Tokens"); Text(usage.totalTokens.formatted()) }
            GridRow { Text("Estimated cost"); Text(MeetingFormat.cost(usage.estimatedCostUSD, isIncomplete: usage.isCostIncomplete)) }
            if usage.isCostIncomplete {
                Text("The price of the chosen model isn't known, so the real cost is higher.")
                    .font(.callout)
                    .foregroundStyle(.quiet)
                    .frame(width: 260, alignment: .leading)
            }
        }
        .monospacedDigit()
        .padding(16)
    }
}

private struct LiveTranscript: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var live: LiveMeeting
    @AppStorage("live_text_scale_preference") private var scale = TextScalePreference.regular
    @Binding var isFinding: Bool
    @State private var speaker: SpeakerToName?

    var body: some View {
        TranscriptList(
            segments: live.segments,
            size: scale.transcriptBodySize,
            follows: live.isActive,
            isFinding: $isFinding,
            onRename: { speaker = SpeakerToName(label: $0) }
        )
        .overlay {
            if live.segments.isEmpty {
                ContentUnavailableView(
                    live.isActive ? "Listening" : "Nothing was said",
                    systemImage: "waveform",
                    description: Text(live.isActive ? "What people say appears here." : "The recording has no speech.")
                )
            }
        }
        .sheet(item: $speaker) { speaker in
            NameSpeakerView(label: speaker.label, knownNames: knownNames) { name in
                SpeakerDiarizationService.shared.batchRenameSpeakers(
                    meetingId: live.meeting?.id ?? "",
                    spaceId: live.meeting?.spaceId,
                    renames: [speaker.label: name],
                    saveToDirectory: [speaker.label]
                )
                live.renameSpeaker(speaker.label, to: name)
            }
        }
    }

    private var knownNames: [String] {
        model.store.getSpeakerProfiles(spaceId: model.activeSpace.id).map(\.name)
    }
}
