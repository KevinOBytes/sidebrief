import SwiftUI

/// Finds the lines that contain some words, in the original or in the translation.
enum TranscriptSearch {
    static func matches(for query: String, in segments: [TranscriptSegment]) -> [String] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return segments.filter { segment in
            segment.text.localizedStandardContains(query) || segment.translation?.localizedStandardContains(query) == true
        }.map(\.id)
    }

    /// The text with every match marked.
    static func marked(_ text: String, query: String) -> AttributedString {
        var result = AttributedString(text)
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return result }
        var rest = text.startIndex..<text.endIndex
        while let found = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: rest) {
            if let marked = Range(found, in: result) {
                result[marked].swiftUI.backgroundColor = Color.yellow
                result[marked].swiftUI.foregroundColor = Color.black
            }
            // A match can be empty in rare scripts, and the search must still move on.
            rest = (found.isEmpty ? text.index(after: found.lowerBound) : found.upperBound)..<text.endIndex
            if rest.isEmpty { break }
        }
        return result
    }
}

/// The transcript of a running or a saved meeting, with search.
struct TranscriptList: View {
    let segments: [TranscriptSegment]
    let size: CGFloat
    /// Keeps the newest line in view while the meeting runs.
    var follows = false
    @Binding var isFinding: Bool
    let onRename: (String) -> Void
    var onSelect: ((TranscriptSegment) -> Void)?
    var onCorrect: ((TranscriptSegment) -> Void)?

    @State private var query = ""
    @State private var current = 0
    @State private var isAtEnd = true
    @FocusState private var isSearchFocused: Bool

    private var searched: String { isFinding ? query : "" }
    private var matches: [String] { TranscriptSearch.matches(for: searched, in: segments) }

    var body: some View {
        let matches = self.matches
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if isFinding {
                    findBar(matches, proxy)
                    Divider()
                }
                list(matches, proxy)
            }
            .onChange(of: query) {
                current = 0
                show(self.matches, proxy)
            }
        }
        .onChange(of: isFinding, initial: true) { if isFinding { isSearchFocused = true } }
    }

    private func list(_ matches: [String], _ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                    TranscriptRow(
                        segment: segment,
                        showsSpeaker: index == 0 || segments[index - 1].speakerLabel != segment.speakerLabel,
                        size: size,
                        query: searched,
                        isCurrentMatch: matches.indices.contains(current) && matches[current] == segment.id,
                        onRename: onRename,
                        onSelect: onSelect.map { select in { select(segment) } }
                    )
                    .contextMenu {
                        if let onCorrect, !segment.isProvisional { Button("Correct this line") { onCorrect(segment) } }
                    }
                }
                Color.clear.frame(height: 1).id("end")
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 60
        } action: { _, atEnd in
            isAtEnd = atEnd
        }
        .onChange(of: segments) {
            // Someone who is reading a search result must not be moved away from it.
            if follows, isAtEnd, searched.isEmpty { proxy.scrollTo("end", anchor: .bottom) }
        }
        .overlay(alignment: .bottom) {
            if follows, !isAtEnd, searched.isEmpty {
                Button("Latest", systemImage: "arrow.down") {
                    withAnimation { proxy.scrollTo("end", anchor: .bottom) }
                }
                .buttonStyle(.borderedProminent)
                .padding(12)
            }
        }
    }

    private func findBar(_ matches: [String], _ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 8) {
            TextField("Find in this transcript", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($isSearchFocused)
                .onSubmit { move(1, matches, proxy) }
                .onExitCommand { isFinding = false }
            if !query.isEmpty {
                Text(matches.isEmpty ? "Not found" : "\(min(current, matches.count - 1) + 1) of \(matches.count)")
                    .monospacedDigit()
                    .foregroundStyle(.quiet)
            }
            Button { move(-1, matches, proxy) } label: { Image(systemName: "chevron.up").frame(height: 16) }
                .accessibilityLabel("Previous")
                .help("Previous")
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(matches.isEmpty)
            Button { move(1, matches, proxy) } label: { Image(systemName: "chevron.down").frame(height: 16) }
                .accessibilityLabel("Next")
                .help("Next")
                .keyboardShortcut("g")
                .disabled(matches.isEmpty)
            Button("Done") { isFinding = false }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func move(_ step: Int, _ matches: [String], _ proxy: ScrollViewProxy) {
        guard !matches.isEmpty else { return }
        current = (current + step + matches.count) % matches.count
        show(matches, proxy)
    }

    private func show(_ matches: [String], _ proxy: ScrollViewProxy) {
        guard matches.indices.contains(current) else { return }
        withAnimation { proxy.scrollTo(matches[current], anchor: .center) }
    }
}
