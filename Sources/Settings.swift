import AppKit

// The menu's Settings window: the shortcut, and what a request's window does when it arrives. Saved to
// config.json as they change; the shortcut re-registers at once, the focus applies to the next window.

let focusTitles: [(Focus, String)] = [
    (.queue, "Wait in the queue until you ask: the shortcut, or Inkan in the menu bar"),
    (.background, "Wait in the background (reach it with ⌘Tab or the shortcut)"),
    (.forward, "Bring it forward with the keyboard"),
    (.hidden, "Wait in the background, out of ⌘Tab (shortcut only)"),
]

/// The settings, as one view: drawn by the window, and by `make render` without one.
final class SettingsView: NSView {
    let keyField = KeyField()
    private var radios: [(Focus, NSButton)] = []
    var onChange: (Config) -> Void = { _ in }
    private(set) var config: Config

    init(config: Config) {
        self.config = config
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
        keyField.shortcut = config.shortcut
        keyField.onChange = { [weak self] s in self?.config.shortcut = s; self?.changed() }

        let shortcutRow = NSStackView(views: [label("Bring the waiting window forward", size: 14), NSView(), keyField])
        shortcutRow.distribution = .fill
        let shortcut = group([shortcutRow, note("From any app, it gives the waiting window the keyboard: Esc denies, the sensor approves. The key never approves anything itself.")])

        radios = focusTitles.map { f, t in
            let b = NSButton(radioButtonWithTitle: t, target: self, action: #selector(picked(_:)))
            b.font = .systemFont(ofSize: 14)
            b.state = config.focus == f ? .on : .off
            return (f, b)
        }
        let choices = NSStackView(views: radios.map(\.1))
        choices.orientation = .vertical
        choices.alignment = .leading
        choices.spacing = 10
        let focus = group([choices, note("The queue needs Inkan's agent; without it, the window waits in the background. With VoiceOver on, the window always takes the keyboard, so VoiceOver can read the request.")])

        let stack = NSStackView(views: [header("Shortcut"), shortcut, header("When a request arrives"), focus])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(22, after: shortcut)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 24, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for g in [shortcut, focus] { g.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: 600),
        ])
        setFrameSize(stack.fittingSize)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func picked(_ sender: NSButton) {
        guard let f = radios.first(where: { $0.1 === sender })?.0 else { return }
        for (_, b) in radios { b.state = b === sender ? .on : .off }
        config.focus = f
        changed()
    }

    private func changed() { onChange(config) }

    private func label(_ s: String, size: CGFloat) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size)
        return l
    }

    private func header(_ s: String) -> NSView {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: 15, weight: .semibold)
        l.setAccessibilityRole(.staticText)
        let wrap = NSStackView(views: [l])
        wrap.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
        return wrap
    }

    private func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: 13)
        l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = 600 - 48 - 32
        return l
    }

    /// A rounded box, as System Settings groups its rows.
    private func group(_ views: [NSView]) -> NSView {
        let box = GroupView()
        let inner = NSStackView(views: views)
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 12
        inner.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        inner.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor), inner.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            inner.topAnchor.constraint(equalTo: box.topAnchor), inner.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        for v in views { v.widthAnchor.constraint(equalTo: inner.widthAnchor, constant: -32).isActive = true }
        return box
    }
}

private final class GroupView: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: dark ? 1 : 0, alpha: dark ? 0.1 : 0.08).cgColor
        layer?.backgroundColor = NSColor(white: dark ? 1 : 1, alpha: dark ? 0.05 : 0.8).cgColor
    }
}

/// Click it, press the keys: the shortcut. Esc cancels; the (x) clears.
final class KeyField: NSView {
    var shortcut: Shortcut? { didSet { update() } }
    var recording = false { didSet { update(); onRecording(recording) } }
    var onChange: (Shortcut?) -> Void = { _ in }
    var onRecording: (Bool) -> Void = { _ in }
    private let text = NSTextField(labelWithString: "")
    private let clear = NSButton()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 32))
        wantsLayer = true
        layer?.cornerRadius = 7
        text.font = .systemFont(ofSize: 14, weight: .medium)
        text.alignment = .center
        text.translatesAutoresizingMaskIntoConstraints = false
        clear.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear the shortcut")
        clear.isBordered = false
        clear.imageScaling = .scaleProportionallyUpOrDown
        clear.contentTintColor = .tertiaryLabelColor
        clear.target = self
        clear.action = #selector(clearClicked)
        clear.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        addSubview(clear)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 240), heightAnchor.constraint(equalToConstant: 32),
            text.centerYAnchor.constraint(equalTo: centerYAnchor), text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            clear.centerYAnchor.constraint(equalTo: centerYAnchor), clear.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            clear.widthAnchor.constraint(equalToConstant: 16), clear.heightAnchor.constraint(equalToConstant: 16),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        update()
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); recording = true }
    override func accessibilityPerformPress() -> Bool { window?.makeFirstResponder(self); recording = true; return true }
    override func resignFirstResponder() -> Bool { if recording { recording = false }; return true }

    override func keyDown(with e: NSEvent) {
        if !recording && (e.keyCode == 49 || e.keyCode == 36) { recording = true; return }   // Space or Return starts, as a button would
        if !take(e) { super.keyDown(with: e) }
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool { take(e) }   // ⌘ keys come here, not to keyDown

    private func take(_ e: NSEvent) -> Bool {
        guard recording, e.type == .keyDown else { return false }
        if e.keyCode == 53 && e.modifierFlags.intersection(Shortcut.allowed).isEmpty { recording = false; return true }
        guard let s = Shortcut(keyCode: e.keyCode, flags: e.modifierFlags, chars: e.charactersIgnoringModifiers) else { NSSound.beep(); return true }
        shortcut = s
        recording = false
        onChange(s)
        return true
    }

    @objc private func clearClicked() {
        recording = false
        shortcut = nil
        onChange(nil)
    }

    private func update() {
        text.stringValue = recording ? "Press keys · Esc cancels" : shortcut?.display ?? "Click to record"
        text.textColor = recording ? .controlAccentColor : shortcut == nil ? .secondaryLabelColor : .labelColor
        clear.isHidden = shortcut == nil || recording
        setAccessibilityLabel("Shortcut: " + (recording ? "press the keys" : shortcut?.display ?? "none"))
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderWidth = recording ? 2 : 1
        layer?.borderColor = (recording ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
    }
    override var wantsUpdateLayer: Bool { true }
}

/// One Settings window for the menu.
final class SettingsWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let view: SettingsView

    init(config: Config, onChange: @escaping (Config) -> Void, onRecording: @escaping (Bool) -> Void) {
        view = SettingsView(config: config)
        view.onChange = onChange
        view.keyField.onRecording = onRecording
        window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Inkan Settings"
        window.contentView = view
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)   // not recording until clicked
    }

    func windowWillClose(_ notification: Notification) { view.keyField.recording = false }
}
