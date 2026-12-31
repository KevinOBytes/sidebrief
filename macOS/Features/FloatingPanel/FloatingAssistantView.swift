import SwiftUI

/// The small window that stays above the call.
struct FloatingAssistantView: View {
    @EnvironmentObject private var live: LiveMeeting
    @AppStorage("live_text_scale_preference") private var scale = TextScalePreference.regular
    @State private var showsQuestions = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                status
                if live.isSuggesting { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                Spacer()
                PauseSuggestions().labelStyle(.iconOnly)
                Button("Help me answer") { live.requestHelp() }
                    .buttonStyle(MainActionStyle())
                    .disabled(!live.isActive)
                Toggle("Ask", isOn: $showsQuestions).toggleStyle(.button).help("Ask a question")
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ForEach([MeetingProblem.microphone, .systemAudio, .transcription, .suggestions, .spending, .translation, .memory], id: \.self) { problem in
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
                            Text(live.isActive ? AssistantPane.waiting(live) : "Start a meeting to get suggestions here.")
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
        .pageBackground()
    }

    @ViewBuilder
    private var status: some View {
        switch live.phase {
        case .recording:
            TimedLabel(meters: live.meters, title: "Recording", icon: "circle.fill").foregroundStyle(.recording)
        case .paused:
            TimedLabel(meters: live.meters, title: "Paused", icon: "pause.fill").foregroundStyle(.quiet)
        case .starting: Text("Starting").foregroundStyle(.quiet)
        case .finishing: Text("Finishing").foregroundStyle(.quiet)
        case .idle: Text("No meeting").foregroundStyle(.quiet)
        }
    }
}

/// Observes only the meters, so that the suggestions aren't drawn again every second.
private struct TimedLabel: View {
    @ObservedObject var meters: LiveMeters
    let title: String
    let icon: String

    var body: some View {
        Label("\(title) \(MeetingFormat.duration(meters.elapsed))", systemImage: icon).monospacedDigit()
    }
}
