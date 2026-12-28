import AppKit

// The window: what is asking (a tree), what it asks for, where that is, Cancel and Touch ID.
// Laid out by hand from a PanelModel with every text measured. Colours come from Palette and
// are resolved when drawn: one view serves light, dark and Increase Contrast.

let panelWidth: CGFloat = 790
let sideWidth: CGFloat = 250
let denyHeight: CGFloat = 72
let maxVisibleRows = 8
let maxTextHeight: CGFloat = 180
let maxLineHeight: CGFloat = 100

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
/// word and a word wider than the line by character. Ordinary text is never cut; of wide or
/// tall glyphs the middle goes, so that nothing can push DENY off the screen.
func wrapped(_ a: NSAttributedString, x: CGFloat, y: CGFloat, width: CGFloat, align: NSTextAlignment = .left, limit: CGFloat = maxTextHeight) -> NSTextField {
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
    if h > limit, m.length > 8 {
        let keep = m.length * 3 / 4, head = keep / 2
        let cut = (m.string as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: head, length: m.length - keep))
        m.replaceCharacters(in: cut, with: "…")
        return wrapped(m, x: x, y: y, width: width, align: align, limit: limit)
    }
    f.frame = NSRect(x: x - 2, y: y, width: width + 4, height: min(ceil(h), limit))
    return f
}

/// The request as one sentence for VoiceOver. It draws nothing, and takes the window's first focus.
final class RequestView: FlippedView {
    init(_ text: String) {
        super.init(frame: .zero)
        focusRingType = .none
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
}

/// The whole bar is the button, and it only ever denies. Its label sits under the sensor.
final class DenyBar: NSButton {
    /// A click on the window while another app has the keyboard only brings it forward: it never denies.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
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

/// The agent's reason, across the top as DENY is across the bottom: its words, the full width. Only ever its
/// word: the tree says who asks, and the bar says nothing of Inkan's.
final class ReasonBar: FillView {
    init(_ reason: String, colour: NSColor, text ink: NSColor) {
        super.init(frame: NSRect(x: 0, y: 0, width: panelWidth, height: denyHeight))
        fill = colour
        borderWidth = 0
        setAccessibilityElement(false)   // the spoken sentence says it
        // At most three lines: wrapped() cuts the middle of anything taller, so DENY stays on the screen.
        let text = wrapped(attr(reason, ui(20, .medium), ink), x: 40, y: 0, width: panelWidth - 80, limit: 84)
        frame.size.height = max(denyHeight, text.frame.height + 36)
        text.frame.origin.y = (frame.height - text.frame.height) / 2
        addSubview(text)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The bar's tail, as a speech bubble's: a right triangle hung from the bar's bottom edge over the items, its upright
/// edge on the line between the side and the items, its point at the bottom of that edge, towards the one who says it.
final class SpeechTail: FlippedView {
    static let size = NSSize(width: 18, height: 20)   // whole points: the upright edge falls on a pixel at 1x and 2x
    var fill: NSColor = Palette.reason { didSet { needsDisplay = true } }
    override init(frame: NSRect) { super.init(frame: frame); setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirty: NSRect) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 0, y: 0))
        p.line(to: NSPoint(x: bounds.maxX, y: 0))
        p.line(to: NSPoint(x: 0, y: bounds.maxY))   // the long edge, down to the point on the divider
        p.close()
        fill.setFill()
        p.fill()
    }
}

/// Marks the content column's icons, the service's, the vaults' and the items': all one size in a window.
let contentIcon = NSUserInterfaceItemIdentifier("content-icon")

/// Clickable and selectable container for an item row (used in both single-item and multi-item layouts).
final class ItemRowView: FillView {
    let index: Int
    let hasDetail: Bool
    var onClick: ((Int) -> Void)?
    private var chevron: NSTextField?
    var isSelected: Bool = false {
        didSet {
            fill = isSelected ? Palette.lineHighlightFill : nil
            border = isSelected ? Palette.accent : nil
            borderWidth = isSelected ? (Palette.increaseContrast ? 2 : 1.5) : 0
            chevron?.textColor = isSelected ? Palette.accent : Palette.secondary
            needsDisplay = true
        }
    }

