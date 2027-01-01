import AppKit
import Carbon

/// A key with its modifiers, as the user sees it and as macOS needs it.
struct KeyShortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    /// Carbon's modifier flags.
    var modifiers: UInt32
    /// The key's name when it was chosen, because a key code alone depends on the keyboard.
    var keyName: String

    static let standard = KeyShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), keyName: "Space")

    var name: String {
        let parts = [(controlKey, "Control"), (optionKey, "Option"), (shiftKey, "Shift"), (cmdKey, "Command")]
            .filter { modifiers & UInt32($0.0) != 0 }.map(\.1)
        return (parts + [keyName]).joined(separator: "-")
    }

    init(keyCode: UInt32, modifiers: UInt32, keyName: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyName = keyName
    }

    /// Nil for keys that would get in the way of typing: a shortcut needs Control, Option or Command.
    init?(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) {
        let carbon = [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)]
            .reduce(0) { flags.contains($1.0) ? $0 | $1.1 : $0 }
        guard carbon & (controlKey | optionKey | cmdKey) != 0 else { return nil }
        let special = [
            kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_LeftArrow: "Left", kVK_RightArrow: "Right",
            kVK_UpArrow: "Up", kVK_DownArrow: "Down", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
            kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"
        ]
        let typed = characters?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        guard let name = special[Int(keyCode)] ?? (typed.isEmpty ? nil : typed) else { return nil }
        self.init(keyCode: UInt32(keyCode), modifiers: UInt32(carbon), keyName: name)
    }
}

/// Asks for help from any app with a shortcut the user can change. This needs no special permission.
@MainActor
final class GlobalHotKey: ObservableObject {
    static let shared = GlobalHotKey()

    @Published private(set) var shortcut: KeyShortcut
    /// Why the shortcut doesn't work, or nil.
    @Published private(set) var problem: String?

    private var hotKey: EventHotKeyRef?
    private var action: (() -> Void)?
    private let defaults: UserDefaults
    private static let key = "help_shortcut"

    init(defaults: UserDefaults = AppDataLocation.defaults) {
        self.defaults = defaults
        shortcut = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(KeyShortcut.self, from: $0) } ?? .standard
    }

    func register(_ action: @escaping () -> Void) {
        guard self.action == nil else { return }
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            // Carbon delivers application events on the main thread.
            MainActor.assumeIsolated { GlobalHotKey.shared.action?() }
            return noErr
        }, 1, &pressed, nil, nil)
        turnOn()
    }

    func change(to new: KeyShortcut) {
        shortcut = new
        defaults.set(try? JSONEncoder().encode(new), forKey: Self.key)
        if action != nil { turnOn() }
    }

    /// Lets the keys through while the user picks a new shortcut.
    func turnOff() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    func turnOn() {
        turnOff()
        guard action != nil else { return }
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: OSType(0x5342_5246), id: 1),
            GetApplicationEventTarget(), 0, &hotKey
        )
        problem = status == noErr ? nil : "macOS didn't accept \(shortcut.name). Another app may use it. Choose other keys."
    }
}
