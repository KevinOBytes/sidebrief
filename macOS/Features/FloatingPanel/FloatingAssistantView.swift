import SwiftUI

/// The small window that stays above the call.
struct FloatingAssistantView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var live: LiveMeeting
    @AppStorage("live_text_scale_preference") private var scale = TextScalePreference.regular
    @State private var showsQuestions = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                status
                if live.isSuggesting { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                Spacer()
                Button("Help me answer") { live.requestHelp() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!live.isActive)
                Toggle("Ask", isOn: $showsQuestions).toggleStyle(.button).help("Ask a question")
                Button("Close", systemImage: "xmark") { model.toggleFloatingPanel() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Close this panel. The meeting goes on.")
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ForEach([MeetingProblem.microphone, .systemAudio, .transcription, .suggestions], id: \.self) { problem in
                if let text = live.problems[problem] { ProblemRow(problem: problem, text: text, isNarrow: true) }
            }

            if showsQuestions {
                ChatPane()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let pinned = live.pinnedSuggestion {
                            SuggestionView(card: pinned, size: scale.suggestionBodySize)
                        } else if let card = live.suggestion {
                            LatestSuggestion(latest: card, size: scale.suggestionBodySize)
                        } else {
                            Text(live.isActive ? "Listening" : "Start a meeting to get suggestions here.")
                                .foregroundStyle(.quiet)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
            }

            if live.translationLanguage != nil, let latest = live.segments.last(where: { $0.translation != nil }) {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    Text(latest.speakerLabel).font(.callout.weight(.semibold)).foregroundStyle(.quiet)
                    Text(latest.translation ?? "")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
        }
        .background(.regularMaterial)
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var status: some View {
        let time = MeetingFormat.duration(live.elapsed)
        switch live.phase {
        case .recording:
            Label("Recording \(time)", systemImage: "circle.fill").foregroundStyle(.recording).monospacedDigit()
        case .paused:
            Label("Paused \(time)", systemImage: "pause.fill").foregroundStyle(.quiet).monospacedDigit()
        case .starting: Text("Starting").foregroundStyle(.quiet)
        case .finishing: Text("Finishing").foregroundStyle(.quiet)
        case .idle: Text("No meeting").foregroundStyle(.quiet)
        }
    }
}
