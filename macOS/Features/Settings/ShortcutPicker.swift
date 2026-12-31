import SwiftUI

/// Shows the shortcut for help, and takes the next keys that are pressed as the new one.
struct ShortcutPicker: View {
    @ObservedObject private var hotKey = GlobalHotKey.shared
    @State private var monitor: Any?

    var body: some View {
        LabeledContent {
            HStack {
                if hotKey.shortcut != .standard {
                    Button("Reset") {
                        stop()
                        hotKey.change(to: .standard)
                    }
                }
                Button(monitor == nil ? hotKey.shortcut.name : "Press the new keys") { monitor == nil ? listen() : stop() }
                    .accessibilityLabel(monitor == nil ? "Change the shortcut, now \(hotKey.shortcut.name)" : "Cancel")
            }
        } label: {
            Text("Shortcut for \u{201C}Help me answer\u{201D}")
            if let problem = hotKey.problem { Text(problem).foregroundStyle(.caution) }
        }
        .onDisappear(perform: stop)
    }

    private func listen() {
        hotKey.turnOff()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stop()
            } else if let new = KeyShortcut(keyCode: event.keyCode, flags: event.modifierFlags, characters: event.charactersIgnoringModifiers) {
                hotKey.change(to: new)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        hotKey.turnOn()
    }
}
