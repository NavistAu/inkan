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

/// What the prompt does when a request arrives.
enum Focus: String, Codable, CaseIterable {
    case queue        // no window until the person asks for it (the agent's; the default). Without the agent, as background
    case background   // no keyboard, behind the front app in ⌘Tab
    case forward      // takes the keyboard at once
    case hidden       // no keyboard, not in ⌘Tab: reached by the shortcut only
}

/// What the prompt does: VoiceOver always gets the keyboard, so it can read the request.
func focusBehaviour(_ setting: Focus, voiceOver: Bool) -> Focus { voiceOver ? .forward : setting == .queue ? .background : setting }

/// The data folder's config.json. Each setting falls back to its default alone if it is missing or bad.
struct Config: Codable, Equatable {
    var shortcut: Shortcut?
    var focus: Focus = .queue

    init(shortcut: Shortcut? = nil, focus: Focus = .queue) {
        self.shortcut = shortcut
        self.focus = focus
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shortcut = (try? c.decodeIfPresent(Shortcut.self, forKey: .shortcut)) ?? nil
        focus = (try? c.decodeIfPresent(Focus.self, forKey: .focus)) ?? .queue
    }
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

/// The window to bring forward: the oldest waiting request whose window is up; the rest wait unseen for the lock.
func frontWaiter(_ ws: [(pid: pid_t, entry: LogEntry)], showing: (pid_t) -> Bool) -> pid_t? { ws.first { showing($0.pid) }?.pid }

/// The processes with a window on screen: owners only, which needs no permission.
func windowOwners() -> Set<pid_t> {
    let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    return Set(list.compactMap { $0[kCGWindowOwnerPID as String] as? Int32 })
}

/// The person asked (the shortcut, the menu's Waiting list, the icon): the agent shows its oldest request, or brings
/// its window forward; with no agent, a one-shot window's process becomes active. On that the window takes the keyboard.
func bringWaitingForward() {
    if let agent = askAgentToShow() { return activateWhenShown(agent) }
    guard let pid = frontWaiter(waiters(), showing: windowOwners().contains), let app = NSRunningApplication(processIdentifier: pid),
          app.activate(options: [.activateIgnoringOtherApps]) else { NSSound.beep(); return }
}

/// The agent draws its window a moment after it is asked: activated once it is up, for at most a second.
private func activateWhenShown(_ pid: pid_t, tries: Int = 10) {
    if windowOwners().contains(pid) { _ = NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateIgnoringOtherApps]); return }
    guard tries > 0 else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { activateWhenShown(pid, tries: tries - 1) }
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
