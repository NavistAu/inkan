import AppKit

/// A square icon: a real app's own, or a tile with the program's initial or a symbol. `bleed` draws an app's
/// icon past its frame by the clear margin macOS icons keep (100 of 1024 a side), so its artwork is as big as a tile.
func iconView(app: String?, letter: String = "", symbol: String? = nil, color: NSColor, size: CGFloat, bleed: Bool = false) -> NSView {
    let v: NSView
    if let app {
        let i = NSImageView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        i.imageScaling = .scaleProportionallyUpOrDown
        i.image = NSWorkspace.shared.icon(forFile: app)
        if bleed {
            let c = FlippedView(frame: i.frame)
            i.frame = c.bounds.insetBy(dx: -size * 100 / 824, dy: -size * 100 / 824)
            c.addSubview(i)
            v = c
        } else { v = i }
    } else {
        let t = FillView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        t.fill = color
        t.borderWidth = 0
        t.radius = size * 0.22
        if let symbol, let im = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size * 0.46, weight: .semibold)) {
            let i = NSImageView(frame: t.bounds)
            i.image = im
            i.contentTintColor = .white
            t.addSubview(i)
        } else {
            let l = NSTextField(labelWithAttributedString: attr(letter, ui(size * 0.52, .bold), .white))
            l.sizeToFit()
            l.frame.origin = NSPoint(x: (size - l.frame.width) / 2, y: (size - l.frame.height) / 2)
            t.addSubview(l)
        }
        v = t
    }
    v.setAccessibilityHidden(true)   // and the letter or symbol inside it
    return v
}

/// The picture kept for a vault: icons/<service>/<vault>.png in the data directory. Names come
/// from the caller, so one that could leave the folder, or a large or odd file, gets none.
/// shortcut: by vault name only, add the account when two accounts' vaults share a name and differ in icon.
func vaultPicture(_ service: String, _ vault: String, in dir: URL) -> NSImage? {
    for n in [service, vault] where n.isEmpty || n.hasPrefix(".") || hasSlash(n) || n.contains("\0") { return nil }
    let url = dir.appendingPathComponent("icons/\(service)/\(vault).png")
    guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true,
          (v.fileSize ?? .max) <= 262_144, let d = try? Data(contentsOf: url), d.starts(with: [0x89, 0x50, 0x4E, 0x47]),
          let im = NSImage(data: d), im.isValid else { return nil }
    return im
}

/// A vault, round as in 1Password: its picture, or the dial 1Password gives a vault without one.
final class VaultIcon: FlippedView {
    let picture: NSImage?
    init(_ picture: NSImage?, size: CGFloat) {
        self.picture = picture
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirty: NSRect) {
        let c = NSPoint(x: bounds.midX, y: bounds.midY), r = bounds.width / 2
        if let picture {
            NSBezierPath(ovalIn: bounds).addClip()
            picture.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        Palette.ns(0x7F96AC).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        Palette.ns(0x1F2D3B).setStroke()
        func ring(_ k: CGFloat, _ w: CGFloat) {
            let p = NSBezierPath(ovalIn: NSRect(x: c.x - r * k, y: c.y - r * k, width: 2 * r * k, height: 2 * r * k))
            p.lineWidth = r * w
            p.stroke()
        }
        ring(0.72, 0.1)
        ring(0.24, 0.14)
        for i in 0..<8 {
            let a = CGFloat(i) * .pi / 4, p = NSBezierPath()
            p.lineWidth = r * 0.1
            p.move(to: NSPoint(x: c.x + cos(a) * r * 0.4, y: c.y + sin(a) * r * 0.4))
            p.line(to: NSPoint(x: c.x + cos(a) * r * 0.62, y: c.y + sin(a) * r * 0.62))
            p.stroke()
        }
    }
}

func appPath(_ path: String) -> String? {
    guard let r = path.range(of: ".app/Contents/MacOS/") else { return nil }
    let app = String(path[..<r.lowerBound]) + ".app"
    return FileManager.default.fileExists(atPath: app) ? app : nil
}

func installedApp(_ name: String) -> String? {
    guard !name.isEmpty, !hasSlash(name) else { return nil }
    let p = "/Applications/\(name).app"
    return FileManager.default.fileExists(atPath: p) ? p : nil
}

/// An icon's own colours: its main colour (its most common saturated hue, averaged within that hue), and the
/// colour of the mark on it (its unsaturated pixels: white if they are light, near-black if dark). nil for a grey icon.
func iconColours(_ image: NSImage) -> (fill: NSColor, mark: NSColor)? {
    let n = 32
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: n, height: n))
    NSGraphicsContext.restoreGraphicsState()
    var buckets = [[CGFloat]](repeating: [0, 0, 0, 0], count: 12)   // r, g, b, weight
    var light = 0, dark = 0
    for x in 0..<n { for y in 0..<n {
        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5 else { continue }
        if c.saturationComponent < 0.2 { if c.brightnessComponent > 0.5 { light += 1 } else { dark += 1 } }
        let w = c.saturationComponent * c.brightnessComponent
        guard w > 0.2 else { continue }
        let i = min(11, Int(c.hueComponent * 12))
        buckets[i][0] += c.redComponent * w; buckets[i][1] += c.greenComponent * w; buckets[i][2] += c.blueComponent * w; buckets[i][3] += w
    } }
    guard let b = buckets.max(by: { $0[3] < $1[3] }), b[3] > CGFloat(n * n) * 0.02 else { return nil }
    return (NSColor(srgbRed: b[0] / b[3], green: b[1] / b[3], blue: b[2] / b[3], alpha: 1), dark > light ? Palette.ns(Palette.nearBlack) : .white)
}

