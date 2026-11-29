import AppKit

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
    test("the reason's bar is in the speaker's colour, deepened to 7:1, with a tail level with its row") {
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        // The clamp: every hue, saturation and brightness comes out with white on it at 7:1, or as the slate.
        for h in stride(from: 0.0, to: 1.0, by: 1.0 / 72) { for sat in [0.2, 0.5, 1.0] { for b in [0.2, 0.6, 1.0] {
            let out = Palette.speech(NSColor(colorSpace: .sRGB, hue: h, saturation: sat, brightness: b, alpha: 1))
            check(out === Palette.reason || Palette.ratio(0xFFFFFF, Palette.hex(out)) >= 7, "h \(h) s \(sat) b \(b): \(Palette.ratio(0xFFFFFF, Palette.hex(out)))")
        } } }
        for n in ["hitsu", "ffsop", "shuhi", "terraform", "task", "zsh"] { check(Palette.ratio(0xFFFFFF, Palette.hex(Palette.speech(tileColor(n)))) >= 7, "tile \(n)") }
        check(Palette.speech(nil) === Palette.reason && Palette.speech(.gray) === Palette.reason, "no colour, or grey: the slate")

        let u = Use(verb: "read", service: "1Password", items: [Item(account: "", vault: "Private", item: "github", field: "")], everything: false, forName: nil, command: [], reason: "why")
        var agent = fakeCaller()
        agent.chain = [ChainLink(name: "Terminal", path: "/x/Terminal", interpreter: false), ChainLink(name: "zsh", path: "/bin/zsh", interpreter: true),
                       ChainLink(name: "claude", path: "/x/claude", interpreter: false, session: "demo-app-21"), ChainLink(name: "task", path: "/x/task", interpreter: false),
                       ChainLink(name: "ffsop", path: agent.path!, interpreter: false)]
        var short = fakeCaller()
        short.chain = [ChainLink(name: "Terminal", path: "/x/Terminal", interpreter: false), ChainLink(name: "ffsop", path: short.path!, interpreter: false)]
        var named = u
        named.forName = "hitsu"
        for (what, c, use, status, open) in [("agent", agent, u, known, false), ("agent, tree open", agent, u, known, true), ("short", short, u, known, false),
                                             ("for a program", short, named, known, false), ("flagged caller", short, u, CallerStatus.new, false)] {
            let m = panelModel(headers: [theHeader], use: use, caller: c, status: status)
            let p = PanelView(model: m, authView: NSView(), target: nil, cancel: nil, treeOpen: open)
            let row = m.tree[m.speaker]
            check(row.strong || m.speaker == m.tree.count - 1, "\(what): speaks from \(row.name)")
            guard let tree = all(p).compactMap({ $0 as? TreeView }).first, let centre = tree.speakerCentre,
                  let tail = all(p).compactMap({ $0 as? SpeechTail }).first, let bar = all(p).compactMap({ $0 as? ReasonBar }).first else { check(false, "\(what): parts"); continue }
            check(!tail.isHidden && abs(tail.frame.midY - (tree.frame.minY + centre)) < 0.5 && tail.frame.maxX == sideWidth, "\(what): tail level with the row")
            check(tail.fill === bar.fill, "\(what): the tail is the bar's colour")
            let colour = bar.fill!
            check(colour === Palette.reason || Palette.ratio(0xFFFFFF, Palette.hex(colour)) >= 7, "\(what): 7:1")
            if row.tag != nil { check(colour === Palette.reason, "\(what): a flagged row is never red, it is the slate") }
            if what == "for a program" { check(Palette.hex(colour) == Palette.hex(Palette.speech(tileColor("hitsu"))), "\(what): hitsu's colour") }
        }
        check(panelModel(headers: [theHeader], use: u, caller: agent, status: known).tree[panelModel(headers: [theHeader], use: u, caller: agent, status: known).speaker].session == "demo-app-21", "the agent speaks")
        var none = u
        none.reason = nil
        let quiet = PanelView(model: panelModel(headers: [theHeader], use: none, caller: agent, status: known), authView: NSView(), target: nil, cancel: nil)
        check(!all(quiet).contains { $0 is SpeechTail || $0 is ReasonBar }, "no reason: no bar, no tail")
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
