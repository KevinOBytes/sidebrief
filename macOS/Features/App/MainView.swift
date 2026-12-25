import SwiftUI

public struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var live: LiveMeeting
    @AppStorage(SettingsKey.hasCompletedOnboarding) private var hasCompletedOnboarding = false

    public init() {}

    public var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            switch model.section {
            case .live: LiveMeetingView()
            case .meetings: MeetingsView()
            case .memory: MemoryView()
            case .people: PeopleView()
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .sheet(isPresented: .constant(!hasCompletedOnboarding)) {
            OnboardingView { hasCompletedOnboarding = true }
        }
        .task { GlobalHotKey.shared.register { live.requestHelp() } }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { Optional(model.section) }, set: { model.section = $0 ?? model.section })) {
            Label("Live meeting", systemImage: live.isActive ? "record.circle.fill" : "waveform")
                .foregroundStyle(live.isActive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .tag(AppModel.Section.live)
            Label("Meetings", systemImage: "clock").tag(AppModel.Section.meetings)
            Label("Memory", systemImage: "books.vertical").tag(AppModel.Section.memory)
            Label("People", systemImage: "person.2").tag(AppModel.Section.people)
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                SpacePicker().frame(maxWidth: .infinity, alignment: .leading)
                SettingsLink { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("Settings")
            }
            .padding(12)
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