let tileColours: [UInt32] = [0x1F6150, 0x7A2A46, 0x3F4A66, 0x4C3FC0, 0x6A4512, 0x2A5A86]

func tileColor(_ name: String) -> NSColor {
    Palette.ns(tileColours[name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % tileColours.count])
}

/// The process tree as one line. Programs that are not important fold into "+3"; clicking it
/// opens them. A flagged program's path and hash are its tooltip.
final class TreeView: FlippedView {
    private let rows: [TreeRow]
    private var open: Set<Int> = []        // the first row of each opened fold
    private var centres: [CGFloat] = []
    private let mid: CGFloat = 20
    /// Kept across rebuilds: removing the one VoiceOver is on would lose its place.
    private var buttons: [Int: PillButton] = [:]
    private var spokenOrder: [NSView] = []
    var onChange: (() -> Void)?
    /// The row the reason is from, and its icon's own colours, its fill and the mark on it (a tile's letter is
    /// white): nil if none, or if it is flagged (red).
    private let speaker: Int?
    private(set) var speakerColours: (fill: NSColor, mark: NSColor)?

    init(_ rows: [TreeRow], width: CGFloat, allOpen: Bool = false, speaker: Int? = nil) {
        self.rows = rows
        self.speaker = speaker
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        if allOpen { open = Set(rows.indices) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("What is asking")
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func button(_ title: String, tag: Int, label: String, x: CGFloat, y: CGFloat, w: CGFloat) {
        let b = buttons[tag] ?? PillButton(title: title, target: self, action: #selector(toggle(_:)))
        buttons[tag] = b
        spokenOrder.append(b)
        b.title = title
        b.tag = tag
        b.isBordered = false
        b.frame = NSRect(x: x, y: y, width: w, height: 24)
        b.setAccessibilityLabel(label)
        if b.superview == nil { addSubview(b) }
    }

    @objc func toggle(_ sender: NSButton) {
        if open.contains(sender.tag) { open.remove(sender.tag) } else { open.insert(sender.tag) }
        build()
        onChange?()
    }

    private func build() {
        subviews.forEach { if !($0 is PillButton) { $0.removeFromSuperview() } }
        spokenOrder = []
        centres = []
        var y: CGFloat = 0, i = 0
        while i < rows.count {
            if !rows[i].important {
                var end = i
                while end < rows.count, !rows[end].important { end += 1 }
                let shown = open.contains(i)
                button(shown ? "−" : "+\(end - i)", tag: i, label: shown ? "Hide \(end - i) programs" : "Show \(end - i) more programs", x: mid - 18, y: y + 6, w: 36)
                centres.append(y + 18)
                y += 36
                if shown { for k in i..<end { y = add(k, y) } }
                i = end
            } else {
                y = add(i, y)
                i += 1
            }
        }
        frame.size.height = y
        setAccessibilityChildren(spokenOrder)
        needsDisplay = true
    }

    private func add(_ k: Int, _ y: CGFloat) -> CGFloat {
        let r = rows[k]
        let h: CGFloat = r.important ? 54 : 38, s: CGFloat = r.important ? 38 : 26, x: CGFloat = 52
        let app = appPath(r.path) ?? (r.session != nil && r.name == "claude" ? installedApp("Claude") : nil)
        let icon = iconView(app: app, letter: String(r.name.prefix(1)), color: r.tag == nil ? tileColor(r.name) : Palette.deny, size: s)
        icon.frame.origin = NSPoint(x: mid - s / 2, y: y + (h - s) / 2)
        addSubview(icon)
        let agent = r.strong && r.session != nil
        let a = attr(agent ? r.session! : r.name, ui(r.important ? 18 : 15, r.important ? .bold : .regular), Palette.text)
        if !agent, let s = r.session { a.append(attr("  " + s, ui(r.important ? 16 : 14), Palette.secondary)) }
        var lines = [a]
        if let t = r.tag { lines.append(attr("◆ " + t, ui(14, .semibold), Palette.red)) }
        if let p = r.place, !p.isEmpty { lines.append(attr(p, ui(13), Palette.secondary)) }
        let labels = lines.map { l -> NSTextField in
            let m = NSMutableAttributedString(attributedString: l)
            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byTruncatingMiddle
            m.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: m.length))
            let f = NSTextField(labelWithAttributedString: m)
            f.toolTip = r.detail ?? m.string
            return f
        }
        let total = labels.reduce(0) { $0 + $1.fittingSize.height }
        let rowH = max(h, total + 8)
        icon.frame.origin.y = y + (rowH - s) / 2
        centres.append(y + rowH / 2)
        if k == speaker {
            speakerColours = r.tag != nil ? nil : app.map { iconColours(NSWorkspace.shared.icon(forFile: $0)) } ?? (tileColor(r.name), .white)
        }
        var ly = y + (rowH - total) / 2
        for l in labels {
            l.frame = NSRect(x: x, y: ly, width: frame.width - x, height: l.fittingSize.height)
            addSubview(l)
            spokenOrder.append(l)
            ly += l.frame.height
        }
        return y + rowH
    }

    override func draw(_ dirty: NSRect) {
        guard let a = centres.first, let b = centres.last, a < b else { return }
        Palette.accent.setStroke()
        let p = NSBezierPath()
        p.lineWidth = 4
        p.move(to: NSPoint(x: mid, y: a))
        p.line(to: NSPoint(x: mid, y: b))
        p.stroke()
    }
}

final class PillButton: NSButton {
    override var isFlipped: Bool { true }
    private var outline: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { outline.fill() }
    override func draw(_ dirty: NSRect) {
        Palette.raised.setFill()
        outline.fill()
        Palette.line.setStroke()
        outline.stroke()
        let a = attr(title, ui(14, .bold), Palette.text), s = a.size()
        a.draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2))
    }
}
