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
                Button("Help me answer", systemImage: "sparkles") { live.requestHelp() }
                    .buttonStyle(MainActionStyle())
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
                        LatestSuggestion(latest: card, size: scale.suggestionBodySize)
                    }
                    if live.suggestion == nil, live.pinnedSuggestion == nil {
                        Text(live.isActive
                            ? "A response appears when someone asks a question, and about every ten seconds while people talk."
                            : "There were no suggestions.")
                            .foregroundStyle(.quiet)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }

            Divider()
            ChatPane(shrinksWhenEmpty: true)
        }
        .background(Color.primary.opacity(0.04))
    }
}

/// The newest suggestion. It stays still while the pointer is on it, so it can't change while it is being read.
struct LatestSuggestion: View {
    let latest: SuggestionCard
    let size: CGFloat
    @State private var held: SuggestionCard?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let held, held.id != latest.id {
                Button("New suggestion ready", systemImage: "arrow.up") { self.held = latest }
                    .controlSize(.small)
            }
            SuggestionView(card: held ?? latest, size: size)
        }
        .contentShape(.rect)
        .onHover { isInside in held = isInside ? (held ?? latest) : nil }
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
                Text(card.detectedTopicOrQuestion).foregroundStyle(.quiet)
                Spacer()
                Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
                    live.pin(isPinned ? nil : card)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(isPinned ? "Unpin" : "Keep this one while new ones arrive")
            }

            option(card.primaryResponse, size: size + 1, weight: .medium)
            ForEach(card.alternatives) { option($0, size: size, weight: .regular) }

            if let note = card.uncertaintyNote {
                Label(note, systemImage: "questionmark.circle")
                    .font(.callout)
                    .foregroundStyle(.caution)
            }

            evidence("From your memory", card.evidenceQuotes.filter { $0.sourceUrl != nil })
            evidence("From this discussion", card.evidenceQuotes.filter { $0.sourceUrl == nil })
            if card.evidenceQuotes.isEmpty, card.evidenceCategory == .inference {
                Text("The model's own idea, without a source.").font(.callout).foregroundStyle(.quiet)
            }

            if !card.suggestedFollowUps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("You could ask").font(.callout.weight(.semibold)).foregroundStyle(.quiet)
                    ForEach(card.suggestedFollowUps, id: \.self) { Text($0) }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func option(_ response: SuggestionAlternative, size: CGFloat, weight: Font.Weight) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(response.label).font(.callout.weight(.semibold)).foregroundStyle(.quiet)
            Text(response.text)
                .font(.system(size: size, weight: weight))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(response.rationale ?? "")
        }
    }

    /// Quotes from memory carry the place they came from. Quotes from the meeting don't.
    @ViewBuilder
    private func evidence(_ title: String, _ quotes: [EvidenceQuote]) -> some View {
        if !quotes.isEmpty {
            DisclosureGroup(title) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(quotes) { quote in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(quote.sourceTitle).fontWeight(.semibold)
                            Text("\u{201C}\(quote.snippet)\u{201D}").foregroundStyle(.quiet)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
            .font(.callout)
        }
    }
}

struct ChatPane: View {
    @EnvironmentObject private var live: LiveMeeting
    /// Leaves the room to the suggestions until there is a conversation to show.
    var shrinksWhenEmpty = false
    @State private var question = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if shrinksWhenEmpty, live.chat.isEmpty {
                hint.frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], 16)
            } else {
                conversation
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
            .padding(16)
        }
    }

    private var hint: some View {
        Text("Ask about what was said, or about your notes and past AI sessions.").foregroundStyle(.quiet)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if live.chat.isEmpty { hint }
                    ForEach(live.chat) { message in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(message.sender == .user ? "You asked" : "Answer")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.quiet)
                            Text(message.text).textSelection(.enabled)
                        }
                        .id(message.id)
                    }
                    if live.isAnswering { ProgressView().controlSize(.small).accessibilityLabel("Answering") }
                    if let error = live.chatError {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.caution)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .onChange(of: live.chat.count) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: live.chatError) { proxy.scrollTo("end", anchor: .bottom) }
        }
        .frame(maxHeight: shrinksWhenEmpty ? 280 : .infinity)
    }

    private func send() {
        guard !live.isAnswering, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        live.ask(question)
        question = ""
        isFocused = true
    }
}
