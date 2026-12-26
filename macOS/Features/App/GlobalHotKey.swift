import Carbon

/// Asks for help from any app with Control-Option-Space. This needs no special permission.
@MainActor
final class GlobalHotKey {
    static let shared = GlobalHotKey()

    private var hotKey: EventHotKeyRef?
    private var action: (() -> Void)?

    func register(_ action: @escaping () -> Void) {
        guard hotKey == nil else { return }
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            // Carbon delivers application events on the main thread.
            MainActor.assumeIsolated { GlobalHotKey.shared.action?() }
            return noErr
        }, 1, &pressed, nil, nil)
        RegisterEventHotKey(
            UInt32(kVK_Space), UInt32(controlKey | optionKey), EventHotKeyID(signature: OSType(0x5342_5246), id: 1),
            GetApplicationEventTarget(), 0, &hotKey
        )
    }
}
