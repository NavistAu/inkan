import AppKit

// The window: what is asking (a tree), what it asks for, where that is, Cancel and Touch ID.
// Laid out by hand from a PanelModel with every text measured. Colours come from Palette and
// are resolved when drawn: one view serves light, dark and Increase Contrast.

let panelWidth: CGFloat = 740
let sideWidth: CGFloat = 250
let denyHeight: CGFloat = 72
let maxVisibleRows = 8

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

class FillView: NSView {
    var fill: NSColor?
    var border: NSColor?
    var borderWidth: CGFloat = 1
    var radius: CGFloat = 0
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2), xRadius: radius, yRadius: radius)
        if let fill { fill.setFill(); path.fill() }
        if let border { border.setStroke(); path.lineWidth = borderWidth; path.stroke() }
    }
}

func ui(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }
func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .monospacedSystemFont(ofSize: size, weight: weight) }

func attr(_ s: String, _ font: NSFont, _ color: NSColor) -> NSMutableAttributedString {
    NSMutableAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
}

/// A label that wraps at `width` and is as tall as its text needs. Words wrap by
/// word and a word wider than the line by character: nothing is truncated.
func wrapped(_ a: NSAttributedString, x: CGFloat, y: CGFloat, width: CGFloat, align: NSTextAlignment = .left) -> NSTextField {
    let m = NSMutableAttributedString(attributedString: a)
    let p = NSMutableParagraphStyle()
    p.lineBreakMode = .byWordWrapping
    p.alignment = align
    m.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: m.length))
    let f = NSTextField(wrappingLabelWithString: "")
    f.attributedStringValue = m
    f.isSelectable = false
    // A label's text is inset 2 pt on each side by its cell.
    let h = f.sizeThatFits(NSSize(width: width + 4, height: .greatestFiniteMagnitude)).height
    f.frame = NSRect(x: x - 2, y: y, width: width + 4, height: ceil(h))
    return f
}

/// The whole bar is the button, and it only ever denies. Its label sits under the sensor.
final class DenyBar: NSButton {
    var labelCentre: CGFloat = 0
    override var isFlipped: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 4, dy: 4) }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 6, yRadius: 6).fill() }
    override func draw(_ dirty: NSRect) {
        (isHighlighted ? Palette.denyPressed : Palette.deny).setFill()
        bounds.fill()
        let a = NSMutableAttributedString(string: title, attributes: [.font: ui(21, .bold), .foregroundColor: NSColor.white, .kern: 1.2])
        let s = a.size()
        a.draw(at: NSPoint(x: min(labelCentre - s.width / 2, bounds.width - s.width - 20), y: (bounds.height - s.height) / 2))
    }
}

/// The countdown to the sensor working: whole seconds, in a ring that empties.
final class ArmRing: FlippedView {
    var left: Double? { didSet { needsDisplay = true } }
    override func draw(_ dirty: NSRect) {
        guard let left else { return }
        let d = min(bounds.width, bounds.height) - 8, c = NSPoint(x: bounds.midX, y: bounds.midY)
        let track = NSBezierPath(ovalIn: NSRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
        track.lineWidth = 5
        Palette.line.withAlphaComponent(0.35).setStroke()
        track.stroke()
        let arc = NSBezierPath()
        arc.appendArc(withCenter: c, radius: d / 2, startAngle: -90, endAngle: -90 + 360 * CGFloat(max(0, min(1, left / armDelay))), clockwise: false)
        arc.lineWidth = 5
        arc.lineCapStyle = .round
        Palette.text.setStroke()
        arc.stroke()
        let a = attr("\(max(1, Int(left.rounded(.up))))", ui(26, .bold), Palette.text), s = a.size()
        a.draw(at: NSPoint(x: c.x - s.width / 2, y: c.y - s.height / 2))
    }
}

struct ErrorState {
    var short: String
    var fix: String
}

final class PanelView: FillView {
    let cancelButton: DenyBar
    private let auth: NSView
    private let bar = FillView()
    private let side = FillView()
    private let tree: TreeView
    private let content = FlippedView()
    private var contentHeight: CGFloat = 0
    /// Called when the tree opened or closed and the panel has a new height.
    var onResize: (() -> Void)?

