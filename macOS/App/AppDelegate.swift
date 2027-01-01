import AppKit
import SidebriefCore

/// Keeps a recording safe from the window's close button and from Quit.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Without this, closing the only window quits the app, in the middle of a meeting too.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let live = AppModel.shared.live
        guard live.isActive else { return .terminateNow }
        Task {
            // Stopping saves the last words. A service that doesn't answer must not keep the app open forever.
            let deadline = ContinuousClock.now + .seconds(45)
            while live.isActive, ContinuousClock.now < deadline {
                await live.stop()
                try? await Task.sleep(for: .milliseconds(200))
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