    init(frame: NSRect, index: Int, hasDetail: Bool) {
        self.index = index
        self.hasDetail = hasDetail
        super.init(frame: frame)
        radius = 8
        borderWidth = 0
        if hasDetail {
            let c = NSTextField(labelWithAttributedString: attr("›", ui(20, .semibold), Palette.secondary))
            c.sizeToFit()
            c.frame.origin = NSPoint(x: frame.width - c.frame.width - 8, y: (frame.height - c.frame.height) / 2 - 1)
            c.setAccessibilityHidden(true)
            addSubview(c)
            chevron = c
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityHelp("Has details. Press Space to inspect.")
        } else {
            setAccessibilityElement(false)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if hasDetail, bounds.contains(p) {
            onClick?(index)
        } else {
            super.mouseUp(with: event)
        }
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
    let request: RequestView
    private let tree: TreeView
    private let content = FlippedView()
    private var contentHeight: CGFloat = 0
    private let reasonBar: ReasonBar?
    private let tail = SpeechTail(frame: NSRect(origin: .zero, size: SpeechTail.size))
    /// From the content's top to the top of what shows in it: a line's icon sits inside its row.
    private var inkTop: CGFloat = 0
    /// Called when the tree opened or closed and the panel has a new height.
    var onResize: (() -> Void)?
    /// Flattened display order of item rows across all groups.
    private(set) var flatItems: [ItemRow] = []
    private var rowViews: [ItemRowView] = []
    private weak var listScrollView: NSScrollView?
    /// Fired when the user clicks a row that has details.
    var onSelectRow: ((Int) -> Void)?
    /// Currently selected/inspected item index, if any.
    var selectedIndex: Int? {
        didSet {
            for rv in rowViews { rv.isSelected = (rv.index == selectedIndex) }
            if let idx = selectedIndex, let rv = rowViews.first(where: { $0.index == idx }), let sv = listScrollView {
                sv.documentView?.scrollToVisible(rv.frame.insetBy(dx: 0, dy: -8))
            }
        }
    }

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
        request = RequestView(error.map { "\($0.short). \($0.fix)" } ?? model.spoken)
        tree = TreeView(model.tree, width: sideWidth - 36, allOpen: treeOpen, speaker: model.reason == nil ? nil : model.speaker)
        let speech = Palette.speech(tree.speakerColours)
        reasonBar = model.reason.map { ReasonBar($0, colour: speech.fill, text: speech.text) }
        tail.fill = speech.fill
        super.init(frame: .zero)
        fill = Palette.panel
        borderWidth = 0
        side.fill = Palette.box
        side.borderWidth = 0
        side.setAccessibilityElement(false)
        addSubview(side)
        addSubview(request)
        addSubview(content)
        addSubview(tree)
        if let reasonBar { addSubview(reasonBar); addSubview(tail) }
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
        setAccessibilityChildren([request, content, tree, cancelButton])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Only frames change here: the Touch ID view is never recreated.
    private func place() {
        // Even: the same gap over the first thing shown as under the last, with or without the bar.
        let shown = contentHeight - inkTop
        let h = max(tree.frame.height, shown) + 56, top = reasonBar?.frame.height ?? 0
        frame.size = NSSize(width: panelWidth, height: top + h + denyHeight)
        side.frame = NSRect(x: 0, y: top, width: sideWidth, height: h)
        tree.frame.origin = NSPoint(x: 20, y: top + (h - tree.frame.height) / 2)
        content.frame = NSRect(x: sideWidth + 24, y: top + (h - shown) / 2 - inkTop, width: panelWidth - sideWidth - 48, height: contentHeight)
        request.frame = content.frame
        cancelButton.frame = NSRect(x: 0, y: top + h, width: panelWidth, height: denyHeight)
        cancelButton.labelCentre = content.frame.minX + auth.frame.midX
        tail.isHidden = reasonBar == nil
        tail.frame.origin = NSPoint(x: sideWidth, y: top)
        placeBar()
    }

    private func placeBar() {
        bar.isHidden = countdown == nil
        bar.frame = NSRect(x: 0, y: frame.height - denyHeight, width: panelWidth * CGFloat(max(0, min(1, countdown ?? 0))), height: 4)
    }

    /// A row with an icon: `pad` over and under the icon, so rows of one kind are evenly spaced.
    private func line(_ icon: NSView, _ title: String, _ sub: String?, indent: CGFloat, y: CGFloat, in v: NSView, width: CGFloat, pad: CGFloat = 8) -> CGFloat {
        let x = 16 + indent * 30
        let s = icon.frame.width
        let t = wrapped(attr(title, ui(19, .semibold), Palette.text), x: x + s + 14, y: 0, width: width - x - s - 14, limit: maxLineHeight)
        var parts = [t]
        if let sub, !sub.isEmpty { parts.append(wrapped(attr(sub, ui(15), v === content ? Palette.secondary : Palette.field), x: x + s + 14, y: 0, width: width - x - s - 14, limit: maxLineHeight)) }
        let th = parts.reduce(0) { $0 + $1.frame.height }
        let h = max(s + 2 * pad, th + 12)
        icon.identifier = contentIcon
        icon.frame.origin = NSPoint(x: x, y: y + (h - s) / 2)
        if v === content, y == 0 { inkTop = icon.frame.minY }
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
        let single = total == 1 && model.groups.allSatisfy { $0.rows[0].field.count <= 64 }   // many fields need the list, which scrolls
        // One size for the service's icon, the vault's and the item's: 44 for one item, 32 in a list, whose rows sit
        // 6 apart over and under (12 between), where one item's sit 8 (16).
        let size: CGFloat = single ? 44 : 32, rowPad: CGFloat = 6
        var y: CGFloat = 0
        if let h = model.heading {
            let l = wrapped(attr("▲ " + h, ui(18, .semibold), Palette.amber), x: 16, y: 0, width: w - 32)
            content.addSubview(l)
            y = l.frame.height + 8
        }
        func serviceLine(_ g: Group, _ y: CGFloat, in v: NSView, _ width: CGFloat) -> CGFloat {
            let app = installedApp(g.service) ?? (model.everything ? installedApp(g.service.components(separatedBy: ",")[0]) : nil)
            return line(iconView(app: app, symbol: "lock.fill", color: tileColor(g.service), size: size, bleed: true), g.service, g.account, indent: 0, y: y, in: v, width: width,
                        pad: v === content ? 8 : rowPad)
        }
        func vaultLine(_ g: Group, _ indent: CGFloat, _ y: CGFloat, in v: NSView, _ width: CGFloat) -> CGFloat {
            line(VaultIcon((try? dataDir()).flatMap { vaultPicture(g.service, g.vault, in: $0) }, size: size), g.vault, nil, indent: indent, y: y, in: v, width: width,
                 pad: v === content ? 8 : rowPad)
        }
        // A written item: its kind's symbol on its kind's colour, and what changes in that colour. In a batch each row
        // is its own kind.
        func itemIcon(_ r: ItemRow, _ size: CGFloat) -> NSView {
            let kind = Palette.write(model.kind(r))
            let v = iconView(app: nil, symbol: model.everything ? "asterisk" : kind?.symbol ?? "key.fill",
                             color: model.everything ? Palette.deny : kind?.fill ?? Palette.ns(0x12151B), size: size)
            v.identifier = contentIcon
            return v
        }
        func fieldColour(_ r: ItemRow) -> NSColor { Palette.write(model.kind(r))?.text ?? Palette.field }
        // The raised box is what one touch releases: the item, or all of them. Its outline is the one kind all its rows
        // are; a mix has none, as a read has: a single kind's colour would call every row that kind, and the rows say theirs.
        let one = model.kinds.count == 1 ? Palette.write(model.kinds[0]) : nil
        let box = FillView()
        box.fill = Palette.raised
        box.radius = 12
        box.border = model.everything ? Palette.red : one?.text
        box.borderWidth = model.everything || one != nil ? 2 : 1
        box.setAccessibilityElement(false)
        let sensor = error == nil ? glyph.width + 14 : 0
        var h: CGFloat = 0
        if single, let g = model.groups.first, let r = g.rows.first {
            if !g.service.isEmpty { y = serviceLine(g, y, in: content, w) }
            if !g.vault.isEmpty { y = vaultLine(g, g.service.isEmpty ? 0 : 1, y, in: content, w) }
            let hasDetail = r.detail != nil
            let chevronW: CGFloat = hasDetail ? 26 : 0
            let s = size, x: CGFloat = 16 + (g.vault.isEmpty ? 30 : 60), tx = x + s + 14, tw = w - tx - 14 - sensor - chevronW
            var parts = [wrapped(attr(r.item, ui(24, .bold), Palette.text), x: tx, y: 0, width: tw)]
            if !r.field.isEmpty { parts.append(wrapped(attr(r.field, ui(18), fieldColour(r)), x: tx, y: 0, width: tw, limit: 120)) }
            let th = parts.reduce(0) { $0 + $1.frame.height }
            h = max(100, th + 28)
            let rv = ItemRowView(frame: NSRect(x: 6, y: 6, width: w - 14 - sensor - 6, height: h - 12), index: 0, hasDetail: hasDetail)
            rv.onClick = { [weak self] idx in self?.onSelectRow?(idx) }
            box.addSubview(rv)
            flatItems.append(r)
            rowViews.append(rv)
            let icon = itemIcon(r, s)
            icon.frame.origin = NSPoint(x: x - 6, y: (rv.frame.height - s) / 2)
            rv.addSubview(icon)
            var ty = (rv.frame.height - th) / 2
            for p in parts { p.frame.origin.x -= 6; p.frame.origin.y = ty; ty += p.frame.height; rv.addSubview(p) }
        } else {
            let heads = Set(model.groups.map { [$0.service, $0.account] })
            if heads.count == 1, let g = model.groups.first, !g.service.isEmpty { y = serviceLine(g, y, in: content, w) }
            // Wide text can make few rows tall, so those scroll too.
            let scrolls = total > maxVisibleRows || total * 44 + model.groups.count * 57 > 460 || model.groups.flatMap(\.rows).contains { attr($0.item + "  " + $0.field, ui(18, .bold), .black).size().width > 900 }
            let lw = w - 14 - sensor - (scrolls ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) + 4 : 0)
            let doc = FlippedView()
            var dy: CGFloat = 0, last: [String] = []
            for (n, g) in model.groups.enumerated() {
                // A move is one item going from one vault to the other: the same space, no rule between.
                if n > 0, model.kinds == ["move"] { dy += 13 } else if n > 0 {
                    let rule = FillView(frame: NSRect(x: 16, y: dy + 6, width: lw - 16, height: 1))
                    rule.fill = Palette.line
                    rule.borderWidth = 0
                    rule.setAccessibilityElement(false)
                    doc.addSubview(rule)
                    dy += 13
                }
                if heads.count > 1, !g.service.isEmpty, last != [g.service, g.account] { dy = serviceLine(g, dy, in: doc, lw) }
                last = [g.service, g.account]
                if !g.vault.isEmpty { dy = vaultLine(g, 0, dy, in: doc, lw) }
                for r in g.rows {
                    let rowIdx = flatItems.count
                    let hasDetail = r.detail != nil
                    let chevronW: CGFloat = hasDetail ? 24 : 0
                    let s = size, x: CGFloat = g.vault.isEmpty ? 16 : 62, tx = x + s + 12
                    let a = attr(r.item, ui(18, .bold), Palette.text)
                    if !r.field.isEmpty { a.append(attr("  " + r.field, ui(16), fieldColour(r))) }
                    let t = wrapped(a, x: tx, y: 0, width: lw - tx - chevronW, limit: scrolls ? .greatestFiniteMagnitude : maxTextHeight)
                    let rh = max(s + 2 * rowPad, t.frame.height + 10)
                    let rv = ItemRowView(frame: NSRect(x: 8, y: dy, width: lw - 8, height: rh), index: rowIdx, hasDetail: hasDetail)
                    rv.onClick = { [weak self] idx in self?.onSelectRow?(idx) }
                    let icon = itemIcon(r, s)
                    icon.frame.origin = NSPoint(x: x - 8, y: (rh - s) / 2)
                    t.frame.origin.x -= 8
                    t.frame.origin.y = (rh - t.frame.height) / 2
                    rv.addSubview(icon)
                    rv.addSubview(t)
                    doc.addSubview(rv)
                    flatItems.append(r)
                    rowViews.append(rv)
                    dy += rh
                }
            }
            doc.frame = NSRect(x: 0, y: 0, width: lw, height: dy)
            if scrolls {
                let sv = NSScrollView(frame: NSRect(x: 0, y: 8, width: w - 14 - sensor, height: min(dy, 400)))
                sv.hasVerticalScroller = true
                sv.autohidesScrollers = false
                sv.scrollerStyle = .legacy
                sv.drawsBackground = false
                sv.borderType = .noBorder
                sv.documentView = doc
                sv.setAccessibilityLabel("Items, scrolls")
                box.addSubview(sv)
                listScrollView = sv
                h = sv.frame.height + 16
            } else {
                doc.frame.origin.y = 8
                box.addSubview(doc)
                h = max(100, dy + 16)
            }
        }
        if y > 0 { y += 8 }   // a line's icon has 8 under it in its row: 16 to the box, as between lines
        box.frame = NSRect(x: 0, y: y, width: w, height: h)
        content.addSubview(box)
        let slot = NSRect(x: w - 14 - glyph.width, y: y + (h - glyph.height) / 2, width: glyph.width, height: glyph.height)
        y += h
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
