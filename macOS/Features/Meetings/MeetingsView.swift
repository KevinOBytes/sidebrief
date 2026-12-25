import SwiftUI

/// Every saved meeting, with search.
struct MeetingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var spaceId = ""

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
        guard !query.isEmpty || !spaceId.isEmpty else { return model.meetings }
        return model.store.getMeetings(spaceId: spaceId.isEmpty ? nil : spaceId, query: query)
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
