import AppKit
import Carbon.HIToolbox

func registerMenuTests() {
    test("menu: a request is logged by what the window showed, and only names") {
        _ = freshDir()
        let u = Use(verb: "write", service: "1Password", items: [Item(account: "", vault: "Private", item: "github", field: "password")], everything: false, forName: nil, command: [])
        var c = fakeCaller()
        c.chain = [ChainLink(name: "claude", path: "/x/claude", interpreter: false, session: "demo-app-21"), ChainLink(name: "ffsop", path: c.path!, interpreter: false)]
        let e = entry(panelModel(headers: [theHeader], use: u, caller: c, status: known), verb: "write", outcome: "approved")
        check(e.who == "demo-app-21", "who: \(e.who)")
        check(e.what == ["1Password › Private › github · password"], "what: \(e.what)")
        appendLog(e)
        var other = e
        other.outcome = "denied"
        appendLog(other)
        check(readLog(last: 10).map(\.outcome) == ["denied", "approved"], "newest first")
        check(readLog(last: 1).count == 1, "last 1")
    }
    test("the agent's reason: cleaned and cut, spoken, shown, in the Waiting list, and never logged") {
        _ = freshDir()
        func req(_ reason: Any) throws -> Request {
            let j: [String: Any] = ["v": 1, "blob": goodBlob, "use": ["verb": "read", "items": [["vault": "Private", "item": "github"]], "reason": reason]]
            return try parseRequest(JSONSerialization.data(withJSONObject: j))
        }
        let r = try req("  rotating\n the\tCI   token \u{202E}now ")
        check(r.use?.reason == "rotating the CI token now", "cleaned to one line: \(r.use?.reason ?? "nil")")
        let long = try req(String(repeating: "word ", count: 60)).use?.reason ?? ""
        check(long.count == maxReason && long.hasSuffix("…"), "cut at \(maxReason): \(long.count)")
        let blank = try req(" \n\t ").use?.reason, short = try req("short").use?.reason
        check(blank == nil && short == "short", "blank is none")
        for bad: Any in [7, true, ["x"], ["a": "b"], NSNull()] { check(fails("bad_request") { try req(bad) }, "not a string: \(bad)") }

        var c = fakeCaller()
        c.chain = [ChainLink(name: "claude", path: "/x/claude", interpreter: false, session: "demo-app-21"), ChainLink(name: "ffsop", path: c.path!, interpreter: false)]
        var u = r.use!
        u.reason = "rotating\nthe CI token"   // a Use built elsewhere is cleaned too
        let m = panelModel(headers: [theHeader], use: u, caller: c, status: known)
        check(m.reason == "rotating the CI token", "carried: \(m.reason ?? "nil")")
        check(m.spoken.contains("in Private. Its reason: “rotating the CI token”. Use Touch ID"), "spoken after the request: \(m.spoken)")
        u.reason = nil
        let plain = panelModel(headers: [theHeader], use: u, caller: c, status: known)
        check(plain.reason == nil && !plain.spoken.contains("reason"), "none, none said")
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let with = PanelView(model: m, authView: NSView(), target: nil, cancel: nil), without = PanelView(model: plain, authView: NSView(), target: nil, cancel: nil)
        let bars = all(with).compactMap { $0 as? ReasonBar }
        check(bars.count == 1 && all(without).allSatisfy { !($0 is ReasonBar) }, "a bar only with a reason")
        let words = bars.first.map { all($0).compactMap { ($0 as? NSTextField)?.stringValue } } ?? []
        check(words == ["rotating the CI token"], "its words alone: \(words)")
        check(!all(with).contains { ($0 as? NSTextField)?.stringValue.contains("says") == true }, "no says")
        check(bars.first.map { $0.frame.minY == 0 && $0.frame.width == with.frame.width && $0.frame.height == denyHeight } == true, "across the top, DENY's height")
        check(with.frame.height == without.frame.height + denyHeight, "the window grows by the bar alone")
        u.reason = String(repeating: "word ", count: 60)
        let capped = PanelView(model: panelModel(headers: [theHeader], use: u, caller: c, status: known), authView: NSView(), target: nil, cancel: nil)
        let tall = all(capped).compactMap { $0 as? ReasonBar }.first?.frame.height ?? 0
        check(tall > denyHeight && tall <= 120, "a long reason wraps in the bar, and stays short: \(tall)")

        let w = entry(m, verb: "read", outcome: "waiting")
        check(w.reason == "rotating the CI token", "the Waiting list has it")
        check(menuLines(waiting: [w], services: [], recent: []).contains("    “rotating the CI token”"), "and shows it")
        appendLog(entry(m, verb: "read", outcome: "approved"))
        let raw = String(decoding: (try? Data(contentsOf: try logFile())) ?? Data(), as: UTF8.self)
        check(!raw.isEmpty && !raw.contains("rotating") && !raw.contains("reason"), "never logged: \(raw)")
    }
    test("the reason's bar is in the speaker's own colour, readable, with a tail hung at the border") {
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        // The icon's own pairing, as it is: Claude's white on orange, a tile's white letter on its colour.
        let orange = NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)
        let claude = Palette.speech((orange, .white))
        check(Palette.hex(claude.fill) == 0xD97757 && Palette.hex(claude.text) == 0xFFFFFF, "Claude's orange, with its white")
        let ffsop = Palette.speech((tileColor("ffsop"), .white))
        check(Palette.hex(ffsop.fill) == Palette.hex(tileColor("ffsop")) && Palette.hex(ffsop.text) == 0xFFFFFF, "a tile as it is, with its white letter")
        check(Palette.speech(nil).fill === Palette.reason && Palette.speech((.gray, .white)).fill === Palette.reason, "no colour, or grey: the slate")
        check(Palette.speech(nil).text == .white, "the slate's text is white")
        for (name, r) in Palette.largeTextPairs() { check(r >= Palette.largeText, "\(name) is \(r):1") }
        check(Palette.iconPairs().count == tileColours.count, "the tiles' pairs are recorded")
        // An icon's mark: a white mark on a colour, and a dark one.
        func icon(_ fill: NSColor, _ mark: NSColor) -> NSImage {
            NSImage(size: NSSize(width: 32, height: 32), flipped: false) { r in fill.setFill(); r.fill(); mark.setFill(); NSRect(x: 8, y: 8, width: 12, height: 12).fill(); return true }
        }
        check(Palette.hex(iconColours(icon(orange, .white))!.mark) == 0xFFFFFF, "white mark")
        check(Palette.hex(iconColours(icon(orange, .black))!.mark) == Palette.nearBlack, "dark mark")
        check(iconColours(icon(.gray, .white)) == nil, "a grey icon has no colour")

        let u = Use(verb: "read", service: "1Password", items: [Item(account: "", vault: "Private", item: "github", field: "")], everything: false, forName: nil, command: [], reason: "why")
        var agent = fakeCaller()
        agent.chain = [ChainLink(name: "Terminal", path: "/x/Terminal", interpreter: false), ChainLink(name: "claude", path: "/x/claude", interpreter: false, session: "demo-app-21"),
                       ChainLink(name: "ffsop", path: agent.path!, interpreter: false)]
        var short = fakeCaller()
        short.chain = [ChainLink(name: "Terminal", path: "/x/Terminal", interpreter: false), ChainLink(name: "ffsop", path: short.path!, interpreter: false)]
        var named = u
        named.forName = "hitsu"
        check(panelModel(headers: [theHeader], use: u, caller: agent, status: known).tree[panelModel(headers: [theHeader], use: u, caller: agent, status: known).speaker].session == "demo-app-21", "the agent speaks")
        for (what, c, use, status, open) in [("agent", agent, u, known, false), ("agent, tree open", agent, u, known, true), ("short", short, u, known, false),
                                             ("for a program", short, named, known, false), ("flagged caller", short, u, CallerStatus.new, false)] {
            let m = panelModel(headers: [theHeader], use: use, caller: c, status: status)
            let p = PanelView(model: m, authView: NSView(), target: nil, cancel: nil, treeOpen: open)
            guard let tail = all(p).compactMap({ $0 as? SpeechTail }).first, let bar = all(p).compactMap({ $0 as? ReasonBar }).first else { check(false, "\(what): parts"); continue }
            check(!tail.isHidden && tail.frame.minX == sideWidth && tail.frame.minY == bar.frame.maxY, "\(what): upright edge on the divider, top on the bar's bottom: \(tail.frame)")
            check(tail.frame.minX == tail.frame.minX.rounded() && tail.frame.minY == tail.frame.minY.rounded() && tail.frame.width == tail.frame.width.rounded(), "\(what): on whole points")
            if let side = all(p).first(where: { ($0 as? FillView)?.fill == Palette.box }) { check(side.frame.maxX == tail.frame.minX, "\(what): the side's edge is the tail's") }
            check(tail.fill === bar.fill, "\(what): the tail is the bar's colour")
            if m.tree[m.speaker].tag != nil { check(bar.fill === Palette.reason, "\(what): a flagged row is never red, it is the slate") }
            if what == "for a program" { check(Palette.hex(bar.fill!) == Palette.hex(tileColor("hitsu")), "\(what): hitsu's colour") }
        }
        var none = u
        none.reason = nil
        let quiet = PanelView(model: panelModel(headers: [theHeader], use: none, caller: agent, status: known), authView: NSView(), target: nil, cancel: nil)
        check(!all(quiet).contains { $0 is SpeechTail || $0 is ReasonBar }, "no reason: no bar, no tail")
    }
    test("even: the gap over the first row is the gap under the box, and the rows are evenly spaced") {
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        var outer = 0, inner = 0
        for sc in scenarios() where sc.error == nil && !sc.model.everything {
            let p = PanelView(model: sc.model, authView: NSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64)), target: nil, cancel: nil)
            let top = all(p).compactMap { $0 as? ReasonBar }.first?.frame.maxY ?? 0
            let deny = p.cancelButton.frame.minY
            guard let content = p.subviews.first(where: { $0.subviews.contains { $0 is FillView && ($0 as! FillView).radius == 12 } }),
                  let box = content.subviews.first(where: { ($0 as? FillView)?.radius == 12 }) else { continue }
            // What shows, top to bottom: the line icons and the box.
            let icons = content.subviews.filter { $0.identifier == contentIcon }.map { $0.frame.offsetBy(dx: 0, dy: content.frame.minY) }.sorted { $0.minY < $1.minY }
            let boxF = box.frame.offsetBy(dx: 0, dy: content.frame.minY)
            let side = all(p).compactMap { $0 as? TreeView }.first!.frame.height + 56 > deny - top   // the tree sets the height: the items are centred
            if let first = icons.first, !side, sc.model.heading == nil {
                check(abs((first.minY - top) - (deny - boxF.maxY)) < 1, "\(sc.name): outer \(first.minY - top) and \(deny - boxF.maxY)")
                outer += 1
            }
            let stack = icons + [boxF]
            let gaps = zip(stack, stack.dropFirst()).map { $1.minY - $0.maxY }
            check(Set(gaps.map { Int($0.rounded()) }).count <= 1 && gaps.allSatisfy { abs($0 - 16) < 1 }, "\(sc.name): inner gaps \(gaps)")
            if gaps.count > 1 { inner += 1 }
        }
        check(outer >= 8 && inner >= 8, "measured \(outer) outer and \(inner) inner")
    }
    test("one size: the service's icon, the vaults' and the items' are the same size in every window") {
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        var lists = 0, singles = 0
        for sc in scenarios() {
            let p = PanelView(model: sc.model, authView: NSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64)), target: nil, cancel: nil, error: sc.error)
            let icons = all(p).filter { $0.identifier == contentIcon }
            let sizes = Set(icons.map { "\($0.frame.width)x\($0.frame.height)" })
            check(icons.count >= 1 && sizes.count == 1, "\(sc.name): \(sizes)")
            if sizes == ["44.0x44.0"] { singles += 1 } else if sizes == ["32.0x32.0"] { lists += 1 }
            // And the tree is not part of it.
            check(!all(p).contains { $0 is TreeView && all($0).contains { $0.identifier == contentIcon } }, "\(sc.name): the tree keeps its own sizes")
        }
        check(singles >= 10 && lists >= 5 && singles + lists == scenarios().count, "44 for one item (\(singles)), 32 in a list (\(lists))")
    }
    test("menu: the log keeps its tail when it grows") {
        _ = freshDir()
        let e = LogEntry(time: "2026-01-01T00:00:00Z", who: String(repeating: "w", count: 600), verb: "read", what: ["x"], outcome: "approved")
        for _ in 0..<1000 { appendLog(e) }
        let size = (try? Data(contentsOf: try logFile()))?.count ?? 0
        let lines = readLog(last: 2000).count
        check(size <= logLimit + 1000 && lines < 1000 && lines >= logKeep, "size \(size), \(lines) lines")
        try writeFile(try logFile(), Data("not json\n".utf8))
        check(readLog(last: 5).isEmpty, "a broken line is skipped")
    }
    test("menu: waiting requests, and stale ones cleared") {
        _ = freshDir()
        enqueue(LogEntry(time: "2026-01-01T00:00:00Z", who: "a", verb: "read", what: [], outcome: "waiting"))
        check(waiting().map(\.who) == ["a"], "mine")
        check(waiting(alive: { _ in false }).isEmpty && waiting().isEmpty, "a dead one is removed")
        enqueue(LogEntry(time: "2026-01-01T00:00:00Z", who: "a", verb: "read", what: [], outcome: "waiting"))
        unqueue()
        check(waiting().isEmpty, "unqueued")
    }
    test("menu: the count beside the icon, and its label") {
        check(statusTitle(waiting: 0) == ("", "Inkan"), "none: nothing extra")
        check(statusTitle(waiting: 1) == ("1", "Inkan, 1 waiting"), "one")
        check(statusTitle(waiting: 2) == ("2", "Inkan, 2 waiting"), "two")
    }
    test("menu: the shortcut parses, and goes through config.json and back") {
        _ = freshDir()
        check(Shortcut(keyCode: 34, flags: [.shift], chars: "i") == nil, "shift alone is not enough")
        check(Shortcut(keyCode: 34, flags: [], chars: "i") == nil, "a bare key is not a shortcut")
        check(Shortcut(keyCode: 34, flags: [.control], chars: "\u{9}") == nil, "a control character is not a name")
        let s = Shortcut(keyCode: 40, flags: [.control, .option, .command, .capsLock], chars: "k")!
        check(s.display == "⌃⌥⌘K" && s.flags == [.control, .option, .command], "display \(s.display), caps lock dropped")
        check(s.carbonModifiers == UInt32(controlKey | optionKey | cmdKey), "carbon \(s.carbonModifiers)")
        check(Shortcut(keyCode: 49, flags: [.option], chars: " ")?.display == "⌥Space", "named key")
        check(loadConfig() == Config(), "none by default")
        try saveConfig(Config(shortcut: s))
        check(loadConfig().shortcut == s, "round trip")
        try saveConfig(Config(shortcut: nil))
        check(loadConfig().shortcut == nil, "cleared")
        try writeFile(try configFile(), Data(#"{"shortcut":{"keyCode":40,"modifiers":0,"key":"K"}}"#.utf8))
        check(loadConfig().shortcut == nil, "a hand-edited bare key is refused")
        try writeFile(try configFile(), Data("not json".utf8))
        check(loadConfig() == Config(), "a broken file is no shortcut")
    }
    test("settings: the focus choice goes through config.json, and a bad one is the default") {
        _ = freshDir()
        let s = Shortcut(keyCode: 40, flags: [.control, .option], chars: "k")!
        check(loadConfig().focus == .queue, "the queue by default")
        for f in Focus.allCases {
            try saveConfig(Config(shortcut: s, focus: f))
            check(loadConfig() == Config(shortcut: s, focus: f), "round trip \(f)")
        }
        try writeFile(try configFile(), Data(#"{"focus":"loud","shortcut":{"keyCode":40,"modifiers":786432,"key":"K"}}"#.utf8))
        check(loadConfig() == Config(shortcut: s, focus: .queue), "a bad focus alone falls back: \(loadConfig())")
        try writeFile(try configFile(), Data(#"{"focus":"hidden","shortcut":{"keyCode":40,"modifiers":0,"key":"K"}}"#.utf8))
        check(loadConfig() == Config(shortcut: nil, focus: .hidden), "a bad shortcut alone falls back")
        try writeFile(try configFile(), Data(#"{"focus":7}"#.utf8))
        check(loadConfig() == Config(), "wrong type")
    }
    test("settings: what the window does, by the setting and VoiceOver") {
        check(focusBehaviour(.background, voiceOver: false) == .background, "background")
        check(focusBehaviour(.forward, voiceOver: false) == .forward, "forward")
        check(focusBehaviour(.hidden, voiceOver: false) == .hidden, "hidden")
        check(focusBehaviour(.queue, voiceOver: false) == .background, "a window from the queue, or from the one-shot with the queue set, waits in the background")
        check(Focus.allCases.allSatisfy { focusBehaviour($0, voiceOver: true) == .forward }, "VoiceOver always gets the keyboard")
    }
    test("settings: the window shows and saves both") {
        let v = SettingsView(config: Config(shortcut: Shortcut(keyCode: 40, flags: [.command, .option], chars: "k"), focus: .hidden))
        var got: Config?
        v.onChange = { got = $0 }
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let radios = all(v).compactMap { $0 as? NSButton }.filter { focusTitles.map(\.1).contains($0.title) }
        check(radios.count == 4 && radios.filter { $0.state == .on }.map(\.title) == [focusTitles[3].1], "one choice, the saved one")
        check(all(v).contains { ($0 as? NSTextField)?.stringValue == "⌥⌘K" }, "the binding shown")
        radios[2].performClick(nil)
        check(got?.focus == .forward && got?.shortcut != nil && radios.filter { $0.state == .on }.count == 1, "picked: \(String(describing: got))")
        v.keyField.onChange(nil)
    }
    test("menu: the shortcut brings the oldest waiting window forward") {
        _ = freshDir()
        let d = try queueDir()
        for (pid, t) in [(300, "2026-01-01T00:00:02Z"), (100, "2026-01-01T00:00:01Z"), (200, "2026-01-01T00:00:03Z")] {
            try writeFile(d.appendingPathComponent("\(pid).json"), JSONEncoder().encode(LogEntry(time: t, who: "\(pid)", verb: "read", what: [], outcome: "waiting")))
        }
        let ws = waiters(alive: { _ in true })
        check(ws.map(\.pid) == [100, 300, 200], "oldest first: \(ws.map(\.pid))")
        check(frontWaiter(ws, showing: { _ in true }) == 100, "the oldest")
        check(frontWaiter(ws, showing: { $0 != 100 }) == 300, "the oldest whose window is up")
        check(frontWaiter(ws, showing: { _ in false }) == nil && frontWaiter([], showing: { _ in true }) == nil, "none: nothing")
    }
    test("menu: the lines it shows") {
        let now = ISO8601DateFormatter().date(from: "2026-11-27T01:00:00Z")!
        let r = [LogEntry(time: "2026-11-27T00:34:00Z", who: "demo-app-21", verb: "write", what: ["Private › github · password", "Private › npm"], outcome: "approved")]
        let lines = menuLines(waiting: [], services: [Service(name: "ffsop", socket: "", status: "connected")], recent: r, now: now)
        check(lines.contains("  Nothing") && lines.contains("Services"), "\(lines)")
        check(lines.contains { $0?.contains("demo-app-21 · write Private › github · password and 1 more · approved") == true }, "\(lines)")
        check(!menuLines(waiting: [], services: [], recent: [], now: now).contains("Services"), "no services, no heading")
    }
    test("menu: a service's status over its socket") {
        let d = tempDir(), p = d.appendingPathComponent("s.sock").path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &a.sun_path) { b in for (i, c) in p.utf8.enumerated() { b[i] = c } }
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        listen(fd, 1)
        Thread.detachNewThread {
            let c = accept(fd, nil, nil)
            var buf = [UInt8](repeating: 0, count: 100)
            _ = read(c, &buf, 100)
            let r = Array("{\"out\":\"not connected\",\"action\":\"connect\"}\n".utf8)
            _ = write(c, r, r.count)
            close(c)
        }
        check(serviceStatus(p) == "not connected", "status")
        close(fd)
        check(serviceStatus(d.appendingPathComponent("none.sock").path) == nil, "no socket")
    }
}
