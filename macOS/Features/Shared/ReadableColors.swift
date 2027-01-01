import AppKit
import SwiftUI

/// Text colors with at least 4.5:1 contrast on the app's own backgrounds, in light and in dark mode.
/// The system's secondary grey and its orange, teal and blue are too faint for small text.
struct ReadableColor: Sendable {
    let light: UInt32
    let dark: UInt32

    static let quiet = ReadableColor(light: 0x5C5C61, dark: 0xA9A9AE)
    static let caution = ReadableColor(light: 0x8F4500, dark: 0xFFB340)
    static let good = ReadableColor(light: 0x1F7A34, dark: 0x5CD07A)
    static let recording = ReadableColor(light: 0xC4261D, dark: 0xFF7B73)
    static let translated = ReadableColor(light: 0x0B57C2, dark: 0x7DB8FF)

    var color: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            Self.color(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }

    /// For documents, which are always on white.
    var onPaper: NSColor { Self.color(light) }

    static func color(_ hex: UInt32) -> NSColor {
        func part(_ shift: UInt32) -> CGFloat { CGFloat((hex >> shift) & 0xFF) / 255 }
        return NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
    }

    /// The contrast of two colors as WCAG defines it, from 1 to 21.
    static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        func brightness(_ hex: UInt32) -> Double {
            zip([UInt32(16), 8, 0], [0.2126, 0.7152, 0.0722]).reduce(0) { sum, part in
                let value = Double((hex >> part.0) & 0xFF) / 255
                return sum + part.1 * (value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4))
            }
        }
        let (a, b) = (brightness(first), brightness(second))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

extension ShapeStyle where Self == Color {
    /// Details that matter less than the main text.
    static var quiet: Color { ReadableColor.quiet.color }
    /// Something needs the user's attention.
    static var caution: Color { ReadableColor.caution.color }
    /// Something works.
    static var good: Color { ReadableColor.good.color }
    /// Sidebrief is recording now.
    static var recording: Color { ReadableColor.recording.color }
    /// Text that was translated.
    static var translated: Color { ReadableColor.translated.color }
}
