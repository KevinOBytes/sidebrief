import SwiftUI

public struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var live: LiveMeeting
    @AppStorage(SettingsKey.hasCompletedOnboarding) private var hasCompletedOnboarding = false

    public init() {}

    public var body: some View {
        Group {
            if hasCompletedOnboarding {
                NavigationSplitView {
                    sidebar.navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
                } detail: {
                    page.pageBackground()
                }
            } else {
                // Part of the window and not a sheet, because a sheet turns the window's close button off.
                OnboardingView { hasCompletedOnboarding = true }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .pageBackground()
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .task { GlobalHotKey.shared.register { model.requestHelp() } }
    }

    @ViewBuilder
    private var page: some View {
        switch model.section {
        case .live: LiveMeetingView()
        case .meetings: MeetingsView()
        case .memory: MemoryView()
        case .people: PeopleView(voices: model.voices)
        }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { Optional(model.section) }, set: { model.section = $0 ?? model.section })) {
            Group {
                Label("Live meeting", systemImage: live.isActive ? "record.circle.fill" : "waveform")
                    .foregroundStyle(live.isActive ? AnyShapeStyle(.recording) : AnyShapeStyle(.primary))
                    .tag(AppModel.Section.live)
                Label("Meetings", systemImage: "clock").tag(AppModel.Section.meetings)
                Label("Memory", systemImage: "books.vertical").tag(AppModel.Section.memory)
                Label("People", systemImage: "person.2").tag(AppModel.Section.people)
            }
            // The accent color is hard to see on a dark sidebar.
            .listItemTint(.monochrome)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                if model.spaces.count > 1 { SpacePicker() }
                SettingsLink { Label("Settings", systemImage: "gearshape").contentShape(.rect) }
                    .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 22)
            .padding(.trailing, 14)
            .padding(.vertical, 14)
        }
    }
}

/// Chooses the space that new meetings and saved facts belong to.
struct SpacePicker: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var live: LiveMeeting

    var body: some View {
        Picker("Space", selection: Binding(
            get: { model.activeSpace.id },
            set: { id in model.spaces.first { $0.id == id }.map(model.activate) }
        )) {
            ForEach(model.spaces) { Text($0.name).tag($0.id) }
        }
        .labelsHidden()
        .disabled(live.isActive)
        .help(live.isActive ? "The space can't change during a meeting" : "New meetings go into this space")
    }
}
