import AppKit
import SwiftUI

/// Shows one small window above other apps, including full-screen ones.
@MainActor
final class FloatingPanelController {
    static let shared = FloatingPanelController()

    private lazy var panel = Self.makePanel()

    static func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 420),
            styleMask: [.nonactivatingPanel, .utilityWindow, .titled, .closable, .resizable],
            backing: .buffered,
            defer: true
        )
        panel.title = "Sidebrief"
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // Asks capture apps to leave the panel out. Newer ones can ignore this, so nothing in the app promises it.
        panel.sharingType = .none
        panel.contentMinSize = NSSize(width: 360, height: 220)
        if !panel.setFrameUsingName("SidebriefPanel"), let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - 424, y: screen.maxY - 444))
        }
        panel.setFrameAutosaveName("SidebriefPanel")
        return panel
    }

    var isVisible: Bool { panel.isVisible }

    /// Doesn't take the keyboard away from the app the user is in.
    func show(@ViewBuilder _ content: () -> some View) {
        guard !panel.isVisible else { return }
        panel.contentView = NSHostingView(rootView: content())
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }
}
