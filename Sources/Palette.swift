import AppKit

// The palette, exactly as the design document's table. Text is at least 7:1
// (WCAG AAA) on both the panel and the box behind it, in light and dark; there is
// no fainter tier. Increase Contrast swaps in pure black or white text.

struct Scheme {
    var panel, box, raised, text, secondary, accent, field, amber, red, ink, create, delete, move: UInt32
    // Monokai-inspired syntax tokens and code/diff row fills (all >= 7:1 WCAG AAA against box & row fills).
    var synKeyword, synString, synNumber, synComment, synKey: UInt32
    var diffAddFill, diffDelFill, lineHighlightFill: UInt32
}

enum Palette {
    static let dark = Scheme(panel: 0x1C1C1E, box: 0x2A2D34, raised: 0x3A404B, text: 0xF5F5F7, secondary: 0xC7C7CC, accent: 0x8FD3FF, field: 0xCFE8FF, amber: 0xFFD479, red: 0xFFB3AB, ink: 0xE8CCFF, create: 0xC8F0A0, delete: 0xFFD0B3, move: 0xA6F0E4,
                             synKeyword: 0xFFADD0, synString: 0xF2E58F, synNumber: 0xD9BCFF, synComment: 0xC4C6BA, synKey: 0x9BE8FF,
                             diffAddFill: 0x1F3626, diffDelFill: 0x3A2126, lineHighlightFill: 0x253445)
    static let light = Scheme(panel: 0xFFFFFF, box: 0xF2F2F4, raised: 0xE3E7EE, text: 0x1D1D1F, secondary: 0x48484D, accent: 0x0B4A75, field: 0x0B3F66, amber: 0x6B4300, red: 0x8C1D18, ink: 0x5A1E8C, create: 0x1E4D0C, delete: 0x7A2E00, move: 0x0A4F48,
                              synKeyword: 0x940A42, synString: 0x594600, synNumber: 0x56208A, synComment: 0x45473E, synKey: 0x074F62,
                              diffAddFill: 0xE6F4EA, diffDelFill: 0xFCE8E6, lineHighlightFill: 0xE8F0FE)
    static let darkContrast = Scheme(panel: 0x000000, box: 0x1C1C1E, raised: 0x3A404B, text: 0xFFFFFF, secondary: 0xFFFFFF, accent: 0xFFFFFF, field: 0xFFFFFF, amber: 0xFFD479, red: 0xFFB3AB, ink: 0xE8CCFF, create: 0xC8F0A0, delete: 0xFFD0B3, move: 0xA6F0E4,
                                     synKeyword: 0xFFADD0, synString: 0xF2E58F, synNumber: 0xD9BCFF, synComment: 0xD4D6CA, synKey: 0x9BE8FF,
                                     diffAddFill: 0x16291B, diffDelFill: 0x2E161B, lineHighlightFill: 0x1A2838)
    static let lightContrast = Scheme(panel: 0xFFFFFF, box: 0xFFFFFF, raised: 0xE3E7EE, text: 0x000000, secondary: 0x000000, accent: 0x000000, field: 0x000000, amber: 0x6B4300, red: 0x8C1D18, ink: 0x4A1475, create: 0x1E4D0C, delete: 0x7A2E00, move: 0x0A4F48,
                                      synKeyword: 0x85083B, synString: 0x4E3D00, synNumber: 0x4A1475, synComment: 0x383A33, synKey: 0x064454,
                                      diffAddFill: 0xEDF7EF, diffDelFill: 0xFDF0EE, lineHighlightFill: 0xEDF3FE)

