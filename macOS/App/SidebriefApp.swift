import SidebriefCore
import SwiftUI

/// Turns on live data before SwiftUI creates the app, whose properties open the database.
@main
enum SidebriefLauncher {
    @MainActor
    static func main() {
        AppDataLocation.useLiveData()
        SidebriefApp.main()
    }
}

struct SidebriefApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared
    @StateObject private var live = AppModel.shared.live
    @StateObject private var memory = AppModel.shared.memory
    @ObservedObject private var updates = UpdateCheckerService.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Sidebrief", id: "main") {
            MainView()
                .environmentObject(model)
                .environmentObject(live)
                .environmentObject(memory)
                .sheet(isPresented: $updates.isPresentingUpdateSheet) { SoftwareUpdateSheet() }
                .onOpenURL { _ = LicenseManager.shared.handleActivationUrl($0) }
        }
        .defaultSize(width: 1_160, height: 760)
        .commands { meetingCommands }

        MenuBarExtra {
            menuBarItems
        } label: {
            Image(systemName: live.phase == .recording ? "record.circle.fill" : "waveform.circle")
                .accessibilityLabel(live.phase == .recording ? "Sidebrief is recording" : "Sidebrief")
        }

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(live)
                .environmentObject(memory)
        }
    }

    private var meetingCommands: some Commands {
        CommandMenu("Meeting") {
            Button("Start recording") {
                openWindow(id: "main")
                model.startMeeting()
            }
            .keyboardShortcut("r")
            .disabled(live.isActive)
            pauseButton.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Stop recording") { model.stopMeeting() }
                .keyboardShortcut(".")
                .disabled(live.phase != .recording && live.phase != .paused)
            Divider()
            Button("Help me answer") { model.requestHelp() }
                .disabled(live.phase != .recording && live.phase != .paused)
            Button("Show or hide the floating panel") { model.toggleFloatingPanel() }
                .keyboardShortcut("h", modifiers: [.command, .option])
        }
    }

    private var pauseButton: some View {
        Button(live.phase == .paused ? "Resume recording" : "Pause recording") {
            live.phase == .paused ? live.resume() : live.pause()
        }
        .disabled(live.phase != .recording && live.phase != .paused)
    }

    @ViewBuilder
    private var menuBarItems: some View {
        if live.isActive {
            Text(live.meeting?.title ?? "")
            pauseButton
            Button("Stop recording") { model.stopMeeting() }
                .disabled(live.phase != .recording && live.phase != .paused)
        } else {
            Button("Start recording in \(model.activeSpace.name)") {
                openWindow(id: "main")
                model.startMeeting()
            }
        }
        Divider()
        Button("Help me answer") { model.requestHelp() }.disabled(!live.isActive)
        Button("Show or hide the floating panel") { model.toggleFloatingPanel() }
        Divider()
        Button("Open Sidebrief") {
            openWindow(id: "main")
            NSApplication.shared.activate()
        }
        SettingsLink()
        Divider()
        Button("Quit Sidebrief") { NSApplication.shared.terminate(nil) }
    }
}
