import AppKit

struct SnipTheme {
    let isDark: Bool
    let canvasBg: NSColor
    let toolbarBg: NSColor
    let controlHover: NSColor
    let controlActive: NSColor
    let textPrimary: NSColor
    let textSecondary: NSColor
    let borderHairline: NSColor
    let accent: NSColor
    let statusBg: NSColor

    static func current(for appearance: NSAppearance? = nil) -> SnipTheme {
        let eff = appearance ?? NSApp?.effectiveAppearance ?? NSAppearance(named: .darkAqua)!
        let isDark = eff.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let accent = NSColor.controlAccentColor

        if isDark {
            return SnipTheme(
                isDark: true,
                canvasBg: nsColor(0xFF18_1818),
                toolbarBg: nsColor(0xEE28_2828),
                controlHover: nsColor(0x18FF_FFFF),
                controlActive: accent.withAlphaComponent(0.32),
                textPrimary: nsColor(0xFFFF_FFFF),
                textSecondary: nsColor(0xFFA8_A8A8),
                borderHairline: nsColor(0xFF3A_3A3A),
                accent: accent,
                statusBg: nsColor(0xFF22_2222)
            )
        } else {
            return SnipTheme(
                isDark: false,
                canvasBg: nsColor(0xFFF3_F3F3),
                toolbarBg: nsColor(0xF0F9_F9F9),
                controlHover: nsColor(0x1000_0000),
                controlActive: accent.withAlphaComponent(0.20),
                textPrimary: nsColor(0xFF1A_1A1A),
                textSecondary: nsColor(0xFF5C_5C5C),
                borderHairline: nsColor(0xFFE0_E0E0),
                accent: accent,
                statusBg: nsColor(0xFFF4_F4F4)
            )
        }
    }

    static func nsColor(_ argb: UInt32) -> NSColor {
        let a = CGFloat((argb >> 24) & 0xFF) / 255.0
        let r = CGFloat((argb >> 16) & 0xFF) / 255.0
        let g = CGFloat((argb >> 8) & 0xFF) / 255.0
        let b = CGFloat(argb & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
