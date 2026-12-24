import SwiftUI

/// The meeting that is running: the transcript on the left and help on the right.
struct LiveMeetingView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var live: LiveMeeting

    var body: some View {
        VStack(spacing: 0) {
            if live.meeting == nil {
                ReadyView()
            } else {
                LiveHeader()
                Divider()
                notices
                HSplitView {
                    LiveTranscript().frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                    AssistantPane().frame(minWidth: 320, idealWidth: 380, maxWidth: 560, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle(live.meeting?.title ?? "Live meeting")
        .toolbar { toolbar }
    }

    private var notices: some View {
        VStack(spacing: 1) {
            ForEach(shownProblems, id: \.0) { problem, text in
                let fix = fix(for: problem)
                NoticeRow(text: text, actionTitle: fix?.title, action: fix?.action ?? {})
            }
        }
    }

    /// Suggestion problems are shown beside the suggestions.
    private var shownProblems: [(MeetingProblem, String)] {
        [.microphone, .systemAudio, .transcription, .translation, .memory].compactMap { problem in
            live.problems[problem].map { (problem, $0) }
        }
    }

    private func fix(for problem: MeetingProblem) -> (title: String, action: () -> Void)? {
        switch problem {
        case .microphone: ("Open System Settings", { PrivacySettings.microphone.open() })
        case .systemAudio: ("Open System Settings", { PrivacySettings.systemAudio.open() })
        case .transcription where live.problems[.transcription]?.contains("Speech Recognition") == true:
            ("Open System Settings", { PrivacySettings.speech.open() })
        default: nil
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            switch live.phase {
            case .idle:
                if live.meeting != nil {
                    Button("New meeting", systemImage: "plus") { live.clear() }
                }
            case .starting:
                ProgressView().controlSize(.small)
            case .recording:
                Button("Pause", systemImage: "pause.fill") { live.pause() }
                stopButton
            case .paused:
                Button("Resume", systemImage: "play.fill") { live.resume() }
                stopButton
            case .finishing:
                ProgressView().controlSize(.small)
                Text("Saving the last words")
            }
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Floating panel", systemImage: "pip.enter") { model.toggleFloatingPanel() }
                .help("Show suggestions over other apps. It can be visible when you share your whole screen.")
        }
    }

    private var stopButton: some View {
        Button("Stop", systemImage: "stop.fill") { model.stopMeeting() }.tint(.red)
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
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Start a meeting").font(.largeTitle.bold())
                    Text("Sidebrief records your microphone and the Mac's sound, writes down what is said and helps you answer. Tell the others that you are recording.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let error = live.startError { NoticeRow(text: error).clipShape(.rect(cornerRadius: 8)) }

                Form {
                    TextField("Title", text: $title, prompt: Text("Optional"))
                    TextField("Agenda", text: $agenda, prompt: Text("Optional, helps the summary"), axis: .vertical)
                        .lineLimit(2...6)
                    LabeledContent("Space") { SpacePicker() }
                    TranslationPicker()
                }

                Button {
                    model.startMeeting(title: title, agenda: agenda)
                } label: {
                    Label("Start recording", systemImage: "record.circle").padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.red)
                .keyboardShortcut(.defaultAction)
                .disabled(live.isActive)

                upcoming
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(40)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var upcoming: some View {
        if calendar.hasCalendarAccess {
            if !calendar.upcomingEvents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("From your calendar").font(.headline)
                    ForEach(calendar.upcomingEvents.prefix(4)) { event in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(event.title).lineLimit(1)
                                Text(event.formattedTimeRange).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Start") { model.startMeeting(title: event.title, agenda: event.notes ?? "") }
                                .accessibilityLabel("Start \(event.title)")
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        } else {
            Button("Show meetings from your calendar") { calendar.requestAccess { _ in } }
                .buttonStyle(.link)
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
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(.headline)
                .onSubmit { live.rename(title: title) }
                .frame(maxWidth: 320)
            Text(live.phase == .idle ? "Finished" : MeetingFormat.duration(live.elapsed))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer()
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
                .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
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
    @State private var speaker: SpeakerToName?
    @State private var isAtEnd = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(live.segments.enumerated()), id: \.element.id) { index, segment in
                        TranscriptRow(
                            segment: segment,
                            showsSpeaker: index == 0 || live.segments[index - 1].speakerLabel != segment.speakerLabel,
                            size: scale.transcriptBodySize,
                            onRename: { speaker = SpeakerToName(label: $0) }
                        )
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 60
            } action: { _, atEnd in
                isAtEnd = atEnd
            }
            .onChange(of: live.segments) {
                if isAtEnd { proxy.scrollTo("end", anchor: .bottom) }
            }
            .overlay(alignment: .bottom) {
                if !isAtEnd, live.isActive {
                    Button("Latest", systemImage: "arrow.down") {
                        withAnimation { proxy.scrollTo("end", anchor: .bottom) }
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(12)
                }
            }
        }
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