    /// The line over the bar in a prompt's last seconds, 0 to 1 of the time left; nil hides it.
    var countdown: Double? { didSet { placeBar() } }
    /// The seconds until the sensor works, of armDelay; nil once it does. It stands in for the sensor.
    var arming: Double? {
        didSet {
            ring.left = arming
            ring.isHidden = arming == nil || auth.isHidden
            auth.alphaValue = arming == nil ? 1 : 0
        }
    }
    private let ring = ArmRing()

    init(model: PanelModel, authView: NSView, target: AnyObject?, cancel: Selector?, error: ErrorState? = nil, treeOpen: Bool = false) {
        cancelButton = DenyBar(title: error == nil ? "DENY" : "CLOSE", target: target, action: cancel)
        auth = authView
        tree = TreeView(model.tree, width: sideWidth - 36, allOpen: treeOpen)
        super.init(frame: .zero)
        fill = Palette.panel
        borderWidth = 0
        side.fill = Palette.box
        side.borderWidth = 0
        side.setAccessibilityElement(false)
        addSubview(side)
        addSubview(tree)
        addSubview(content)
        buildContent(model, error)

        cancelButton.isBordered = false
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityLabel(error == nil ? "Deny" : "Close")
        addSubview(cancelButton)
        bar.fill = .white
        bar.borderWidth = 0
        bar.setAccessibilityElement(false)
        addSubview(bar)
        tree.onChange = { [weak self] in self?.place(); self?.onResize?() }
        place()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(error.map { "\($0.short). \($0.fix)" } ?? model.spoken)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Only frames change here: the Touch ID view is never recreated.
    private func place() {
        let h = max(tree.frame.height, contentHeight) + 56
        frame.size = NSSize(width: panelWidth, height: h + denyHeight)
        side.frame = NSRect(x: 0, y: 0, width: sideWidth, height: h)
        tree.frame.origin = NSPoint(x: 20, y: (h - tree.frame.height) / 2)
        content.frame = NSRect(x: sideWidth + 24, y: (h - contentHeight) / 2, width: panelWidth - sideWidth - 48, height: contentHeight)
        cancelButton.frame = NSRect(x: 0, y: h, width: panelWidth, height: denyHeight)
        cancelButton.labelCentre = content.frame.minX + auth.frame.midX
        placeBar()
    }

    private func placeBar() {
        bar.isHidden = countdown == nil
        bar.frame = NSRect(x: 0, y: frame.height - denyHeight, width: panelWidth * CGFloat(max(0, min(1, countdown ?? 0))), height: 4)
    }

    private func line(_ icon: NSView, _ title: String, _ sub: String?, indent: CGFloat, y: CGFloat, in v: NSView, width: CGFloat) -> CGFloat {
        let x = 16 + indent * 30
        let s = icon.frame.width
        let t = wrapped(attr(title, ui(19, .semibold), Palette.text), x: x + s + 14, y: 0, width: width - x - s - 14)
        var parts = [t]
        if let sub, !sub.isEmpty { parts.append(wrapped(attr(sub, ui(15), Palette.secondary), x: x + s + 14, y: 0, width: width - x - s - 14)) }
        let th = parts.reduce(0) { $0 + $1.frame.height }
        let h = max(56, th + 12)
        icon.frame.origin = NSPoint(x: x, y: y + (h - s) / 2)
        v.addSubview(icon)
        var ty = y + (h - th) / 2
        for p in parts { p.frame.origin.y = ty; ty += p.frame.height; v.addSubview(p) }
        return y + h
    }

    private func buildContent(_ model: PanelModel, _ error: ErrorState?) {
        let w = panelWidth - sideWidth - 48
        var glyph = auth.fittingSize
        if glyph.width < 8 || glyph.height < 8 { glyph = NSSize(width: 64, height: 64) }
        let total = model.groups.reduce(0) { $0 + $1.rows.count }
        let single = total == 1
        let scrolls = total > maxVisibleRows
        let doc = FlippedView()
        let dw = w - (scrolls ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) + 4 : 0)
        var y: CGFloat = 0
        if let h = model.heading {
            let l = wrapped(attr("▲ " + h, ui(18, .semibold), Palette.amber), x: 16, y: 0, width: w - 32)
            content.addSubview(l)
            y = l.frame.height + 8
        }
        var dy: CGFloat = 0, last = ""
        var slot: NSRect = .zero
        for g in model.groups {
            let service = g.service.isEmpty ? "" : g.service + " " + g.account
            if !g.service.isEmpty, service != last {
                dy = line(iconView(app: installedApp(g.service) ?? (model.everything ? installedApp(g.service.components(separatedBy: ",")[0]) : nil), symbol: "lock.fill", color: tileColor(g.service), size: 40), g.service, g.account, indent: 0, y: dy, in: doc, width: dw)
                last = service
            }
            if !g.vault.isEmpty {
                dy = line(VaultIcon((try? dataDir()).flatMap { vaultPicture(g.service, g.vault, in: $0) }, size: 40), g.vault, nil, indent: g.service.isEmpty ? 0 : 1, y: dy, in: doc, width: dw)
            }
            for r in g.rows {
                let s: CGFloat = single ? 58 : 34
                let x: CGFloat = 16 + (g.vault.isEmpty ? 30 : 60)
                let tx = x + s + 14
                let tw = dw - tx - 14 - (single && error == nil ? glyph.width + 14 : 0)
                let t = wrapped(attr(r.item, ui(single ? 24 : 18, .bold), Palette.text), x: tx, y: 0, width: tw)
                var parts = [t]
                if !r.field.isEmpty { parts.append(wrapped(attr(r.field, ui(single ? 18 : 15), Palette.field), x: tx, y: 0, width: tw)) }
                let th = parts.reduce(0) { $0 + $1.frame.height }
                let h = max(single ? 100 : 52, th + (single ? 28 : 14))
                let box = FillView(frame: NSRect(x: 0, y: dy, width: dw, height: h))
                box.fill = Palette.raised
                box.radius = 12
                box.border = model.everything ? Palette.red : nil
                box.borderWidth = model.everything ? 2 : 1
                let icon = iconView(app: nil, symbol: model.everything ? "asterisk" : "key.fill", color: model.everything ? Palette.deny : Palette.ns(0x12151B), size: s)
                icon.frame.origin = NSPoint(x: x, y: (h - s) / 2)
                box.addSubview(icon)
                var ty = (h - th) / 2
                for p in parts { p.frame.origin.y = ty; ty += p.frame.height; box.addSubview(p) }
                box.setAccessibilityElement(false)
                doc.addSubview(box)
                if single { slot = NSRect(x: dw - 14 - glyph.width, y: dy + (h - glyph.height) / 2, width: glyph.width, height: glyph.height) }
                dy += h + (single ? 0 : 6)
            }
            dy += single ? 0 : 6
        }
        doc.frame = NSRect(x: 0, y: 0, width: dw, height: dy)
        if scrolls {
            let sv = NSScrollView(frame: NSRect(x: 0, y: y, width: w, height: min(dy, 400)))
            sv.hasVerticalScroller = true
            sv.autohidesScrollers = false
            sv.scrollerStyle = .legacy
            sv.drawsBackground = false
            sv.borderType = .noBorder
            sv.documentView = doc
            sv.setAccessibilityLabel("Items, scrolls")
            content.addSubview(sv)
            y += sv.frame.height
        } else {
            doc.frame.origin.y = y
            content.addSubview(doc)
            slot.origin.y += y
            y += dy
        }
        if !single {
            slot = NSRect(x: w - 14 - glyph.width, y: y + 10, width: glyph.width, height: glyph.height)
            y += glyph.height + 10
        }
        auth.frame = slot
        auth.isHidden = error != nil
        auth.setAccessibilityLabel("Touch ID. Touch the sensor to allow.")
        content.addSubview(auth)
        ring.frame = slot
        ring.isHidden = true
        content.addSubview(ring)
        if let error {
            let l = wrapped(attr("◆ \(error.short). \(error.fix).", ui(16, .semibold), Palette.red), x: 16, y: y + 14, width: w - 32)
            content.addSubview(l)
            y += l.frame.height + 14
        }
        contentHeight = y
    }
}
