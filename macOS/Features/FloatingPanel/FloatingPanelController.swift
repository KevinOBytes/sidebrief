import AppKit
import SwiftUI

/// Shows one small window above other apps, including full-screen ones.
@MainActor
final class FloatingPanelController {
    static let shared = FloatingPanelController()

    private lazy var panel: NSPanel = {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 420),
            styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        panel.title = "Sidebrief"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // Asks capture apps to leave the panel out. Newer ones can ignore this, so nothing in the app promises it.
        panel.sharingType = .none
        panel.minSize = NSSize(width: 320, height: 220)
        if !panel.setFrameUsingName("SidebriefPanel"), let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - 424, y: screen.maxY - 444))
        }
        panel.setFrameAutosaveName("SidebriefPanel")
        return panel
    }()

    func toggle(@ViewBuilder _ content: () -> some View) {
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.contentView = NSHostingView(rootView: content())
            panel.orderFrontRegardless()
        }
    }
}
