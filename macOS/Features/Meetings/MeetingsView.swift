import SwiftUI

/// Every saved meeting, with search.
struct MeetingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var spaceId = ""
    @State private var isAsking = false
    /// What the search found, or nil until it has run.
    @State private var found: [Meeting]?

    private struct Search: Equatable {
        let query: String
        let spaceId: String
        /// Changes when a meeting is added, renamed or deleted.
        let titles: [String]
    }

    var body: some View {
        Group {
            if model.meetings.isEmpty {
                ContentUnavailableView {
                    Label("No meetings yet", systemImage: "clock")
                } description: {
                    Text("The meetings you record appear here, with their transcript, summary and recording.")
                } actions: {
                    Button("Start a meeting") { model.section = .live }.buttonStyle(MainActionStyle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                split.searchable(text: $query, prompt: "Titles, words and summaries")
            }
        }
        .navigationTitle("Meetings")
        .task(id: Search(query: query, spaceId: spaceId, titles: model.meetings.map(\.title))) { await search() }
        .onAppear {
            model.reloadMeetings()
            if model.selectedMeetingId == nil { model.selectedMeetingId = model.meetings.first?.id }
        }
    }

    private var split: some View {
        HSplitView {
            VStack(spacing: 0) {
                if model.spaces.count > 1 {
                    Picker("Space", selection: $spaceId) {
                        Text("All spaces").tag("")
                        ForEach(model.spaces) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .padding(12)
                }
                list
                Divider()
                Button("Ask your meetings", systemImage: "questionmark.bubble") { isAsking = true }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.primary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .sheet(isPresented: $isAsking) {
                // Meetings of different spaces are never mixed, so "All spaces" means the active one here.
                AskMeetingsView(space: model.spaces.first { $0.id == spaceId } ?? model.activeSpace)
            }
            .frame(minWidth: 220, idealWidth: 270, maxWidth: 380, maxHeight: .infinity)

            Group {
                if let meeting = model.meetings.first(where: { $0.id == model.selectedMeetingId }) {
                    MeetingDetailView(meeting: meeting).id(meeting.id)
                } else {
                    ContentUnavailableView("Choose a meeting", systemImage: "clock")
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var shown: [Meeting] {
        query.isEmpty && spaceId.isEmpty ? model.meetings : found ?? model.meetings
    }

    /// Searches once typing pauses, away from the main thread.
    private func search() async {
        guard !query.isEmpty || !spaceId.isEmpty else { return found = nil }
        if !query.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled else { return }
        let (store, words, space) = (model.store, query, spaceId)
        let result = await Task.detached { store.getMeetings(spaceId: space.isEmpty ? nil : space, query: words) }.value
        if !Task.isCancelled { found = result }
    }

    private var list: some View {
        List(shown, selection: $model.selectedMeetingId) { meeting in
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title).lineLimit(2)
                HStack {
                    Text((meeting.actualStartTime ?? meeting.createdAt).formatted(date: .abbreviated, time: .shortened))
                    Spacer()
                    if let length = meeting.length { Text(length).monospacedDigit() }
                }
                .font(.callout)
                .foregroundStyle(.quiet)
            }
            .padding(.vertical, 3)
            .tag(meeting.id)
        }
        .overlay {
            if shown.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No meetings yet", systemImage: "clock")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }
}
