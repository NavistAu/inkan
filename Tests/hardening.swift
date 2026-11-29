import AppKit
import CryptoKit
import Foundation

// Tests that exist because `make mutate` showed a change to the code that nothing noticed:
// limits at their exact number, the failures that must close, and what the window says.

func registerHardeningTests() {
    test("every request limit holds at its number and not above it") {
        let blob = #""blob":"\#(goodBlob)""#
        func many(_ n: Int, _ part: String) -> String { Array(repeating: part, count: n).joined(separator: ",") }
        func within(_ ok: String, _ over: String, _ what: String) {
            check((try? req(ok)) != nil, "\(what): the limit itself is refused")
            check(fails("bad_request") { try req(over) }, "\(what): one over is accepted")
        }
        func wrap(_ body: String) -> String { #"{"v":1,\#(blob),"use":{"verb":"read",\#(body)}}"# }
        let item = #"{"vault":"v","item":"i"}"#, a4096 = String(repeating: "a", count: 4096)
        within(wrap(#""items":[\#(many(200, item))]"#), wrap(#""items":[\#(many(201, item))]"#), "200 items")
        within(wrap(#""command":[\#(many(32, #""a""#))]"#), wrap(#""command":[\#(many(33, #""a""#))]"#), "32 command words")
        within(#"{"v":1,"blobs":[\#(many(32, "\"\(goodBlob)\""))]}"#, #"{"v":1,"blobs":[\#(many(33, "\"\(goodBlob)\""))]}"#, "32 blobs")
        within(wrap(#""service":"\#(a4096)""#), wrap(#""service":"\#(a4096)a""#), "4096 bytes in a string")
        within(wrap(#""command":["\#(a4096)"]"#), wrap(#""command":["\#(a4096)a"]"#), "4096 bytes in a command word")
        let json = #"{"v":1,\#(blob)}"#
        within(json + String(repeating: " ", count: (1 << 20) - json.utf8.count), json + String(repeating: " ", count: (1 << 20) - json.utf8.count + 1), "1 MiB of request")
    }
    test("blob and blobs together, and an item without a vault or an item, are refused") {
        check(fails("bad_request") { try req(#"{"v":1,"blob":"\#(goodBlob)","blobs":["\#(goodBlob)"]}"#) }, "both")
        for i in [#"{"item":"i"}"#, #"{"vault":"v"}"#] {
            check(fails("bad_request") { try req(#"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","items":[\#(i)]}}"#) }, "item \(i)")
        }
    }
    test("clean keeps two marks after a letter, a space and at the start") {
        check(clean("\u{301}\u{302}\u{303}a").unicodeScalars.count == 1, "start")
        check(clean("a\u{301}\u{302} \u{301}\u{302}\u{303}b").unicodeScalars.count == 5, "after a space")
    }

    test("a blob cut anywhere is refused, and nothing is a whole blob but the whole") {
        _ = freshDir()
        let key = try backend.load(try backend.create(), context: nil)
        let empty = try sealed(plain: "", key: key)
        check((try? openBlob(try parseBlob(empty), with: key)) == Data(), "an empty secret round-trips")
        for n in 0..<empty.count { check(fails("bad_blob") { try parseBlob(empty.prefix(n)) }, "cut at \(n) still parses") }
    }
    test("the header holds 2048 bytes, the plaintext 1 MiB, and a header over 255 bytes round-trips") {
        _ = freshDir()
        let key = try backend.load(try backend.create(), context: nil)
        func seal(_ n: Int, _ plain: Data = Data()) throws -> Data {
            try sealBlob(plain, header: Header(label: String(repeating: "x", count: n), cls: "secret", sealedBy: "t", created: "c"), recipient: key.publicX963)
        }
        var n = 1900
        while (try? seal(n + 1)) != nil { n += 1 }
        let top = try seal(n)
        let parsed = try parseBlob(top), long = try parseBlob(try seal(300))
        check(Int(top[12]) << 8 | Int(top[13]) == 2048 && parsed.header.label.count == n, "a header of exactly 2048 bytes")
        check(fails("bad_request") { try seal(n + 1) }, "2049 bytes")
        check(long.header.label.count == 300, "a header over 255 bytes")
        check((try? seal(1, Data(count: 1 << 20))) != nil, "1 MiB")
        check(fails("bad_request") { try seal(1, Data(count: (1 << 20) + 1)) }, "1 MiB and a byte")
    }
    test("a blob is refused by the key it is not for, and a vault needs its service and account") {
        _ = freshDir()
        let key = try backend.load(try backend.create(), context: nil), other = try backend.load(try backend.create(), context: nil)
        do { _ = try openBlob(try parseBlob(try sealed(key: key)), with: other); check(false, "opened") } catch let f as Fail { check(f.detail.contains("another key"), f.detail) }
        for (service, account) in [(nil, nil), ("S", nil), (nil, "A")] as [(String?, String?)] {
            let h = Header(label: "l", cls: "secret", sealedBy: "t", created: "c", service: service, account: account, vault: "V")
            check(fails("bad_blob") { try parseBlob(try sealBlob(Data(), header: h, recipient: key.publicX963)) }, "vault with \(String(describing: service)) \(String(describing: account))")
        }
    }

    test("a process that is not there is nothing: no start, no folder, no script, and swapped") {
        let gone: pid_t = 999_999
        check(procInfo(gone) == nil && parentInfo(gone) == nil && folder(gone) == nil && scriptName(gone) == nil, "gone")
        check(swapped(parent: gone), "unreadable counts as swapped")
        check(procInfo(getpid())?.start == parentInfo(getpid())?.start && procInfo(getpid())?.ppid == getppid(), "two ways of reading one process agree")
        check(folder(getpid()) != nil, "a folder for a process that is")
        let sh = Process(), stdin = Pipe()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.standardInput = stdin
        try sh.run()
        check(scriptName(sh.processIdentifier) == nil, "a shell with no script")
        sh.terminate()
        // an option is not a script, even where a file is called that
        let d = tempDir(), opt = Process()
        try Data().write(to: d.appendingPathComponent("-x"))
        opt.executableURL = URL(fileURLWithPath: "/bin/sh")
        opt.arguments = ["-x"]
        opt.currentDirectoryURL = d
        opt.standardInput = Pipe()
        try opt.run()
        check(scriptName(opt.processIdentifier) == nil, "an option that names a file")
        opt.terminate()
    }
    test("a shell with no script is shown by the folder it works in") {
        let me = URL(fileURLWithPath: CommandLine.arguments[0]).path, d = tempDir(), p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "'\(me)' spawn '\(me)' probe; :"]
        p.currentDirectoryURL = d
        p.standardOutput = out
        try p.run()
        let got = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), real = clean(displayPath(String(cString: realpath(d.path, nil))))
        check(got.contains("\(real) > inkan-test"), "got \(got)")
    }
    test("a caller is still there only while it is the parent, and what has no start is judged by the pid") {
        var u = Caller.unknown
        u.pid = getppid()
        check(stillThere(u), "an unverified caller that is the parent")
        u.pid = 999_999
        check(!stillThere(u), "one that is not")
        var c = resolveCaller()
        if c.verified { c.start += 1; check(!stillThere(c), "a verified caller with another start") }
    }
    test("a session begun two seconds from the process is not that process's") {
        let d = tempDir(), dir = d.appendingPathComponent(".claude/sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"pid":77,"name":"s","cwd":"/tmp","procStart":"Sun Sep  9 01:46:40 2001"}"#.utf8).write(to: dir.appendingPathComponent("77.json"))
        check(agentSession(pid: 77, start: 1_000_000_001_999_999, home: d.path) != nil, "just under two seconds")
        check(agentSession(pid: 77, start: 1_000_000_002_000_000, home: d.path) == nil, "two seconds")
        check(agentSession(pid: 77, start: 999_999_998_000_001, home: d.path) != nil, "two seconds before, less a microsecond")
    }
    test("shells and interpreters are known by name, with a version or a case, and not by a prefix or a folder") {
        for n in ["bash5.2", "zsh-5.9", "python3.12", "Python", "node22", "sh", "env", "perl5", "ZSH"] { check(isInterpreter(n), n) }
        for n in ["ffsop", "pythonista", "shx", "bashful", "nodes"] { check(!isInterpreter(n), n) }
        check(!runsScripts("/opt/python/bin/ffsop"), "a folder")
    }
    test("a parent that becomes another program is no longer met by a requirement, and one that does not, still is") {
        let me = CommandLine.arguments[0]
        func ask(_ args: [String], delay: String = "0") throws -> String {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: me)
            p.arguments = args
            p.environment = ProcessInfo.processInfo.environment.merging(["INKAN_SWAP_DELAY": delay]) { _, b in b }
            p.standardOutput = out
            try p.run()
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        let stays = try ask(["spawn", me, "meets"]), swappedAway = try ask(["swap", me, me, "meets"], delay: "400000")
        check(stays == "verified=true required=true meets=true\n", "a parent that stays: \(stays)")
        check(swappedAway == "verified=true required=true meets=false\n", "a parent that is swapped: \(swappedAway)")
    }
    test("a second request waits for the prompt lock, and stops waiting when its caller is gone") {
        _ = freshDir()
        let fd = Darwin.open(try dataDir().appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
        check(flock(fd, LOCK_EX | LOCK_NB) == 0, "took the lock")
        var gone = resolveCaller()
        gone.pid = 999_999
        check(fails("cancelled") { try acquirePromptLock(for: gone) }, "waited on, with nobody to answer")
        close(fd)
    }

    test("an item's fields share its row, and an empty field does not") {
        let g = groups(use([Item(account: "a", vault: "V", item: "Login", field: "password"), Item(account: "a", vault: "V", item: "Login", field: "username"),
                            Item(account: "a", vault: "V", item: "Card", field: ""), Item(account: "a", vault: "V", item: "Card", field: "pin")]))
        check(g.count == 1 && g[0].rows == [ItemRow(item: "Login", field: "password, username"), ItemRow(item: "Card", field: ""), ItemRow(item: "Card", field: "pin")], "\(g)")
    }
    test("the tree names an app by its bundle, folds what is plain, keeps agents and what is flagged") {
        let app = ChainLink(name: "ghostty", path: "/Applications/Ghostty.app/Contents/MacOS/ghostty", interpreter: false)
        check(programName(app) == "Ghostty", programName(app))
        var agent = app
        agent.session = "s1"
        check(programName(agent) == "ghostty", "an agent keeps its own name")
        let plain = tree(fakeCaller(), flag: nil, forName: nil)
        check(plain.map(\.important) == [true, false, true] && !plain.contains { $0.strong }, "\(plain.map(\.important))")
        let withAgent = tree(Caller(pid: 1, start: 1, path: "/x/ffsop", signature: .unchecked, chain: [app, ChainLink(name: "claude", path: "/x/claude", interpreter: false, session: "s1"),
                                                                                             ChainLink(name: "ffsop", path: "/x/ffsop", interpreter: false)], verified: true), flag: nil, forName: nil)
        check(withAgent.map(\.important) == [false, true, true] && withAgent.map(\.strong) == [false, true, false], "\(withAgent.map(\.important))")
        let twice = Caller(pid: 1, start: 1, path: "/x/b", signature: .unchecked, chain: [ChainLink(name: "a", path: "/x/a", interpreter: false), ChainLink(name: "a", path: "/x/a", interpreter: false),
                                                                                     ChainLink(name: "c", path: "/x/c", interpreter: false, session: "s"), ChainLink(name: "c", path: "/x/c", interpreter: false, session: "s"),
                                                                                     ChainLink(name: "b", path: "/x/b", interpreter: false)], verified: true)
        check(tree(twice, flag: nil, forName: nil).map(\.name) == ["a", "c", "c", "b"], "a helper of the same name folds into its program, an agent's two sessions do not")
        let unread = tree(Caller(pid: 1, start: 1, path: "/x/b", signature: .unchecked, chain: [], verified: true), flag: nil, forName: nil)
        check(unread == [TreeRow(name: "b", path: "/x/b", important: true)] && !unread[0].strong, "a chain that could not be read is the caller alone: \(unread)")
        let named = tree(fakeCaller(), flag: nil, forName: "FFSOP"), other = tree(fakeCaller(), flag: nil, forName: "hitsu")
        check(named.count == 3 && named[2].strong, "the program it is for, found by name")
        check(other.count == 4 && other[3] == TreeRow(name: "hitsu", path: "", place: "claimed", tag: nil, strong: true, important: true), "or added")
    }
    test("a flagged program shows its path, how it is signed and a short hash") {
        func detail(_ sig: Signature) -> String? {
            var c = fakeCaller()
            c.signature = sig
            return tree(c, flag: Flag(word: "new", level: .full), forName: nil).last?.detail
        }
        check(detail(.valid(cdhash: "3f9c000000000000000000000000000000e21a", adHoc: true, team: nil)) == "/Users/me/.local/bin/ffsop · ad hoc · 3f9c…e21a", "ad hoc")
        check(detail(.valid(cdhash: "abcdefghij", adHoc: false, team: "T1")) == "/Users/me/.local/bin/ffsop · team T1 · abcd…ghij", "ten characters are cut")
        check(detail(.valid(cdhash: "abcdefghi", adHoc: false, team: nil)) == "/Users/me/.local/bin/ffsop · signed · abcdefghi", "nine are not")
        check(detail(.invalid("x")) == "/Users/me/.local/bin/ffsop", "unsigned")
    }
    test("the window's own words: who is warned about, by name, and when nobody is") {
        func spoken(_ status: CallerStatus, _ u: Use?) -> String { panelModel(headers: [theHeader], use: u, caller: fakeCaller(), status: status).spoken }
        check(!spoken(known, use([item()])).contains("Warning"), "a known caller, a few items")
        check(spoken(.new, use([item()])).hasPrefix("Warning: ffsop, new. hitsu asks"), spoken(.new, use([item()])))
        check(spoken(known, nil).hasPrefix("Warning: everything. "), spoken(known, nil))
        check(spoken(.changed(lastApproved: "2026-11-21T10:00:00Z"), use([item()])).hasPrefix("Warning: ffsop, changed 21 Nov. "), "changed")
        check(spoken(known, use((1...6).map { item($0) })).hasPrefix("Warning: 6 secrets. "), "broad")
    }
    test("everything shows each blob's account only when they differ") {
        func accounts(_ a: String, _ b: String) -> [String] {
            let hs = [a, b].map { Header(label: "l", cls: "secret", sealedBy: "t", created: "c", service: "S", account: $0, vault: "V") }
            return panelModel(headers: hs, use: nil, caller: fakeCaller(), status: known).groups.map(\.account)
        }
        check(accounts("a", "b") == ["a", "b"] && accounts("a", "a") == ["", ""], "\(accounts("a", "b")) \(accounts("a", "a"))")
    }
    test("the design's times: no limit to approve, 1.5 s before the sensor on Full, 10 s of countdown, 4 s of error") {
        check(promptTimeout == .infinity && armDelay == 1.5 && countdownSeconds == 10, "constants")
        check(offscreenPrompt(auth: { _, _ in }).errorDwell == 4, "error dwell")
        let t0 = Date(), p = offscreenPrompt(auth: { _, _ in })
        p.timeout = 2
        check(outcomeName(p.run()) == "timeout" && Date().timeIntervalSince(t0) >= 1.9, "the timeout is the whole of it")
    }
}
