import SwiftUI

/// The small window that stays above the call.
struct FloatingAssistantView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var live: LiveMeeting
    @AppStorage("live_text_scale_preference") private var scale = TextScalePreference.regular
    @State private var showsQuestions = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(live.isActive ? MeetingFormat.duration(live.elapsed) : "No meeting")
                    .monospacedDigit()
                    .foregroundStyle(live.phase == .recording ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                if live.isSuggesting { ProgressView().controlSize(.small) }
                Spacer()
                Toggle("Ask", systemImage: "text.bubble", isOn: $showsQuestions).help("Ask a question")
                Button("Help me answer", systemImage: "sparkles") { live.requestHelp() }
                    .help("Help me answer")
                Button("Close", systemImage: "xmark") { model.toggleFloatingPanel() }
            }
            .labelStyle(.iconOnly)
            .toggleStyle(.button)
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()

            ForEach([MeetingProblem.microphone, .systemAudio, .transcription, .suggestions], id: \.self) { problem in
                if let text = live.problems[problem] { NoticeRow(text: text) }
            }

            if showsQuestions {
                ChatPane()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let card = live.pinnedSuggestion ?? live.suggestion {
                            SuggestionView(card: card, size: scale.suggestionBodySize)
                        } else {
                            Text(live.isActive ? "Listening" : "Start a meeting to get suggestions here.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
            }

            if live.translationLanguage != nil, let latest = live.segments.last(where: { $0.translation != nil }) {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    Text(latest.speakerLabel).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                    Text(latest.translation ?? "")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
        }
        .background(.regularMaterial)
        .ignoresSafeArea()
    }
}
