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
        [.microphone, .systemAudio, .transcription, .echo, .spending, .notice, .translation, .memory].compactMap { problem in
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
    @AppStorage(SettingsKey.settingsTab) private var settingsTab = SettingsTab.general
    @State private var hasProfile = true

    var body: some View {
        Page(
            title: "Start a meeting",
            about: "Sidebrief records your microphone and the Mac's sound, writes down what is said and helps you answer. Tell the others that you are recording."
        ) {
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
            if !hasProfile {
                RowGroup {
                    DetailRow(title: "Tell Sidebrief about you", detail: "Your role and current focus make suggestions fit you better.") {
                        SettingsLink { Text("Add") }
                            // Settings opens on the page that was used last.
                            .simultaneousGesture(TapGesture().onEnded { settingsTab = .profile })
                            .accessibilityLabel("Add details about you")
                    }
                }
            }
            upcoming
            recent
        }
        .onAppear { hasProfile = !AppSettings().profile.isEmpty }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            hasProfile = !AppSettings().profile.isEmpty
        }
    }

    private var form: some View {
        RowGroup {
            field("Title") { TextField("Title", text: $title, prompt: hint("Optional")) }
            field("Agenda") {
                TextField("Agenda", text: $agenda, prompt: hint("Optional, helps the suggestions and the summary"), axis: .vertical).lineLimit(1...6)
            }
            if model.spaces.count > 1 { field("Space") { SpacePicker().fixedSize() } }
            field("Translate into") { TranslationPicker().fixedSize() }
        }
        .textFieldStyle(.plain)
        .labelsHidden()
    }

    private func hint(_ text: String) -> Text { Text(text).foregroundStyle(.quiet) }

    private func field(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).fontWeight(.medium).frame(width: 100, alignment: .leading)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var recent: some View {
        if !model.meetings.isEmpty {
            RowGroup("Recent meetings") {
                ForEach(model.meetings.prefix(4)) { meeting in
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
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var upcoming: some View {
        if !calendar.hasCalendarAccess {
            Button("Show meetings from your calendar") {
                if calendar.wasRefused { PrivacySettings.calendar.open() } else { calendar.requestAccess { _ in } }
            }
            .buttonStyle(.link)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                calendar.checkAuthorization()
            }
        } else if !calendar.upcomingEvents.isEmpty {
            RowGroup("Next in your calendar") {
                ForEach(calendar.upcomingEvents.prefix(4)) { event in
                    DetailRow(title: event.title, detail: event.formattedTimeRange) {
                        Button("Start") { model.startMeeting(title: event.title, agenda: event.notes ?? "") }
                            .accessibilityLabel("Start \(event.title)")
                    }
                }
            }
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

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "circle.fill")
                .font(.system(size: 9))
                .foregroundStyle(statusColor)
                .symbolEffect(.pulse, isActive: live.phase == .recording)
                .accessibilityLabel(status)
            ElapsedTime(meters: live.meters, isFinished: live.phase == .idle)
                .monospacedDigit()
                .foregroundStyle(.quiet)
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(.headline)
                .onSubmit { live.rename(title: title) }
                .frame(maxWidth: .infinity)
            if live.isActive { SoundLevels(meters: live.meters, problems: live.problems) }
            TranslationPicker().fixedSize()
            CostButton(meters: live.meters, isActive: live.isActive)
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

// These observe the meters, so that only they are drawn again when a number changes.

private struct ElapsedTime: View {
    @ObservedObject var meters: LiveMeters
    let isFinished: Bool

    var body: some View { Text(isFinished ? "Finished" : MeetingFormat.duration(meters.elapsed)) }
}

private struct SoundLevels: View {
    @ObservedObject var meters: LiveMeters
    let problems: [MeetingProblem: String]

    var body: some View {
        LevelMeter(
            name: "Your microphone", icon: "mic.fill",
            level: meters.levels[.microphone]?.linearLevel ?? 0, hasProblem: problems[.microphone] != nil
        )
        LevelMeter(
            name: "The other people", icon: "speaker.wave.2.fill",
            level: meters.levels[.systemAudio]?.linearLevel ?? 0, hasProblem: problems[.systemAudio] != nil
        )
    }
}

private struct CostButton: View {
    @ObservedObject var meters: LiveMeters
    let isActive: Bool
    @State private var showsCost = false

    var body: some View {
        Button(MeetingFormat.cost(meters.usage.estimatedCostUSD, isIncomplete: meters.usage.isCostIncomplete)) { showsCost = true }
            .buttonStyle(.plain)
            .monospacedDigit()
            .foregroundStyle(.quiet)
            .help("What this meeting has cost so far")
            .popover(isPresented: $showsCost) {
                CostView(usage: meters.usage, perHour: isActive ? meters.costPerHour : nil)
            }
    }
}

private struct CostView: View {
    let usage: TokenUsage
    let perHour: Double?

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
            GridRow { Text("Requests to the AI model"); Text(usage.queryCount.formatted()) }
            GridRow { Text("Tokens"); Text(usage.totalTokens.formatted()) }
            GridRow { Text("Estimated cost"); Text(MeetingFormat.cost(usage.estimatedCostUSD, isIncomplete: usage.isCostIncomplete)) }
            if let perHour {
                GridRow { Text("At this rate, for an hour"); Text(MeetingFormat.cost(perHour, isIncomplete: usage.isCostIncomplete)) }
            }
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
        VStack(spacing: 0) {
            ForEach(live.voiceSuggestions.sorted { $0.key < $1.key }, id: \.key) { label, name in
                HStack {
                    Label("\(label) sounds like \(name).", systemImage: "person.wave.2")
                    Spacer()
                    Button("Use the name") { if let meeting = live.meeting { model.nameSpeaker(label, to: name, in: meeting) } }
                    Button("No") { live.dismissVoiceSuggestion(for: label) }
                }
                .controlSize(.small)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
            }
            transcript
        }
    }

    private var transcript: some View {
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
                if let meeting = live.meeting { model.nameSpeaker(speaker.label, to: name, in: meeting) }
            }
        }
    }

    private var knownNames: [String] {
        model.store.getSpeakerProfiles(spaceId: model.activeSpace.id).map(\.name)
    }
}
