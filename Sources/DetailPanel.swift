import AppKit

// Companion detail window and view: docks beside the core 790 pt Inkan panel without
// mutating it or extending the DENY bar. Never approves anything; Esc and Cmd-. always deny.

let detailWidth: CGFloat = 520
let detailGap: CGFloat = 8

enum DetailNavAction: Equatable {
    case prev, next, toggle, open, close, pageUp, pageDown
}

struct DetailHeaderState: Equatable {
    var itemTitle: String
    var index: Int
    var total: Int
    var hasDetail: Bool
}

/// Shared keyboard mapping for both PromptWindow and DetailWindow.
func mapDetailKey(_ event: NSEvent) -> DetailNavAction? {
    let mods = event.modifierFlags.intersection([.command, .control, .option])
    guard mods.isEmpty else { return nil }
    switch event.keyCode {
    case 125: return .next     // Down Arrow
    case 126: return .prev     // Up Arrow
    case 123: return .close    // Left Arrow
    case 124: return .open     // Right Arrow
    case 49, 36, 76: return .toggle   // Space, Return, Keypad Enter
    case 116: return .pageUp   // Page Up
    case 121: return .pageDown // Page Down
    default: break
    }
    switch event.charactersIgnoringModifiers?.lowercased() {
    case "j": return .next
    case "k": return .prev
    case "h": return .close
    case "l": return .open
    default: return nil
    }
}

/// Pure docking math: places the detail window to the right of `main` with an 8 pt gap,
/// flips to the left if near the right edge, or shifts both horizontally to stay inside `visible`.
func dockFrames(main: NSRect, detailSize: NSSize, visible: NSRect) -> (main: NSRect, detail: NSRect) {
    let dh = min(max(360, detailSize.height), max(360, visible.height - 40))
    let maxW = max(320, visible.width - main.width - detailGap)
    let dw = min(detailSize.width, maxW)
    let dy = max(visible.minY, min(main.maxY - dh, visible.maxY - dh))

    let rightX = main.maxX + detailGap
    if rightX + dw <= visible.maxX {
        return (main, NSRect(x: rightX, y: dy, width: dw, height: dh))
    }
    let leftX = main.minX - detailGap - dw
    if leftX >= visible.minX {
        return (main, NSRect(x: leftX, y: dy, width: dw, height: dh))
    }
    let shiftedMainX = max(visible.minX, visible.maxX - dw - detailGap - main.width)
    let newMain = NSRect(x: shiftedMainX, y: main.minY, width: main.width, height: main.height)
    let clampedW = max(240, min(dw, visible.maxX - newMain.maxX - detailGap))
    return (newMain, NSRect(x: newMain.maxX + detailGap, y: dy, width: clampedW, height: dh))
}

final class DetailWindow: NSWindow {
    var onCancel: (() -> Void)?
    var onNav: ((DetailNavAction) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "." {
            onCancel?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if let action = mapDetailKey(event) {
            onNav?(action)
            return
        }
        super.keyDown(with: event)
    }
}

private final class SmallNavButton: NSButton {
    var onPress: (() -> Void)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    init(title: String, label: String, frame: NSRect, onPress: @escaping () -> Void) {
        self.onPress = onPress
        super.init(frame: frame)
        self.title = title
        self.isBordered = false
        self.target = self
        self.action = #selector(clicked)
        self.setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func clicked() { onPress?() }
    override func draw(_ dirty: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        (isHighlighted ? Palette.raised : Palette.panel).setFill()
        path.fill()
        Palette.line.setStroke()
        path.lineWidth = 1
        path.stroke()
        let a = attr(title, ui(14, .semibold), Palette.text)
        let s = a.size()
        a.draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2 - 0.5))
    }
}

final class DetailView: FillView {
    private let scrollView = NSScrollView()
    private let headerHeight: CGFloat = 46