    /// The render command sets this; in the app it follows the system setting.
    static var increaseContrastOverride: Bool?
    static var increaseContrast: Bool { increaseContrastOverride ?? NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    static func ns(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }

    static func scheme(dark isDark: Bool) -> Scheme {
        switch (isDark, increaseContrast) {
        case (true, false): return dark
        case (false, false): return light
        case (true, true): return darkContrast
        case (false, true): return lightContrast
        }
    }

    /// A colour that picks its value when drawn, from the view's appearance.
    static func role(_ pick: @escaping (Scheme) -> UInt32) -> NSColor {
        NSColor(name: nil) { a in ns(pick(scheme(dark: a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua))) }
    }

    static let panel = role(\.panel), box = role(\.box), raised = role(\.raised), field = role(\.field), text = role(\.text), secondary = role(\.secondary)
    static let accent = role(\.accent), amber = role(\.amber), red = role(\.red)
    static let synKeyword = role(\.synKeyword), synString = role(\.synString), synNumber = role(\.synNumber), synComment = role(\.synComment), synKey = role(\.synKey)
    static let diffAddFill = role(\.diffAddFill), diffDelFill = role(\.diffDelFill), lineHighlightFill = role(\.lineHighlightFill)
    /// A write: the words that say what changes, and the outline round it.
    static let ink = role(\.ink)
    static let deny = ns(0xA3122B), denyPressed = ns(0x7D0D20)
    /// Behind the agent's reason, in white: a strong slate, neither a verdict's red or amber nor a kind's colour;
    /// lifted in dark, so it stands off the panel and the side.
    static let reasonLight: UInt32 = 0x3A404B, reasonDark: UInt32 = 0x48505E
    static let reason = NSColor(name: nil) { a in ns(a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? reasonDark : reasonLight) }

    static func hex(_ c: NSColor) -> UInt32 {
        let s = c.usingColorSpace(.sRGB) ?? .black
        func v(_ x: CGFloat) -> UInt32 { UInt32((max(0, min(1, x)) * 255).rounded()) }
        return v(s.redComponent) << 16 | v(s.greenComponent) << 8 | v(s.blueComponent)
    }

    /// The bar's text is 20 pt medium: large text, so 4.5:1 is the floor (WCAG) for Inkan's own slate.
    static let largeText = 4.5
    static let nearBlack: UInt32 = 0x1D1D1F

    /// The bar a reason is said in: the speaker's icon's own pairing, its colour and the mark on it, as the icon
    /// shows them (Claude's white on orange; a tile's white letter on its colour). The person accepts that pairing
    /// as it is. A grey icon, none, or a flagged row is the slate with white, so the bar is never red.
    static func speech(_ colours: (fill: NSColor, mark: NSColor)?) -> (fill: NSColor, text: NSColor) {
        guard let c = colours, let f = c.fill.usingColorSpace(.sRGB), f.saturationComponent >= 0.2 else { return (reason, .white) }
        return (ns(hex(f)), ns(hex(c.mark)))
    }

    /// The slate's text: large text, held to 4.5:1.
    static func largeTextPairs() -> [(String, Double)] {
        [("white on reason", ratio(0xFFFFFF, reasonLight)), ("white on dark reason", ratio(0xFFFFFF, reasonDark))]
    }

    /// The bar's text on the tiles' colours: each the icon's own pairing, recorded, not held to a floor.
    static func iconPairs() -> [(String, Double)] {
        tileColours.map { (String(format: "white on tile %06X (the icon's own)", $0), ratio(0xFFFFFF, $0)) }
    }
    /// Behind white: the WRITE tag and a written item's tile; lifted in dark, so it does not sink into the slate.
    static let inkFill = NSColor(name: nil) { a in ns(a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0x6B2FB0 : 0x5B2391) }

    /// The other kinds of write, each its own hue and symbol: a new item green with a plus, a delete burnt
    /// orange with a bin (not DENY's crimson), a move teal with an arrow. The edit is ink with a pencil.
    static let fills: [String: UInt32] = ["create": 0x285E0F, "delete": 0x8C3508, "move": 0x0B5F57]
    static let create = role(\.create), delete = role(\.delete), move = role(\.move)
    static func write(_ verb: String) -> (symbol: String, fill: NSColor, text: NSColor)? {
        switch verb {
        case "read", "sign", "decrypt": return nil
        case "create": return ("plus", ns(fills["create"]!), create)
        case "delete": return ("trash.fill", ns(fills["delete"]!), delete)
        case "move": return ("arrow.right", ns(fills["move"]!), move)
        default: return ("pencil", inkFill, ink)
        }
    }
    /// Outlines: a fine neutral line, solid text colour with Increase Contrast.
    static let line = NSColor(name: nil) { a in
        let d = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return increaseContrast ? ns(scheme(dark: d).text) : (d ? NSColor(white: 1, alpha: 0.18) : NSColor(white: 0, alpha: 0.18))
    }

    static func luminance(_ hex: UInt32) -> Double {
        func lin(_ v: UInt32) -> Double { let c = Double(v) / 255; return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(hex >> 16 & 0xff) + 0.7152 * lin(hex >> 8 & 0xff) + 0.0722 * lin(hex & 0xff)
    }

    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// Every text colour on the panel and on the box: name and ratio.
    static func contrastPairs() -> [(String, Double)] {
        var out: [(String, Double)] = []
        for (name, s) in [("dark", dark), ("light", light), ("dark+contrast", darkContrast), ("light+contrast", lightContrast)] {
            for (role, fg) in [("text", s.text), ("secondary", s.secondary), ("accent", s.accent), ("amber", s.amber), ("red", s.red), ("ink", s.ink), ("create", s.create), ("delete", s.delete), ("move", s.move)] {
                out.append(("\(name) \(role) on panel", ratio(fg, s.panel)))
                out.append(("\(name) \(role) on box", ratio(fg, s.box)))
            }
            out.append(("\(name) text on raised", ratio(s.text, s.raised)))
            out.append(("\(name) field on raised", ratio(s.field, s.raised)))
            for (role, fg) in [("ink", s.ink), ("create", s.create), ("delete", s.delete), ("move", s.move)] { out.append(("\(name) \(role) on raised", ratio(fg, s.raised))) }
            for (role, fg) in [("synKeyword", s.synKeyword), ("synString", s.synString), ("synNumber", s.synNumber), ("synComment", s.synComment), ("synKey", s.synKey)] {
                out.append(("\(name) \(role) on box", ratio(fg, s.box)))
                out.append(("\(name) \(role) on lineHighlightFill", ratio(fg, s.lineHighlightFill)))
                out.append(("\(name) \(role) on diffAddFill", ratio(fg, s.diffAddFill)))
                out.append(("\(name) \(role) on diffDelFill", ratio(fg, s.diffDelFill)))
            }
            out.append(("\(name) text on lineHighlightFill", ratio(s.text, s.lineHighlightFill)))
            out.append(("\(name) create on diffAddFill", ratio(s.create, s.diffAddFill)))
            out.append(("\(name) red on diffDelFill", ratio(s.red, s.diffDelFill)))
        }
        out.append(("white on deny", ratio(0xFFFFFF, 0xA3122B)))
        out.append(("white on ink", ratio(0xFFFFFF, 0x5B2391)))
        out.append(("white on dark ink", ratio(0xFFFFFF, 0x6B2FB0)))
        for (kind, fill) in fills.sorted(by: { $0.key < $1.key }) { out.append(("white on \(kind)", ratio(0xFFFFFF, fill))) }
        return out
    }
}
