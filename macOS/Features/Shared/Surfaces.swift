import SwiftUI

extension View {
    /// The plain background of every page. The window's own color takes on the color of the desktop picture.
    func pageBackground() -> some View {
        background(Color(nsColor: .textBackgroundColor))
    }

    /// One rounded group of rows.
    func card() -> some View {
        background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)) }
    }
}

/// The one main action of a screen. It keeps its color when another app is in front, unlike the system's style.
struct MainActionStyle: ButtonStyle {
    var color = Color(nsColor: ReadableColor.color(0x0A5FD0))
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    static let record = MainActionStyle(color: Color(nsColor: ReadableColor.color(0xC4261D)))

    func makeBody(configuration: Configuration) -> some View {
        let isLarge = controlSize == .large
        let isSmall = controlSize == .small
        configuration.label
            .font(isLarge ? .title3.weight(.semibold) : isSmall ? .subheadline.weight(.medium) : .body.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, isLarge ? 20 : isSmall ? 9 : 12)
            .padding(.vertical, isLarge ? 10 : isSmall ? 2 : 4)
            .background(color, in: .rect(cornerRadius: isLarge ? 9 : 6))
            .brightness(configuration.isPressed ? -0.12 : 0)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.rect)
    }
}