    init(header: DetailHeaderState, blocks: [VerifiedBlock]?, width: CGFloat = detailWidth, height: CGFloat = 440,
         onPrev: @escaping () -> Void, onNext: @escaping () -> Void, onClose: @escaping () -> Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        fill = Palette.panel
        border = Palette.line
        borderWidth = 1
        radius = 12
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true

        // Header bar
        let head = FillView(frame: NSRect(x: 1, y: 1, width: width - 2, height: headerHeight))
        head.fill = Palette.box
        head.borderWidth = 0
        addSubview(head)

        let divider = FillView(frame: NSRect(x: 0, y: headerHeight, width: width, height: 1))
        divider.fill = Palette.line
        divider.borderWidth = 0
        addSubview(divider)

        var rightX = width - 12
        let closeBtn = SmallNavButton(title: "×", label: "Close details", frame: NSRect(x: rightX - 28, y: 9, width: 28, height: 28), onPress: onClose)
        head.addSubview(closeBtn)
        rightX -= 36

        if header.total > 1 {
            let nextBtn = SmallNavButton(title: "›", label: "Next item", frame: NSRect(x: rightX - 26, y: 9, width: 26, height: 28), onPress: onNext)
            head.addSubview(nextBtn)
            rightX -= 30

            let prevBtn = SmallNavButton(title: "‹", label: "Previous item", frame: NSRect(x: rightX - 26, y: 9, width: 26, height: 28), onPress: onPrev)
            head.addSubview(prevBtn)
            rightX -= 32

            let countLabel = NSTextField(labelWithAttributedString: attr("\(header.index + 1) of \(header.total)", ui(12, .medium), Palette.secondary))
            countLabel.sizeToFit()
            countLabel.frame.origin = NSPoint(x: rightX - countLabel.frame.width - 4, y: (headerHeight - countLabel.frame.height) / 2)
            head.addSubview(countLabel)
            rightX -= countLabel.frame.width + 12
        }

        let titleAttr = attr(header.itemTitle, ui(14, .semibold), Palette.text)
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingMiddle
        titleAttr.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: titleAttr.length))
        let titleField = NSTextField(labelWithAttributedString: titleAttr)
        titleField.frame = NSRect(x: 16, y: (headerHeight - 20) / 2, width: max(60, rightX - 24), height: 20)
        head.addSubview(titleField)

        // Scrollable body
        let bodyFrame = NSRect(x: 1, y: headerHeight + 1, width: width - 2, height: max(80, height - headerHeight - 2))
        scrollView.frame = bodyFrame
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        addSubview(scrollView)

        let scrollerW = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
        let contentW = bodyFrame.width - scrollerW - 4
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: contentW, height: 0))

        if !header.hasDetail {
            let empty = wrapped(attr("No details for this item", ui(14), Palette.secondary), x: 20, y: 40, width: contentW - 40, align: .center)
            doc.addSubview(empty)
            doc.frame.size.height = max(bodyFrame.height, empty.frame.maxY + 40)
        } else if let blocks {
            var y: CGFloat = 14
            for (i, block) in blocks.enumerated() {
                if i > 0 { y += 14 }
                y = addBlock(block, y: y, width: contentW, in: doc)
            }
            doc.frame.size.height = max(bodyFrame.height, y + 18)
        } else {
            let loading = wrapped(attr("Verifying…", ui(14), Palette.secondary), x: 20, y: 40, width: contentW - 40, align: .center)
            doc.addSubview(loading)
            doc.frame.size.height = max(bodyFrame.height, loading.frame.maxY + 40)
        }

        scrollView.documentView = doc
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Item details for \(header.itemTitle)")
    }
    required init?(coder: NSCoder) { fatalError() }

    func scrollPage(down: Bool) {
        guard let doc = scrollView.documentView else { return }
        let vis = scrollView.contentView.bounds
        let delta = vis.height * 0.8 * (down ? 1 : -1)
        let maxY = max(0, doc.frame.height - vis.height)
        let nextY = max(0, min(maxY, vis.origin.y + delta))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: nextY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func addBlock(_ block: VerifiedBlock, y startY: CGFloat, width: CGFloat, in doc: NSView) -> CGFloat {
        let padX: CGFloat = 16
        let innerW = width - 2 * padX
        var y = startY

        // Section title + trust badge on one header row
        let (badgeText, badgeColor): (String, NSColor) = {
            switch block.trust {
            case .verified(let msg): return ("✓ " + msg, Palette.create)
            case .mismatch(let msg): return ("◆ " + msg, Palette.red)
            case .caller: return ("From caller", Palette.secondary)
            case .loading: return ("Verifying…", Palette.secondary)
            }
        }()
        let badge = NSTextField(labelWithAttributedString: attr(badgeText, ui(11.5, .semibold), badgeColor))
        badge.sizeToFit()
        let badgeW = min(badge.frame.width, innerW * 0.65)
        badge.frame = NSRect(x: padX + innerW - badgeW, y: y, width: badgeW, height: badge.frame.height)
        doc.addSubview(badge)

        let title = wrapped(attr(block.title.uppercased(), ui(11.5, .semibold), Palette.secondary), x: padX, y: y, width: max(60, innerW - badgeW - 10), limit: 40)
        doc.addSubview(title)
        y += max(title.frame.height, badge.frame.height) + 4

        if block.strippedHidden {
            let warn = wrapped(attr("▲ Hidden characters stripped", ui(11.5, .semibold), Palette.amber), x: padX, y: y, width: innerW, limit: 30)
            doc.addSubview(warn)
            y += warn.frame.height + 4
        }

        switch block.content {
        case .kv(let entries):
            let box = FillView()
            box.fill = Palette.box
            box.border = Palette.line
            box.borderWidth = 1
            box.radius = 8
            var by: CGFloat = 10
            let keyW: CGFloat = 104
            let valX = 12 + keyW + 10
            let valW = innerW - valX - 12
            for (idx, e) in entries.enumerated() {
                if idx > 0 { by += 6 }
                let kf = wrapped(attr(e.key, ui(12.5, .semibold), Palette.secondary), x: 12, y: by, width: keyW, limit: 60)
                let vf = wrapped(attr(e.value, ui(13), Palette.text), x: valX, y: by, width: valW, limit: 240)
                box.addSubview(kf)
                box.addSubview(vf)
                by += max(kf.frame.height, vf.frame.height)
            }
            box.frame = NSRect(x: padX, y: y, width: innerW, height: by + 10)
            doc.addSubview(box)
            y = box.frame.maxY

        case .prose(let text):
            let box = FillView()
            box.fill = Palette.box
            box.border = Palette.line
            box.borderWidth = 1
            box.radius = 8
            let tf = wrapped(attr(text, ui(13.5), Palette.text), x: 12, y: 10, width: innerW - 24, limit: 800)
            box.addSubview(tf)
            box.frame = NSRect(x: padX, y: y, width: innerW, height: tf.frame.height + 20)
            doc.addSubview(box)
            y = box.frame.maxY

        case .error(let msg):
            let box = FillView()
            box.fill = Palette.diffDelFill
            box.border = Palette.red
            box.borderWidth = 1
            box.radius = 8
            let tf = wrapped(attr("◆ " + msg, ui(13, .semibold), Palette.red), x: 12, y: 10, width: innerW - 24, limit: 160)
            box.addSubview(tf)
            box.frame = NSRect(x: padX, y: y, width: innerW, height: tf.frame.height + 20)
            doc.addSubview(box)
            y = box.frame.maxY

        case .file(let canonicalPath, let lines):
            if let canonicalPath, !canonicalPath.isEmpty {
                let pf = wrapped(attr(canonicalPath, mono(11.5), Palette.secondary), x: padX, y: y, width: innerW, limit: 40)
                doc.addSubview(pf)
                y += pf.frame.height + 4
            }
            let lang = SyntaxLanguage.from(path: canonicalPath)
            let maxDigits = max(2, String(lines.map(\.number).max() ?? 1).count)
            let gutterW = CGFloat(maxDigits) * 8 + 26
            let box = FillView()
            box.fill = Palette.box
            box.border = Palette.line
            box.borderWidth = 1
            box.radius = 8
            var by: CGFloat = 8
            let codeFont = mono(12.5)
            let numFont = mono(11.5)
            for l in lines {
                let codeAttr = highlightLine(l.text.isEmpty ? " " : l.text, language: lang, font: codeFont)
                let cf = wrapped(codeAttr, x: gutterW + 8, y: by + 2, width: innerW - gutterW - 18, limit: 240)
                let rh = max(20, cf.frame.height + 4)
                if l.highlighted {
                    let band = FillView(frame: NSRect(x: 1, y: by, width: innerW - 2, height: rh))
                    band.fill = Palette.lineHighlightFill
                    band.borderWidth = 0
                    box.addSubview(band)
                    let mark = NSTextField(labelWithAttributedString: attr("▶", ui(10.5, .bold), Palette.accent))
                    mark.sizeToFit()
                    mark.frame.origin = NSPoint(x: 6, y: by + (rh - mark.frame.height) / 2)
                    box.addSubview(mark)
                }
                let nf = wrapped(attr("\(l.number)", numFont, Palette.secondary), x: 18, y: by + 2.5, width: gutterW - 22, align: .right, limit: 24)
                box.addSubview(nf)
                box.addSubview(cf)
                by += rh
            }
            box.frame = NSRect(x: padX, y: y, width: innerW, height: by + 8)
            doc.addSubview(box)
            y = box.frame.maxY

        case .diff(let canonicalPath, let lines):
            if let canonicalPath, !canonicalPath.isEmpty {
                let pf = wrapped(attr(canonicalPath, mono(11.5), Palette.secondary), x: padX, y: y, width: innerW, limit: 40)
                doc.addSubview(pf)
                y += pf.frame.height + 4
            }
            let lang = SyntaxLanguage.from(path: canonicalPath)
            let box = FillView()
            box.fill = Palette.box
            box.border = Palette.line
            box.borderWidth = 1
            box.radius = 8
            var by: CGFloat = 8
            let codeFont = mono(12.5)
            for l in lines {
                let rendered: NSMutableAttributedString
                var rowFill: NSColor? = nil
                switch l.kind {
                case .hunkHeader:
                    rendered = attr(l.text, mono(11.5, .semibold), Palette.secondary)
                case .meta:
                    rendered = attr(l.text, mono(11.5), Palette.secondary)
                case .add:
                    rowFill = Palette.diffAddFill
                    let body = l.text.hasPrefix("+") ? String(l.text.dropFirst()) : l.text
                    rendered = attr("+", mono(12.5, .bold), Palette.create)
                    rendered.append(highlightLine(body, language: lang, font: codeFont))
                case .remove:
                    rowFill = Palette.diffDelFill
                    let body = l.text.hasPrefix("-") ? String(l.text.dropFirst()) : l.text
                    rendered = attr("-", mono(12.5, .bold), Palette.red)
                    rendered.append(highlightLine(body, language: lang, font: codeFont))
                case .context:
                    let body = l.text.hasPrefix(" ") ? String(l.text.dropFirst()) : l.text
                    rendered = attr(" ", codeFont, Palette.secondary)
                    rendered.append(highlightLine(body.isEmpty ? " " : body, language: lang, font: codeFont))
                }
                let cf = wrapped(rendered, x: 10, y: by + 2, width: innerW - 20, limit: 240)
                let rh = max(20, cf.frame.height + 4)
                if let rowFill {
                    let band = FillView(frame: NSRect(x: 1, y: by, width: innerW - 2, height: rh))
                    band.fill = rowFill
                    band.borderWidth = 0
                    box.addSubview(band)
                }
                box.addSubview(cf)
                by += rh
            }
            box.frame = NSRect(x: padX, y: y, width: innerW, height: by + 8)
            doc.addSubview(box)
            y = box.frame.maxY
        }

        return y
    }
}
