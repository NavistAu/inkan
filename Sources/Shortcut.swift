import AppKit
import Carbon.HIToolbox

// The menu's shortcut: a key the person chose that brings the waiting window forward with the keyboard,
// so Esc denies and the sensor approves. It approves nothing itself: only a touch does.

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt   // NSEvent.ModifierFlags: command, control, option, shift only
    var key: String       // what the key says, for the menu

    static let allowed: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    /// A key pressed in the recorder. Nil without ⌘, ⌃ or ⌥: a bare key would be taken from every app.
    init?(keyCode: UInt16, flags: NSEvent.ModifierFlags, chars: String?) {
        let mods = flags.intersection(Shortcut.allowed)
        guard !mods.intersection([.command, .control, .option]).isEmpty else { return nil }
        let names: [UInt16: String] = [49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 117: "⌦", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑",
                                       122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
        guard let key = names[keyCode] ?? chars.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }), !key.isEmpty,
              key.count <= 5, key.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        self.keyCode = UInt32(keyCode)
        self.modifiers = mods.rawValue
        self.key = key
    }

    init(from decoder: Decoder) throws {   // a hand-edited config.json passes the recorder's checks too
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let code = try c.decode(UInt16.self, forKey: .keyCode), raw = try c.decode(UInt.self, forKey: .modifiers)
        guard let s = Shortcut(keyCode: code, flags: NSEvent.ModifierFlags(rawValue: raw), chars: try c.decode(String.self, forKey: .key)) else {
            throw DecodingError.dataCorruptedError(forKey: .modifiers, in: c, debugDescription: "not a shortcut")
        }
        self = s
    }

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var display: String {
        [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { flags.contains($0.0) }.map(\.1).joined() + key
    }

    var carbonModifiers: UInt32 {
        [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)]
            .filter { flags.contains($0.0) }.reduce(0) { $0 | UInt32($1.1) }
    }
}

struct Config: Codable, Equatable {
    var shortcut: Shortcut?
}

func configFile() throws -> URL { try dataDir().appendingPathComponent("config.json") }

/// The config, or an empty one if there is none or it does not parse.
func loadConfig() -> Config {
    guard let url = try? configFile(), let data = try? Data(contentsOf: url) else { return Config() }
    return (try? JSONDecoder().decode(Config.self, from: data)) ?? Config()
}

func saveConfig(_ c: Config) throws {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try writeFile(try configFile(), try enc.encode(c))
}

/// The window to bring forward: the oldest waiting request whose window is up (a regular app); the rest wait unseen.
func frontWaiter(_ ws: [(pid: pid_t, entry: LogEntry)], showing: (pid_t) -> Bool) -> pid_t? { ws.first { showing($0.pid) }?.pid }

/// The shortcut was pressed: the window's process becomes active, and on that the window takes the keyboard.
func bringWaitingForward() {
    let showing: (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.activationPolicy == .regular }
    guard let pid = frontWaiter(waiters(), showing: showing), let app = NSRunningApplication(processIdentifier: pid),
          app.activate(options: [.activateIgnoringOtherApps]) else { NSSound.beep(); return }
}

/// One system-wide hotkey through Carbon: needs no Accessibility permission.
final class HotKey {
    private var ref: EventHotKeyRef?
    private static var handler: EventHandlerRef?

    init() {
        guard HotKey.handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in bringWaitingForward(); return noErr }, 1, &spec, nil, &HotKey.handler)
    }

    func register(_ s: Shortcut?) {
        unregister()
        guard let s else { return }
        let id = EventHotKeyID(signature: OSType(0x494E_4B4E), id: 1)   // "INKN"
        if RegisterEventHotKey(s.keyCode, s.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref) != noErr { ref = nil; NSSound.beep() }
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}

/// "Shortcut…": press the keys you want. Esc cancels; Clear removes it.
final class ShortcutRecorder: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private let note = NSTextField(labelWithString: "")
    private var monitor: Any?
    private let done: (Shortcut??) -> Void   // .some(nil) clears; nil cancels

    init(current: Shortcut?, done: @escaping (Shortcut??) -> Void) {
        self.done = done
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 150), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        panel.title = "Inkan’s shortcut"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let ask = NSTextField(labelWithString: "Press the keys that bring the waiting window forward.")
        ask.font = .systemFont(ofSize: 15)
        note.font = .systemFont(ofSize: 15)
        note.stringValue = "Now: " + (current?.display ?? "none") + ". Esc cancels."
        let clear = NSButton(title: "Clear", target: self, action: #selector(clearClicked))
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        for b in [clear, cancel] { b.font = .systemFont(ofSize: 15); b.refusesFirstResponder = true }   // keys go to the recorder, not a button
        let buttons = NSStackView(views: [clear, cancel])
        let stack = NSStackView(views: [ask, note, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        panel.contentView = stack
    }

    func show() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            if e.keyCode == 53 && e.modifierFlags.intersection(Shortcut.allowed).isEmpty { self.finish(nil); return nil }
            if let s = Shortcut(keyCode: e.keyCode, flags: e.modifierFlags, chars: e.charactersIgnoringModifiers) { self.finish(.some(s)) }
            else { self.note.stringValue = "Hold ⌘, ⌃ or ⌥ with a key. Esc cancels." }
            return nil
        }
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func clearClicked() { finish(.some(nil)) }
    @objc private func cancelClicked() { finish(nil) }
    func windowWillClose(_ notification: Notification) { finish(nil) }

    private func finish(_ r: Shortcut??) {
        guard let m = monitor else { return }   // once
        NSEvent.removeMonitor(m)
        monitor = nil
        panel.orderOut(nil)
        done(r)
    }
}
