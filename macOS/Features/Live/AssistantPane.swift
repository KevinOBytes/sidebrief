import SwiftUI

/// Suggestions above, questions below.
struct AssistantPane: View {
    @EnvironmentObject private var live: LiveMeeting
    @AppStorage("live_text_scale_preference") private var scale = TextScalePreference.regular

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Suggested response").font(.headline)
                if live.isSuggesting { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                Spacer()
                Button("Help me answer") { live.requestHelp() }
                    .disabled(live.phase != .recording && live.phase != .paused)
                    .help("Control-Option-Space, from any app")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if let problem = live.problems[.suggestions] {
                NoticeRow(text: problem)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let pinned = live.pinnedSuggestion {
                        SuggestionView(card: pinned, size: scale.suggestionBodySize)
                    }
                    if let card = live.suggestion, card.id != live.pinnedSuggestion?.id {
                        if live.pinnedSuggestion != nil { Divider() }
                        SuggestionView(card: card, size: scale.suggestionBodySize)
                    }
                    if live.suggestion == nil, live.pinnedSuggestion == nil {
                        Text(live.isActive
                            ? "A response appears when someone asks a question, and about every ten seconds while people talk."
                            : "There were no suggestions.")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }

            Divider()
            ChatPane().frame(minHeight: 160, idealHeight: 240, maxHeight: 320)
        }
        .background(.background.secondary)
    }
}

struct SuggestionView: View {
    @EnvironmentObject private var live: LiveMeeting
    let card: SuggestionCard
    let size: CGFloat

    private var isPinned: Bool { live.pinnedSuggestion?.id == card.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.detectedTopicOrQuestion).foregroundStyle(.secondary)
                Spacer()
                Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
                    live.pin(isPinned ? nil : card)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(isPinned ? "Unpin" : "Keep this one while new ones arrive")
            }

            response(card.primaryResponse, size: size + 1, weight: .medium)

            ForEach(card.alternatives) { alternative in
                VStack(alignment: .leading, spacing: 4) {
                    Text(alternative.label).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                    response(alternative, size: size, weight: .regular)
                }
            }

            if let note = card.uncertaintyNote {
                Label(note, systemImage: "questionmark.circle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if !card.evidenceQuotes.isEmpty {
                DisclosureGroup(card.evidenceCategory == .supportedBySource ? "From your memory" : "From this discussion") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(card.evidenceQuotes) { quote in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(quote.sourceTitle).fontWeight(.semibold)
                                Text("\u{201C}\(quote.snippet)\u{201D}").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
                .font(.callout)
            } else if card.evidenceCategory == .inference {
                Text("The model's own idea, without a source.").font(.callout).foregroundStyle(.secondary)
            }

            ForEach(card.suggestedFollowUps, id: \.self) { question in
                Label(question, systemImage: "arrow.turn.down.right").font(.callout)
            }
        }
        .textSelection(.enabled)
    }

    private func response(_ response: SuggestionAlternative, size: CGFloat, weight: Font.Weight) -> some View {
        Text(response.text)
            .font(.system(size: size, weight: weight))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .help(response.rationale ?? "")
    }
}

struct ChatPane: View {
    @EnvironmentObject private var live: LiveMeeting
    @State private var question = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if live.chat.isEmpty {
                            Text("Ask about what was said, or about your notes and past AI sessions.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(live.chat) { message in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(message.sender == .user ? "You asked" : "Answer")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(message.text).textSelection(.enabled)
                            }
                            .id(message.id)
                        }
                        if live.isAnswering { ProgressView().controlSize(.small).accessibilityLabel("Answering") }
                        if let error = live.chatError {
                            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
                .onChange(of: live.chat.count) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: live.chatError) { proxy.scrollTo("end", anchor: .bottom) }
            }
            HStack {
                TextField("Ask a question", text: $question, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFocused)
                    .onSubmit(send)
                Button("Ask", action: send)
                    .disabled(live.isAnswering || live.meeting == nil || question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(12)
        }
    }

    private func send() {
        guard !live.isAnswering, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        live.ask(question)
        question = ""
        isFocused = true
    }
}
