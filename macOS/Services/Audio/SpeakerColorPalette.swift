import AppKit
import SwiftUI

/// Gives every speaker a color that stays the same on every screen and in exported documents.
public enum SpeakerColorPalette {
    public struct SpeakerColorTheme: Sendable {
        public let name: String
        let readable: ReadableColor
    }

    static let themes: [SpeakerColorTheme] = [
        SpeakerColorTheme(name: "Blue", readable: ReadableColor(light: 0x0A5FD0, dark: 0x6CB0FF)),
        SpeakerColorTheme(name: "Purple", readable: ReadableColor(light: 0x8A3AB9, dark: 0xCF96F0)),
        SpeakerColorTheme(name: "Teal", readable: ReadableColor(light: 0x0A6A72, dark: 0x5AC8D0)),
        SpeakerColorTheme(name: "Indigo", readable: ReadableColor(light: 0x4B48C4, dark: 0xA5A2FF)),
        SpeakerColorTheme(name: "Orange", readable: ReadableColor(light: 0x954500, dark: 0xFFB050)),
        SpeakerColorTheme(name: "Green", readable: ReadableColor(light: 0x1F7A34, dark: 0x5CD07A)),
        SpeakerColorTheme(name: "Pink", readable: ReadableColor(light: 0xB81E55, dark: 0xFF85AC)),
        SpeakerColorTheme(name: "Brown", readable: ReadableColor(light: 0x7D5A36, dark: 0xD0AC84))
    ]

    public static func color(for speaker: String) -> Color {
        theme(for: speaker).readable.color
    }

    /// For documents on white paper.
    public static func nsColor(for speaker: String) -> NSColor {
        theme(for: speaker).readable.onPaper
    }

    /// Blue is always the user. The others are chosen by name.
    public static func theme(for speaker: String) -> SpeakerColorTheme {
        let name = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.caseInsensitiveCompare("You") == .orderedSame { return themes[0] }
        let hash = name.utf8.reduce(UInt32(5_381)) { ($0 << 5) &+ $0 &+ UInt32($1) }
        return themes[1 + Int(hash % UInt32(themes.count - 1))]
    }
}
