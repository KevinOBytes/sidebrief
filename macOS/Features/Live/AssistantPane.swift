import SwiftUI

/// Suggestions above, questions below.
struct AssistantPane: View {
    @EnvironmentObject private var live: LiveMeeting
    @ObservedObject private var hotKey = GlobalHotKey.shared
    @AppStorage("live_text_scale_preference") private var scale = TextScalePreference.regular

    /// What to expect while there is no suggestion yet.
    static func waiting(_ live: LiveMeeting) -> String {
        if live.suggestionsArePaused { return "Suggestions are paused. Help me answer still works." }
        if live.isOverLimit || AppSettings().suggestionInterval == 0 { return "Press Help me answer when you want a response." }
        return "A response appears when someone asks a question, and regularly while people talk."
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Suggested response").font(.headline)
                if live.isSuggesting { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                Spacer()
                PauseSuggestions().labelStyle(.iconOnly).buttonStyle(.borderless)
                Button("Help me answer", systemImage: "sparkles") { live.requestHelp() }
                    .buttonStyle(MainActionStyle())
                    .disabled(live.phase != .recording && live.phase != .paused)
                    .help("\(hotKey.shortcut.name), from any app")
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
                        Text(live.isActive ? Self.waiting(live) : "There were no suggestions.")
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

/// Stops and starts the suggestions that come by themselves. The recording goes on.
struct PauseSuggestions: View {
    @EnvironmentObject private var live: LiveMeeting

    var body: some View {
        Button(
            live.suggestionsArePaused ? "Resume suggestions" : "Pause suggestions",
            systemImage: live.suggestionsArePaused ? "play.circle" : "pause.circle"
        ) { live.pauseSuggestions(!live.suggestionsArePaused) }
            .disabled(!live.isActive)
            .help(live.suggestionsArePaused ? "Resume suggestions" : "Pause suggestions. The recording goes on.")
    }
}

/// Decides when a new suggestion may take the place of the one on the screen, so that text doesn't change while it is read.
enum ReadingTime {
    /// How long the new card still has to wait.
    static func left(before new: SuggestionCard, replaces shown: SuggestionCard, shownFor seconds: TimeInterval) -> TimeInterval {
        switch new.triggerReason {
        case _ where new.id == shown.id: 0
        // The user asked for this one.
        case .shortcut: 0
        case .question, .decision, .chat: max(0, 8 - seconds)
        case .cadence: max(0, 20 - seconds)
        }
    }
}

/// The newest suggestion, once there was time to read the one before. It also stays still while the pointer is on it.
struct LatestSuggestion: View {
    let latest: SuggestionCard
    let size: CGFloat
    @State private var shown: SuggestionCard?
    @State private var shownSince = Date()
    @State private var isPointerInside = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let shown, shown.id != latest.id {
                Button("New suggestion ready", systemImage: "arrow.up") { show(latest) }
                    .controlSize(.small)
            }
            SuggestionView(card: shown ?? latest, size: size)
        }
        .contentShape(.rect)
        .onHover { isPointerInside = $0 }
        .onChange(of: latest, initial: true) {
            // The rest of the same card belongs to what is being read.
            if shown == nil || latest.triggerReason == .shortcut {
                show(latest)
            } else if shown?.id == latest.id {
                shown = latest
            }
        }
        .task(id: "\(latest.id) \(isPointerInside)") {
            guard !isPointerInside, let shown, shown.id != latest.id else { return }
            let wait = ReadingTime.left(before: latest, replaces: shown, shownFor: Date().timeIntervalSince(shownSince))
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { show(latest) }
        }
    }

    private func show(_ card: SuggestionCard) {
        if shown?.id != card.id { shownSince = Date() }
        shown = card
    }
}

/// One response to say, big enough to read at a glance. Everything else opens when it is wanted.
struct SuggestionView: View {
    @EnvironmentObject private var live: LiveMeeting
    let card: SuggestionCard
    let size: CGFloat
    @State private var showsMore = false

    private var isPinned: Bool { live.pinnedSuggestion?.id == card.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.detectedTopicOrQuestion).foregroundStyle(.quiet).lineLimit(2)
                Spacer()
                Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
                    live.pin(isPinned ? nil : card)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(isPinned ? "Unpin" : "Keep this one while new ones arrive")
            }

            words(card.primaryResponse, size: size + 3, weight: .medium)

            if let note = card.uncertaintyNote {
                Label(note, systemImage: "questionmark.circle")
                    .font(.callout)
                    .foregroundStyle(.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(basis).font(.callout).foregroundStyle(.quiet).lineLimit(2)

            if hasMore {
                DisclosureGroup("More", isExpanded: $showsMore) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(card.alternatives) { option in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(option.label).font(.callout.weight(.semibold)).foregroundStyle(.quiet)
                                words(option, size: size, weight: .regular)
                            }
                        }
                        if !card.suggestedFollowUps.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("You could ask").font(.callout.weight(.semibold)).foregroundStyle(.quiet)
                                ForEach(card.suggestedFollowUps, id: \.self) { Text($0) }
                            }
                        }
                        evidence("From your memory", card.evidenceQuotes.filter { $0.sourceUrl != nil })
                        evidence("From this discussion", card.evidenceQuotes.filter { $0.sourceUrl == nil })
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                }
            }
        }
        .textSelection(.enabled)
    }

    private var hasMore: Bool {
        !card.alternatives.isEmpty || !card.suggestedFollowUps.isEmpty || !card.evidenceQuotes.isEmpty
    }

    /// What the response rests on, in one line.
    private var basis: String {
        let sources = card.evidenceQuotes.filter { $0.sourceUrl != nil }.map(\.sourceTitle)
        if let first = sources.first {
            let others = Set(sources).count - 1
            return "From \(first)" + (others > 0 ? " and \(others) more" : "")
        }
        return card.evidenceQuotes.isEmpty ? "The model's own idea, without a source." : "From this discussion"
    }

    private func words(_ response: SuggestionAlternative, size: CGFloat, weight: Font.Weight) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(response.text)
                .font(.system(size: size, weight: weight))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(response.rationale ?? "")
            if let translation = response.translation {
                Text(translation)
                    .font(.system(size: size - 2))
                    .foregroundStyle(.translated)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Translation: \(translation)")
            }
        }
    }

    /// Quotes from memory carry the place they came from. Quotes from the meeting don't.
    @ViewBuilder
    private func evidence(_ title: String, _ quotes: [EvidenceQuote]) -> some View {
        if !quotes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).fontWeight(.semibold).foregroundStyle(.quiet)
                ForEach(quotes) { quote in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(quote.sourceTitle).fontWeight(.medium)
                        Text("\u{201C}\(quote.snippet)\u{201D}").foregroundStyle(.quiet)
                    }
                }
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
                    if let partial = live.partialAnswer {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Answer").font(.callout.weight(.semibold)).foregroundStyle(.quiet)
                            Text(partial)
                        }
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
            .onChange(of: live.partialAnswer) { proxy.scrollTo("end", anchor: .bottom) }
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
