import AppKit

// The break-it review's findings, each as a test.

func registerReviewTests() {
    test("review: other code in the caller is never known, recorded or locked to") {
        var c = fakeCaller()
        c.injectable = true
        check(assess(c, seen: Seen(entries: ["3f9c000000000000000000000000000000e21a": SeenEntry(path: c.path!, first: "", last: "", count: 9)])) == .injectable, "known by hash")
        check(decide(use: use([item()]), status: .injectable).0 == .full, "not Full")
        let before = Seen.load()
        try recordSeen(c)
        check(Seen.load() == before, "recorded")
        check(!injectable(pid: getpid()), "this build is hardened")
        check(injectable(pid: -1), "what cannot be read counts as open")
        var me = resolveCaller()
        me.injectable = true
        check(requirement(of: me) == nil && !meets(me, "identifier x"), "locked to")
    }
    test("review: programs that run what they are told") {
        for n in ["make", "xargs", "find", "git", "ssh", "uv", "just", "sudo", "python3.13t"] { check(runsScripts("/x/" + n), n) }
        for n in ["pythonist", "maker", "gitlab"] { check(!runsScripts("/x/" + n), n) }
    }
    test("review: nothing invisible in a name") {
        for u in ["\u{2800}", "\u{FFFC}", "\u{3164}", "\u{FFA0}", "\u{17B4}", "\u{180B}", "\u{FE0F}", "\u{E0100}"] { check(clean(u + u) == "", String(u.unicodeScalars.first!.value, radix: 16)) }
    }
    test("review: a slash with a mark on it is still a slash") {
        let r = try parseRequest(Data(#"{"v":1,"blob":"AAAA","use":{"verb":"read","for":"x/\u0358h","items":[]}}"#.utf8))
        check(r.use!.forName.map(hasSlash) == false, r.use!.forName ?? "nil")
        check(vaultPicture("1Password", "a/\u{358}b", in: URL(fileURLWithPath: "/")) == nil, "vault picture")
    }
    test("review: the count is the blobs', not only the items the caller names") {
        check(decide(use: use([item()]), status: known, blobs: 5).0 == .narrow, "5")
        check(decide(use: use([item()]), status: known, blobs: 32).0 == .broad, "32")
        let (l, f) = decide(use: use((1...9).map { item($0) }), status: .new)
        check(l == .full && f.contains { $0.word == "9 secrets" }, "a new caller's count shows")
    }
    test("review: no name makes the window taller than a small screen") {
        let wide = String(repeating: "\u{FDFD}", count: 64), tall = String(repeating: "\u{0E49}\u{0E49}\u{12031}", count: 64)
        for s in [wide, tall, String(repeating: "W", count: 64), String(repeating: "\u{1242B}", count: 64)].map({ clean($0) }) {
            for n in [1, 2, 8, 9, 40] {
                let u = Use(verb: "read", service: s, items: (0..<n).map { Item(account: s, vault: s + "\($0 % 4)", item: s + "\($0)", field: s) }, everything: false, forName: s, command: [])
                let p = PanelView(model: panelModel(headers: [theHeader], use: u, caller: fakeCaller(), status: .new), authView: NSView(), target: nil, cancel: nil)
                check(p.frame.height <= 760, "\(n) items: \(p.frame.height) pt")
            }
        }
    }
    test("review: an approval moments ago makes the next wait") {
        let f = tempDir().appendingPathComponent("lock")
        let fd = Darwin.open(f.path, O_CREAT | O_RDWR, 0o600)
        defer { close(fd); unlink(f.path) }
        check(!justApproved(fd), "a new lock file")
        noteApproved(fd)
        check(justApproved(fd), "at once")
        check(!justApproved(fd, now: Date(timeIntervalSinceNow: 5)), "5 s later")
        func delay(_ soon: Bool, _ u: Use) -> Double {
            Prompt(model: panelModel(headers: [theHeader], use: u, caller: fakeCaller(), status: known), sealedBy: "", caller: fakeCaller(), authenticate: { _, _ in }, unseal: { _ in Data() }, soon: soon).delay
        }
        check(delay(true, use([item()])) == 1.5 && delay(false, use([item()])) == 0.6, "delays")
    }
    test("review: a window over ours") {
        let f = CGRect(x: 100, y: 100, width: 50, height: 50)
        func w(_ pid: pid_t, _ x: Int, alpha: Double = 1) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowAlpha as String: alpha, kCGWindowBounds as String: ["X": x, "Y": 120, "Width": 10, "Height": 10] as NSDictionary]
        }
        check(coveredBy([w(1, 120)], f) { _ in false }, "over it")
        check(!coveredBy([w(1, 10)], f) { _ in false }, "beside it")
        check(!coveredBy([w(1, 120, alpha: 0)], f) { _ in false }, "invisible")
        check(!coveredBy([w(getpid(), 120)], f) { _ in false }, "ours")
        check(!coveredBy([w(1, 120)], f) { $0 == 1 }, "the system's")
    }
    test("review: a name the caller gives for another program says so") {
        check(tree(fakeCaller(), flag: nil, forName: "hitsu").last?.place == "claimed", "claimed")
        check(tree(fakeCaller(), flag: nil, forName: "ffsop").last?.place == nil, "the caller itself")
    }
    test("an agent is known by its maker's signature, for any harness") {
        check(harness(pid: getpid()) == nil, "this test is no harness")
        check(Set(harnesses.map(\.name)) == ["claude", "codex", "agy"], "the three harnesses")
        // Whichever harness runs these tests, if any, is found among the ancestors by signature alone.
        var p = getppid(), found: String? = nil
        while p > 1, found == nil, let i = procInfo(p) { found = harness(pid: p); p = i.ppid }
        if let found { check(chain(from: getpid()).contains { $0.name == found && $0.session != nil }, "the chain names \(found) as an agent") }
    }
}
