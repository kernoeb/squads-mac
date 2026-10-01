import SwiftUI

/// Colours for both appearances, kept in code so the app needs no asset catalog.
struct Theme: Equatable {
    let background: Color
    let text: Color
    let dim: Color
    let accent: Color
    let rule: Color
    /// Behind the chat list, so the two panes read as two surfaces.
    let panel: Color
    /// The wash a message row takes under the pointer. This is the only
    /// background a message ever has, so it has to read over the glass.
    let hover: Color
    /// Avatar tints, picked by author, so a busy chat is easy to scan.
    let marks: [Color]
    /// How much of `background` to wash over the blur. Dark needs more: light
    /// text over a bright wallpaper is the case that breaks first.
    let glassWash: Double

    static func of(_ scheme: ColorScheme) -> Theme {
        scheme == .dark ? .dark : .light
    }

    static let dark = Theme(
        background: Color(hex: 0x0F1115),
        text: Color(hex: 0xE6E8EC),
        dim: Color(hex: 0x8A909B),
        accent: Color(hex: 0x7AA2F7),
        rule: Color(hex: 0x232733),
        panel: Color(hex: 0x161922),
        hover: Color.white.opacity(0.055),
        marks: [
            Color(hex: 0x7AA2F7), Color(hex: 0x9ECE6A), Color(hex: 0xE0AF68),
            Color(hex: 0xBB9AF7), Color(hex: 0x7DCFFF), Color(hex: 0xF7768E),
        ],
        glassWash: 0.62
    )

    static let light = Theme(
        background: Color(hex: 0xFBFBFD),
        text: Color(hex: 0x14161A),
        dim: Color(hex: 0x6B7280),
        accent: Color(hex: 0x2B5FD9),
        rule: Color(hex: 0xE7E9EF),
        panel: Color(hex: 0xF2F3F7),
        hover: Color.black.opacity(0.045),
        marks: [
            Color(hex: 0x2B5FD9), Color(hex: 0x3F7A2E), Color(hex: 0xA1660C),
            Color(hex: 0x6D3FBF), Color(hex: 0x0F6E8C), Color(hex: 0xC0334A),
        ],
        glassWash: 0.45
    )
}

extension Theme {
    /// A stable tint for an author. Keyed on the MRI so a rename does not move
    /// the colour.
    func mark(for key: String) -> Color {
        var hash: UInt64 = 5381
        for byte in key.utf8 { hash = hash &* 33 &+ UInt64(byte) }
        return marks[Int(hash % UInt64(marks.count))]
    }
}

extension Theme {
    /// A colour a message asked for, as this theme can show it. A grey has no
    /// meaning beyond light or dark, and black on the dark theme cannot be
    /// read, so greys become the theme's own text or its dim tone.
    func legible(_ hex: UInt32) -> Color? {
        let channels = [hex >> 16 & 0xFF, hex >> 8 & 0xFF, hex & 0xFF].map(Int.init)
        guard channels.max()! - channels.min()! < 16 else { return Color(hex: hex) }
        let level = channels.reduce(0, +) / 3
        return (40...215).contains(level) ? dim : nil
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
