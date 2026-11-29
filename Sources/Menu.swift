import AppKit

// `inkan menu`: Inkan in the menu bar, started at login. It shows what is waiting, what services
// say, and what was asked lately. It approves nothing and opens nothing: only a window and a
// finger do that.

/// The status item's count and its spoken label, as data: nothing beside the icon while nothing waits.
func statusTitle(waiting n: Int) -> (title: String, label: String) { n > 0 ? ("\(n)", "Inkan, \(n) waiting") : ("", "Inkan") }

/// The menu's lines, as data: tested without a menu bar.
func menuLines(waiting: [LogEntry], services: [Service], recent: [LogEntry], now: Date = Date()) -> [String?] {
    func when(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter().date(from: iso) else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = Calendar.current.isDate(d, inSameDayAs: now) ? "HH:mm" : "d MMM HH:mm"
        return f.string(from: d)
    }
    func what(_ e: LogEntry) -> String {
        guard let first = e.what.first else { return "everything" }
        return e.what.count == 1 ? first : "\(first) and \(e.what.count - 1) more"
    }
    var lines: [String?] = ["Waiting"]
    lines += waiting.isEmpty ? ["  Nothing"] : waiting.flatMap { e -> [String?] in
        ["  \(e.who) asks to \(e.verb) \(what(e))"] + (e.reason.map { ["    “" + cut($0, 80) + "”"] } ?? [])
    }
    if !services.isEmpty {
        lines += [nil, "Services"]   // the menu adds each service, and its action, beneath
    }
    lines += [nil, "Recent"]
    lines += recent.isEmpty ? ["  Nothing yet"] : recent.map { "  \(when($0.time))  \($0.who) · \($0.verb) \(what($0)) · \($0.outcome)" }
    return lines
}

final class MenuController: NSObject, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let hotKey = HotKey()
    var config = loadConfig()
    var recorder: ShortcutRecorder?

    override init() {
        super.init()
        item.button?.imagePosition = .imageLeading
        hotKey.register(config.shortcut)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.hotKey.unregister() }
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        refreshIcon()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refreshIcon() }
    }

    /// The icon turns orange while something waits, with the count beside it in the menu bar's own text colour.
    func refreshIcon() {
        let n = waiting().count, t = statusTitle(waiting: n)
        guard let button = item.button, button.title != t.title || button.image == nil else { return }
        var image = NSImage(systemSymbolName: "touchid", accessibilityDescription: nil)
        if n > 0 { image = image?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.systemOrange])) }
        image?.isTemplate = n == 0   // a template follows a light or dark menu bar; the orange one is the same on both
        button.image = image
        button.title = t.title
        button.setAccessibilityLabel(t.label)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for line in menuLines(waiting: waiting(), services: services(), recent: readLog(last: 10)) {
            guard let line else { menu.addItem(.separator()); continue }
            let i = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            i.isEnabled = line.hasPrefix("  ")   // headings are greyed; entries read normally
            if !line.hasPrefix("  ") { i.attributedTitle = NSAttributedString(string: line, attributes: [.font: NSFont.menuFont(ofSize: 0).withWeight(.semibold)]) }
            menu.addItem(i)
            if line == "Services" {
                for s in services() {
                    let row = NSMenuItem(title: "  \(s.name): \(s.status)", action: nil, keyEquivalent: "")
                    menu.addItem(row)
                    if let a = s.action {
                        let act = NSMenuItem(title: "  \(a.prefix(1).uppercased() + a.dropFirst()) \(s.name)…", action: #selector(act(_:)), keyEquivalent: "")
                        act.target = self
                        act.representedObject = [s.socket, a]
                        menu.addItem(act)
                    }
                }
            }
        }
        menu.addItem(.separator())
        let key = NSMenuItem(title: "Shortcut: \(config.shortcut?.display ?? "none")…", action: #selector(recordShortcut), keyEquivalent: "")
        key.target = self
        key.toolTip = "A key that brings the waiting window forward, so Esc denies. Only a touch approves."
        menu.addItem(key)
        let quit = NSMenuItem(title: "Quit Inkan's menu", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.isEnabled = true
        menu.addItem(quit)
    }
}

extension MenuController {
    /// A click: the person asked. The service may now show a dialog of its own (1Password's).
    @objc func act(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [String], v.count == 2 else { return }
        DispatchQueue.global().async { _ = serviceAsk(v[0], v[1], timeout: 120) }
    }

    @objc func recordShortcut() {
        guard recorder == nil else { return }
        hotKey.unregister()   // so the current one can be pressed again, or a near one
        recorder = ShortcutRecorder(current: config.shortcut) { [weak self] r in
            guard let self else { return }
            if let r {
                self.config.shortcut = r
                do { try saveConfig(self.config) } catch { NSSound.beep() }
            }
            self.hotKey.register(self.config.shortcut)
            DispatchQueue.main.async { self.recorder = nil }   // not while the recorder is still finishing
        }
        recorder?.show()
    }
}

private extension NSFont {
    func withWeight(_ w: NSFont.Weight) -> NSFont { .systemFont(ofSize: pointSize, weight: w) }
}

func menuCommand() -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let controller = MenuController()
    withExtendedLifetime(controller) { app.run() }
    exit(0)
}
