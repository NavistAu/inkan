import AppKit
import CryptoKit
import Foundation
import LocalAuthentication

// Self-tests, run by `build/inkan-test selftest`. None asks for Touch ID: keys are
// software keys (Sources/Keys.swift, TEST only).

var failures = 0
var testName = ""

func check(_ ok: @autoclosure () -> Bool, _ what: String, line: Int = #line) {
    if !ok() {
        failures += 1
        print("FAIL  \(testName): \(what) (Tests line \(line))")
    }
}

/// True if body throws a Fail with this name.
func fails(_ name: String, _ body: () throws -> Any?) -> Bool {
    do { _ = try body(); return false } catch let f as Fail { return f.name == name } catch { return false }
}

var tests: [(String, () throws -> Void)] = []
func test(_ name: String, _ body: @escaping () throws -> Void) { tests.append((name, body)) }

func tempDir() -> URL {
    // $TMPDIR first: NSTemporaryDirectory ignores it, and an agent's sandbox lets tests write only there
    let d = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()).appendingPathComponent("inkan-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

/// A fresh data directory for the test that follows.
func freshDir() -> URL {
    let d = tempDir()
    setenv("INKAN_DIR", d.path, 1)
    return d
}

func runSelfTests() -> Int32 {
    registerTests()
    for (name, body) in tests {
        testName = name
        do { try body() } catch { failures += 1; print("FAIL  \(name): threw \(error)") }
    }
    print(failures == 0 ? "PASS  \(tests.count) tests" : "\(failures) failures in \(tests.count) tests")
    return failures == 0 ? 0 : 1
}

func registerTests() {
    registerSanitiseTests()
    registerRequestTests()
    registerBlobTests()
    registerDecideTests()
    registerCallerTests()
    registerReviewTests()
    registerMenuTests()
    registerPromptTests()
    registerLayoutTests()
    registerHardeningTests()
    registerAgentTests()
    registerDetailTests()
}

// MARK: sanitising

func registerSanitiseTests() {
    test("VoiceOver: the request first, and a tree button that survives its own press") {
        let m = panelModel(headers: [theHeader], use: use([item(1)]), caller: fakeCaller(), status: .new)
        for w in ["Warning: ", "asks to read a secret: ", "Touch ID", "Escape"] { check(m.spoken.contains(w), "spoken says \(w)") }
        let p = PanelView(model: m, authView: NSView(), target: nil, cancel: nil)
        check((p.accessibilityChildren()?.first as? RequestView)?.accessibilityValue() as? String == m.spoken, "read first")
        check(p.request.acceptsFirstResponder, "takes the first focus")
        let rows = [TreeRow(name: "a", path: "", tag: nil), TreeRow(name: "b", path: "", tag: nil, strong: true, important: true)]
        let t = TreeView(rows, width: 200)
        func pill() -> PillButton? { t.subviews.compactMap { $0 as? PillButton }.first }
        let before = pill(), n = t.accessibilityChildren()?.count ?? 0
        if let before { t.toggle(before) }
        check(before != nil && pill() === before, "same button")
        check((t.accessibilityChildren()?.count ?? 0) == n + 1, "the opened row is there")
    }

    test("clean strips control, bidi and zero-width characters") {
        check(clean("hit\nsu\t\u{1b}[31m") == "hitsu[31m", "controls")
        check(clean("a\u{202E}b\u{200B}c\u{FEFF}d\u{2066}e") == "abcde", "bidi and zero-width")
        check(clean("  padded  ") == "padded", "trim")
        check(clean("a\u{00A0}b\u{2003}c") == "a b c", "odd spaces become spaces")
        check(clean("\u{E000}\u{FFFF}x") == "x", "private and unassigned")
    }
    test("clean truncates in the middle") {
        let long = String(repeating: "a", count: 40) + String(repeating: "b", count: 40)
        let c = clean(long)
        check(c.count == 64, "length \(c.count)")
        check(c.contains("…") && c.hasPrefix("aaa") && c.hasSuffix("bbb"), "middle cut: \(c)")
        check(clean(String(repeating: "x", count: 64)).count == 64, "64 is kept")
        let digits = String((0..<64).map { Character(UnicodeScalar(UInt8(0x30 + $0))) })
        check(clean(digits) == digits && clean(digits + "~") != digits + "~", "64 characters are kept whole, 65 are cut")
    }
    test("clean limits stacked combining marks") {
        let zalgo = "a" + String(repeating: "\u{0301}", count: 50)
        check(clean(zalgo).unicodeScalars.count == 3, "marks capped at two")
    }
}

// MARK: request parsing

let goodBlob = Data(repeating: 1, count: 8).base64EncodedString()

func req(_ json: String) throws -> Request { try parseRequest(Data(json.utf8)) }

func registerRequestTests() {
    test("a full request parses") {
        let r = try req("""
        {"v":1,"blob":"\(goodBlob)","scope":"command","use":{"verb":"read","service":"1Password",
         "items":[{"account":"my.1password.com","vault":"Private","item":"hitsu-test","field":"password"}],
         "everything":false,"for":"/Users/me/bin/hitsu","command":["task","deploy"]}}
        """)
        let u = r.use!
        check(u.verb == "read" && u.service == "1Password" && u.forName == "hitsu", "fields")
        check(u.items == [Item(account: "my.1password.com", vault: "Private", item: "hitsu-test", field: "password")], "items")
        check(u.command == ["task", "deploy"] && !u.everything, "command")
    }
    test("use is optional") {
        let r = try req(#"{"v":1,"blob":"\#(goodBlob)"}"#)
        check(r.use == nil, "no use")
    }
    test("unknown fields are errors, at every level") {
        for j in [
            #"{"v":1,"blob":"\#(goodBlob)","extra":1}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","extra":1}}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","items":[{"vault":"a","item":"b","extra":"c"}]}}"#,
        ] { check(fails("bad_request") { try req(j) }, "accepted \(j)") }
    }
    test("wrong types, versions and shapes are errors") {
        for j in [
            "[]", "null", "not json", #"{"v":2,"blob":"\#(goodBlob)"}"#, #"{"v":true,"blob":"\#(goodBlob)"}"#,
            #"{"v":1}"#, #"{"v":1,"blob":"!!!"}"#, #"{"v":1,"blob":5}"#, #"{"v":1,"blob":"\#(goodBlob)","scope":"session"}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":null}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"erase"}}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":{}}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","everything":1}}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","items":{}}}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","items":[{"vault":"a"}]}}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","items":[{"vault":"​","item":"b"}]}}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","command":[1]}}"#,
            #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","for":7}}"#,
        ] { check(fails("bad_request") { try req(j) }, "accepted \(j)") }
    }
    test("sizes are bounded") {
        let item = #"{"vault":"v","item":"i"}"#
        let ok = Array(repeating: item, count: maxItems).joined(separator: ",")
        check((try? req(#"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","items":[\#(ok)]}}"#)) != nil, "200 items")
        let many = Array(repeating: item, count: maxItems + 1).joined(separator: ",")
        check(fails("bad_request") { try req(#"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","items":[\#(many)]}}"#) }, "201 items")
        let cmd = Array(repeating: #""x""#, count: maxCommand + 1).joined(separator: ",")
        check(fails("bad_request") { try req(#"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","command":[\#(cmd)]}}"#) }, "33 command words")
        let huge = String(repeating: "a", count: maxRawString + 1)
        check(fails("bad_request") { try req(#"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","service":"\#(huge)"}}"#) }, "huge string")
        check(fails("bad_request") { try parseRequest(Data(count: maxStdin + 1)) }, "huge request")
    }
    test("a batch of writes: each item may say its own kind, and one without takes the request's") {
        let items = #"[{"vault":"P","item":"a","verb":"create"},{"vault":"P","item":"b","verb":"write"},{"vault":"P","item":"c","verb":"delete"},"#
            + #"{"vault":"P","item":"d","verb":"move"},{"vault":"I","item":"d","verb":"move"},{"vault":"P","item":"e"}]"#
        for verb in writeKinds {
            let u = try req(#"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"\#(verb)","items":\#(items)}}"#).use!
            check(u.items.map(\.verb) == ["create", "write", "delete", "move", "move", nil], "\(verb): \(u.items.map(\.verb))")
            let m = panelModel(headers: [theHeader], use: u, caller: fakeCaller(), status: known)
            check(m.kind(m.groups[0].rows.last!) == verb, "\(verb): an item without a verb is the request's")
        }
        let plain = try req(#"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","items":[{"vault":"P","item":"a"}]}}"#).use!
        check(plain.items[0].verb == nil, "no verb, none kept")
    }
    test("an item's verb is refused on a read, a signature or a decryption, and when it is not a kind of write") {
        for verb in ["read", "sign", "decrypt"] {
            for v in writeKinds {
                let j = #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"\#(verb)","items":[{"vault":"P","item":"a","verb":"\#(v)"}]}}"#
                check(fails("bad_request") { try req(j) }, "accepted \(j)")
            }
        }
        for v in [#""read""#, #""sign""#, #""erase""#, #""""#, #""Create""#, "1", "true", "null", #"["create"]"#] {
            let j = #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"write","items":[{"vault":"P","item":"a","verb":\#(v)}]}}"#
            check(fails("bad_request") { try req(j) }, "accepted \(j)")
        }
    }
    test("strings are cleaned and cut") {
        let long = String(repeating: "z", count: 200)
        let r = try req(#"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"read","service":"One‮Pass","for":"\#(long)","items":[{"vault":"Pri\nvate","item":"\#(long)"}]}}"#)
        check(r.use!.service == "OnePass", "service \(r.use!.service ?? "nil")")
        check(r.use!.forName!.count == 64 && r.use!.items[0].item.count == 64, "cut to 64")
        check(r.use!.items[0].vault == "Private", "vault")
    }
}

// MARK: blob and keys

func sealed(label: String = "A secret", cls: String = "secret", plain: String = "hunter2", key: Agreer) throws -> Data {
    try sealBlob(Data(plain.utf8), header: Header(label: label, cls: cls, sealedBy: "test", created: "2026-01-01T00:00:00Z"), recipient: key.publicX963)
}

func registerBlobTests() {
    test("seal then open round-trips") {
        _ = freshDir()
        let key = try backend.load(try backend.create(), context: nil)
        let b = try parseBlob(try sealed(key: key))
        check(b.header == Header(label: "A secret", cls: "secret", sealedBy: "test", created: "2026-01-01T00:00:00Z"), "header")
        let plain = try openBlob(b, with: key)
        check(String(decoding: plain, as: UTF8.self) == "hunter2", "plaintext")
    }
    test("a relabelled header opens nothing") {
        let key = try backend.load(try backend.create(), context: nil)
        let blob = try sealed(label: "A secret", key: key)
        let range = blob.range(of: Data("A secret".utf8))!
        var t = blob
        t.replaceSubrange(range, with: Data("B secret".utf8))
        let b = try parseBlob(t)
        check(b.header.label == "B secret", "the relabelled blob still parses")
        check(fails("bad_blob") { try openBlob(b, with: key) }, "relabelled blob opened")
        // the class is part of what is authenticated too
        var c = blob
        c.replaceSubrange(c.range(of: Data(#""class":"secret""#.utf8))!, with: Data(#""class":"master""#.utf8))
        check(fails("bad_blob") { try openBlob(try parseBlob(c), with: key) }, "reclassed blob opened")
    }
    test("a truncated or altered blob is refused") {
        let key = try backend.load(try backend.create(), context: nil)
        let blob = try sealed(key: key)
        for n in [0, 3, 13, 14, 20, blob.count - 80, blob.count - 29, blob.count - 1] {
            let t = blob.prefix(n)
            check(fails("bad_blob") { try openBlob(try parseBlob(Data(t)), with: key) }, "prefix of \(n) bytes opened")
        }
        for i in [0, 5, 13, blob.count - 1, blob.count - 20, blob.count - 40] {
            var t = blob
            t[i] ^= 1
            check(fails("bad_blob") { try openBlob(try parseBlob(t), with: key) }, "flipped byte \(i) opened")
        }
        var big = blob
        big[12] = 0xff; big[13] = 0xff // header length far beyond the blob
        check(fails("bad_blob") { try parseBlob(big) }, "oversized header length")
    }
    test("a blob for another key id is refused") {
        _ = freshDir()
        let ks = try KeyStore()
        let id1 = try ks.create()
        let k1 = try ks.load(Data(hexString: id1)!)
        let k2 = try backend.load(try backend.create(), context: nil)
        let blob = try sealed(key: k1)
        // Wrong key id: no such key here.
        var t = blob
        t.replaceSubrange(4..<12, with: Data(repeating: 9, count: 8))
        let b = try parseBlob(t)
        check(fails("key_invalid") { try ks.load(b.keyID) }, "an unknown key id is a key that is gone")
        check(fails("bad_blob") { try openBlob(b, with: k1) }, "key id altered, right key")
        // A key that is not the blob's.
        check(fails("bad_blob") { try openBlob(try parseBlob(blob), with: k2) }, "another key opened the blob")
    }
    test("a vault, an account and a lock are sealed in, and cannot be changed") {
        let key = try backend.load(try backend.create(), context: nil)
        let h = Header(label: "1Password", cls: "master", sealedBy: "ffsop", created: "x", service: "1Password", account: "my", vault: "Infra", requires: "cdhash H\"00\"")
        let blob = try sealBlob(Data("k".utf8), header: h, recipient: key.publicX963)
        check(try! parseBlob(blob).header == h, "round trip")
        var t = blob
        t.replaceSubrange(t.range(of: Data("Infra".utf8))!, with: Data("Other".utf8))
        check(fails("bad_blob") { try openBlob(try parseBlob(t), with: key) }, "another vault's name opened")
        var cut = blob    // "requires" renamed to another key: the lock is gone, as parsed
        cut.replaceSubrange(cut.range(of: Data("\"requires\"".utf8))!, with: Data("\"account\" ".utf8))
        check(fails("bad_blob") { try openBlob(try parseBlob(cut), with: key) }, "a lock taken out opened")
    }
    test("the use must say exactly the vaults sealed in") {
        func h(_ v: String?, _ a: String = "my") -> Header { Header(label: "1Password", cls: "master", sealedBy: "ffsop", created: "x", service: v == nil ? nil : "1Password", account: v == nil ? nil : a, vault: v) }
        func u(_ vs: [String], _ a: String = "my") -> Use { var x = use(vs.map { item(vault: $0, account: a) }); x.service = "Elsewhere"; return x }
        check(try! bind(u(["Infra"]), to: [h("Infra")])!.service == "1Password", "the service is the sealed one")
        check((try? bind(u(["Infra", "Private"]), to: [h("Infra"), h("Private")])) != nil, "two vaults")
        for (vs, hs) in [(["Private"], [h("Infra")]), (["Infra"], [h("Infra"), h("Private")]), (["Infra", "Private"], [h("Infra")]), (["Infra"], [h("Infra", "work")]), (["Infra"], [h("Infra"), h(nil)])] {
            check(fails("bad_request") { try bind(u(vs), to: hs) }, "\(vs) against \(hs.map { $0.vault ?? "-" })")
        }
        check(try! bind(u(["X"]), to: [h(nil)])!.service == "Elsewhere", "an unplaced blob is the caller's word, as before")
        check(fails("bad_request") { try bind(u(["X"]), to: [h(nil), h(nil)]) }, "several unplaced blobs")
        let m = panelModel(headers: [h("Infra"), h("Private")], use: try bind(nil, to: [h("Infra"), h("Private")]), caller: fakeCaller(), status: known)
        check(m.groups.map(\.place) == ["1Password › Infra", "1Password › Private"], "everything still names the vaults: \(m.groups.map(\.place))")
    }
    test("keys: new, default, list, rm") {
        _ = freshDir()
        let ks = try KeyStore()
        check(ks.list().isEmpty && ks.defaultID == nil, "starts empty")
        let a = try ks.create(), b = try ks.create()
        check(a != b && ks.list() == [a, b].sorted(), "two keys")
        check(ks.defaultID == b, "the newest is the default")
        check(fails("bad_request") { try ks.remove("nothex") }, "bad id")
        try ks.remove(b)
        check(ks.list() == [a] && ks.defaultID == nil, "removed")
        let perm = try FileManager.default.attributesOfItem(atPath: ks.dir.appendingPathComponent(a + ".key").path)[.posixPermissions] as? Int
        check(perm == 0o600, "handle mode \(String(describing: perm))")
    }
    test("a key file that is not its id is a key that is gone") {
        _ = freshDir()
        let ks = try KeyStore()
        let a = try ks.create()
        let b = try ks.create()
        try FileManager.default.removeItem(at: ks.dir.appendingPathComponent(a + ".key"))
        try FileManager.default.copyItem(at: ks.dir.appendingPathComponent(b + ".key"), to: ks.dir.appendingPathComponent(a + ".key"))
        check(fails("key_invalid") { try ks.load(Data(hexString: a)!) }, "swapped handle")
    }
}

// MARK: levels, flags, seen callers

func item(_ n: Int = 1, vault: String = "Private", account: String = "my.1password.com") -> Item {
    Item(account: account, vault: vault, item: "item\(n)", field: "password")
}
func use(_ items: [Item], everything: Bool = false) -> Use {
    Use(verb: "read", service: "1Password", items: items, everything: everything, forName: "hitsu", command: [])
}
let known = CallerStatus.known(count: 212, last: "2026-11-21T10:00:00Z")
let theHeader = Header(label: "1Password, my.1password.com", cls: "master", sealedBy: "ffsop", created: "2026-01-01T00:00:00Z")

func fakeCaller(_ hash: String? = "3f9c000000000000000000000000000000e21a", path: String = "/Users/me/.local/bin/ffsop") -> Caller {
    Caller(pid: 100, start: 1, path: path, signature: hash.map { .valid(cdhash: $0, adHoc: true, team: nil) } ?? .invalid("not signed"),
           chain: [ChainLink(name: "Hammerspoon", path: "/Applications/Hammerspoon.app/x", interpreter: false),
                   ChainLink(name: "python3", path: "/usr/bin/python3", interpreter: true),
                   ChainLink(name: "ffsop", path: path, interpreter: false)], verified: true)
}

func registerDecideTests() {
    test("a known caller with a few items is Narrow") {
        for n in [1, 5] {
            let (l, f) = decide(use: use((1...n).map { item($0) }), status: known)
            check(l == .narrow && f.isEmpty, "\(n) items: \(l) \(f)")
        }
    }
    test("more than 5 items, several accounts, are Broad with the reason shown") {
        var (l, f) = decide(use: use((1...6).map { item($0) }), status: known)
        check(l == .broad && f.map(\.word) == ["6 secrets"], "6 items: \(l) \(f)")
        (l, f) = decide(use: use([item(1), item(2, account: "work.1password.com")]), status: known)
        check(l == .broad && f.map(\.word) == ["2 accounts"], "two accounts: \(l) \(f)")
        (l, f) = decide(use: use((1...12).map { item($0) }), status: known)
        check(l == .broad, "12 items")
    }
    test("a stated use of everything, or none, is Full even from a known caller") {
        check(decide(use: use([item()], everything: true), status: known).0 == .full, "everything")
        check(decide(use: use([]), status: known).0 == .full, "no items")
        let (l, f) = decide(use: nil, status: known)
        check(l == .full && f.map(\.word) == ["everything"], "no use")
    }
    test("an unknown, changed, unsigned or unchecked caller is Full, however small the use") {
        let cases: [(CallerStatus, String)] = [(.new, "new"), (.changed(lastApproved: "2026-11-21T10:00:00Z"), "changed 21 Nov"),
                                              (.unsigned("not signed"), "unsigned"), (.unverified, "unknown")]
        for (st, word) in cases {
            let (l, f) = decide(use: use([item()]), status: st)
            check(l == .full && f.map(\.word) == [word], "\(word): \(l) \(f.map(\.word))")
        }
    }
    test("seen callers: new, known after an unseal, changed after a rebuild") {
        _ = freshDir()
        let c = fakeCaller()
        check(assess(c, seen: Seen.load()) == .new, "first sight")
        try recordSeen(c)
        try recordSeen(c)
        guard case .known(let n, _) = assess(c, seen: Seen.load()) else { return check(false, "not known after recording") }
        check(n == 2, "count \(n)")
        let rebuilt = fakeCaller("aaaa000000000000000000000000000000bbbb")
        guard case .changed = assess(rebuilt, seen: Seen.load()) else { return check(false, "a rebuild is not Changed") }
        check(assess(fakeCaller("cccc", path: "/elsewhere/ffsop"), seen: Seen.load()) == .new, "another path is New, not Changed")
        let perm = try FileManager.default.attributesOfItem(atPath: Seen.file().path)[.posixPermissions] as? Int
        check(perm == 0o600, "seen file mode")
    }
    test("callers without a valid signature are never recorded or known") {
        _ = freshDir()
        try recordSeen(fakeCaller(nil))
        check(Seen.load().entries.isEmpty, "recorded an unsigned caller")
        check(assess(fakeCaller(nil), seen: Seen()) == .unsigned("not signed"), "unsigned")
        check(assess(.unknown, seen: Seen()) == .unverified, "unknown")
        var c = fakeCaller()
        c.signature = .unchecked
        check(assess(c, seen: Seen()) == .unverified, "unchecked")
    }
    test("a shell or interpreter caller is always Full and never recorded") {
        _ = freshDir()
        var zsh = fakeCaller(path: "/bin/zsh")
        zsh.runsScripts = true
        try recordSeen(zsh)
        try recordSeen(zsh)
        check(Seen.load().entries.isEmpty, "a script runner was recorded")
        // even if its hash is somehow in the file, it is not known
        var seen = Seen()
        seen.record(cdhash: "3f9c000000000000000000000000000000e21a", path: "/bin/zsh", now: "2026-11-21T10:00:00Z")
        check(assess(zsh, seen: seen) == .script, "known by hash despite running scripts")
        let (l, f) = decide(use: use([item()]), status: .script)
        check(l == .full && f.map(\.word) == ["script"], "\(l) \(f.map(\.word))")
        let m = panelModel(headers: [theHeader], use: use([item()]), caller: zsh, status: .script)
        check(m.level == .full && m.tree.contains { $0.tag == "script" }, "\(m.tree)")
    }
    test("shells and interpreters are recognised by the resolved executable, not a name prefix") {
        for p in ["/bin/zsh", "/opt/homebrew/bin/bash", "/bin/SH", "/usr/bin/python3", "/opt/homebrew/bin/python3.12",
                  "/Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python", "/usr/local/bin/node",
                  "/usr/local/bin/Node", "/usr/local/bin/node22", "/usr/bin/perl5.34", "/usr/bin/ruby", "/usr/bin/env", "/usr/bin/osascript", "/opt/x/pythonw"] {
            check(runsScripts(p), "\(p) should run scripts")
        }
        for p in ["/Users/me/.local/bin/ffsop", "/usr/bin/bundle", "/usr/local/bin/nodemon", "/usr/bin/javac", "/usr/local/bin/hitsu", "/usr/bin/swiftc"] {
            check(!runsScripts(p), "\(p) should not")
        }
        // a symlink to an interpreter is the interpreter
        let d = tempDir()
        let link = d.appendingPathComponent("mytool").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/bin/zsh")
        check(runsScripts(link), "a symlink to zsh")
        check(resolveCaller().runsScripts == runsScripts(parentPath() ?? ""), "resolveCaller sets it from the parent")
    }
    test("the tree: every program in order, the agent's session and folder, then whom it is for") {
        var c = fakeCaller()
        c.chain = [ChainLink(name: "Ghostty", path: "/x", interpreter: false),
                   ChainLink(name: "claude", path: "/v/2.1.330", interpreter: false, session: "demo-app-21", place: "~/ws/app"),
                   ChainLink(name: "shuhi", path: "/y", interpreter: false), ChainLink(name: "shuhi", path: "/y", interpreter: false),
                   ChainLink(name: "ffsop", path: c.path!, interpreter: false)]
        let m = panelModel(headers: [theHeader], use: use([item(1)]), caller: c, status: known)
        check(m.tree.map(\.name) == ["Ghostty", "claude", "shuhi", "ffsop", "hitsu"], "\(m.tree.map(\.name))")
        check(m.tree[1].session == "demo-app-21" && m.tree[1].place == "~/ws/app" && m.tree[1].strong, "the agent")
        check(m.tree.allSatisfy { $0.tag == nil } && m.level == .narrow, "a known caller has no tag")
        let n = panelModel(headers: [theHeader], use: use([item(1)]), caller: c, status: .new)
        check(n.level == .full && n.tree.filter { $0.tag != nil }.map(\.name) == ["ffsop"], "the tag is on the caller, not on a name it gave")
        c.path = "/bin/zsh"
        let z = panelModel(headers: [theHeader], use: use([item(1)]), caller: c, status: .script)
        check(z.tree.first { $0.tag == "script" }?.name == "zsh", "a shell that calls directly is shown")
    }
    test("the tree folds what is not important, and never a flagged program") {
        func shown(_ names: [String], agent: Bool, _ st: CallerStatus) -> [String] {
            var c = fakeCaller()
            c.chain = names.map { ChainLink(name: $0, path: $0 == "ffsop" ? c.path! : "/x/" + $0, interpreter: false, session: agent && $0 == "claude" ? "s" : nil) }
            return panelModel(headers: [theHeader], use: use([item(1)]), caller: c, status: st).tree.filter(\.important).map(\.name)
        }
        check(shown(["Ghostty", "zsh", "claude", "task", "ffsop"], agent: true, known) == ["claude", "hitsu"], "with an agent: the agent and whom it is for")
        check(shown(["Hammerspoon", "shuhi", "ffsop"], agent: false, known) == ["Hammerspoon", "hitsu"], "without: the app it began in")
        check(shown(["Ghostty", "claude", "ffsop"], agent: true, .new) == ["claude", "ffsop", "hitsu"], "a flagged program stays")
    }
    test("a vault's picture comes only from its own folder") {
        let d = tempDir()
        let f = d.appendingPathComponent("icons/1Password")
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = rep.representation(using: .png, properties: [:])!
        try png.write(to: f.appendingPathComponent("Infra.png"))
        try png.write(to: d.appendingPathComponent("out.png"))
        try Data("GIF89a".utf8).write(to: f.appendingPathComponent("Odd.png"))
        try (png + Data(count: 300_000)).write(to: f.appendingPathComponent("Big.png"))
        check(vaultPicture("1Password", "Infra", in: d) != nil, "its picture")
        for (s, v) in [("1Password", "../../out"), ("..", "out"), ("1Password", "Odd"), ("1Password", "Big"), ("1Password", "None"), ("", "Infra")] {
            check(vaultPicture(s, v, in: d) == nil, "\(s)/\(v): none")
        }
    }
    test("opening the tree keeps the same Touch ID view and only changes frames") {
        _ = NSApplication.shared
        for sc in scenarios() {
            let glyph = NSView()
            let p = PanelView(model: sc.model, authView: glyph, target: nil, cancel: nil, error: sc.error)
            let parent = glyph.superview
            func tree(_ v: NSView) -> TreeView? { v as? TreeView ?? v.subviews.lazy.compactMap { tree($0) }.first }
            let t = tree(p)!
            if let b = t.subviews.compactMap({ $0 as? PillButton }).first {
                let h = t.frame.height
                t.toggle(b)
                check(t.frame.height > h, "\(sc.name): opening adds rows")
            }
            check(glyph.superview === parent && parent != nil, "\(sc.name): the same view")
            check(p.cancelButton.frame.maxY == p.frame.height, "\(sc.name): the bar stays at the bottom")
        }
    }
    test("an agent's session is found by pid, and not for a reused pid") {
        let d = tempDir()
        let dir = d.appendingPathComponent(".claude/sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"pid":77,"name":"demo-app-21","cwd":"/tmp/x","procStart":"Sun Sep  9 01:46:40 2001","extra":[1]}"#.utf8).write(to: dir.appendingPathComponent("77.json"))
        let got = agentSession(pid: 77, start: 1_000_000_000_500_000, home: d.path)
        check(got?.name == "demo-app-21" && got?.place == "/tmp/x", "\(String(describing: got))")
        check(agentSession(pid: 77, start: 1_000_000_009_000_000, home: d.path) == nil, "a reused pid")
        check(agentSession(pid: 78, start: 1, home: d.path) == nil, "no file")
    }
    test("what and where: items by place, and Everything when it is, or nothing is stated") {
        let m = panelModel(headers: [theHeader], use: use([item(1), item(2, vault: "Infra"), item(3)]), caller: fakeCaller(), status: known)
        check(m.groups.map(\.place) == ["1Password › Private", "1Password › Infra"] && m.groups[0].rows.count == 2, "\(m.groups)")
        check(m.groups[0].rows[0] == ItemRow(item: "item1", field: "password"), "item and field")
        let two = panelModel(headers: [theHeader], use: use([item(1), item(2, account: "work.1password.com")]), caller: fakeCaller(), status: known)
        check(two.groups.map(\.place) == ["1Password › my.1password.com › Private", "1Password › work.1password.com › Private"], "accounts: \(two.groups.map(\.place))")
        for u in [use([], everything: true), use([item(1)], everything: true), nil] {
            let e = panelModel(headers: [theHeader], use: u, caller: fakeCaller(), status: known)
            check(e.everything && e.level == .full && e.groups == [Group(service: theHeader.label, account: "", vault: "", rows: [ItemRow(item: "Everything", field: "")])], "everything: \(e.groups)")
        }
        // Kinds: a row keeps its own only where it differs from the request's, and an item's fields join only within a kind.
        var w = use([Item(account: "", vault: "P", item: "a", field: "set password", verb: "write"), Item(account: "", vault: "P", item: "a", field: "set token"),
                     Item(account: "", vault: "P", item: "a", field: "delete note", verb: "delete")])
        w.verb = "write"
        let k = panelModel(headers: [theHeader], use: w, caller: fakeCaller(), status: known)
        check(k.groups[0].rows == [ItemRow(item: "a", field: "set password, set token"), ItemRow(item: "a", field: "delete note", kind: "delete")], "\(k.groups[0].rows)")
        check(k.kinds == ["write", "delete"], "\(k.kinds)")
        let many = panelModel(headers: [theHeader], use: use((1...7).map { item($0) }), caller: fakeCaller(), status: known)
        check(many.heading == "7 secrets", "\(String(describing: many.heading))")
    }
    test("the model: shows only cleaned strings") {
        var c = fakeCaller()
        c.path = "/x/\u{202E}evil"
        let m = panelModel(headers: [theHeader], use: use([item(1)]), caller: c, status: .new)
        check(!m.tree.map(\.name).joined().unicodeScalars.contains("\u{202E}"), "bidi in the asker's name")
    }
}

// MARK: the caller, from the real process table

func registerCallerTests() {
    test("the signature of a running process: valid, ad hoc, with a code hash") {
        guard case .valid(let h, let adHoc, _) = checkSignature(pid: getpid()) else { return check(false, "own signature is \(checkSignature(pid: getpid()))") }
        check(h.count == 40 && adHoc, "hash \(h) adHoc \(adHoc)")
    }
    test("the chain goes up past the shells and login and ends at the process itself") {
        let c = chain(from: getpid())
        check(c.last?.name == "inkan-test", "last link \(String(describing: c.last))")
        let sh = Process(), out = Pipe()
        let script = tempDir().appendingPathComponent("hello.sh")
        try Data("'\(CommandLine.arguments[0])' spawn '\(CommandLine.arguments[0])' probe; :\n".utf8).write(to: script)
        sh.executableURL = URL(fileURLWithPath: "/bin/bash")
        sh.arguments = [script.path, "--password=hunter2"]
        sh.standardOutput = out
        try sh.run()
        let got = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        check(got.contains("bash hello.sh") && !got.contains("hunter2"), "a shell shows its script and no other argument: \(got)")
        check(isInterpreter("python3.12") && isInterpreter("node") && !isInterpreter("ffsop"), "interpreters")
    }
    test("a caller that became another program after starting us is not verified") {
        let me = CommandLine.arguments[0], p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: me)
        p.arguments = ["swap", me, me, "probe", "late"]
        p.standardOutput = out
        try p.run()
        let got = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        check(got == "verified=false\n", "got \(got)")
    }
    test("a caller that has exited fails closed") {
        // A background child outlives its shell: when it runs, launchd is its parent.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "( sleep 0.6; exec '\(CommandLine.arguments[0])' probe ) & exit 0"]
        let pipe = Pipe()
        p.standardOutput = pipe
        try! p.run()
        let got = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        check(got == "verified=false\n", "got \(got)")
        let q = Process()
        q.executableURL = URL(fileURLWithPath: "/bin/sh")
        q.arguments = ["-c", "'\(CommandLine.arguments[0])' probe; :"]
        let pipe2 = Pipe()
        q.standardOutput = pipe2
        try! q.run()
        let live = String(decoding: pipe2.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        check(live.hasPrefix("verified=true name="), "a live parent is resolved: \(live)")
    }
}

// MARK: the prompt's behaviour, offscreen: no window, no focus change, no Touch ID

func offscreenPrompt(level: Level = .narrow, caller: Caller? = nil, auth: @escaping Prompt.Authenticate, unseal: @escaping (LAContext) throws -> Data = { _ in Data("plain".utf8) }) -> Prompt {
    let c = caller ?? resolveCaller()
    let model = panelModel(headers: [theHeader], use: use([item()]), caller: c, status: level == .full ? .new : known)
    let p = Prompt(model: model, sealedBy: "ffsop", caller: c, authenticate: auth, unseal: unseal)
    p.offscreen = true
    return p
}

func outcomeName(_ r: Result<Data, Fail>) -> String {
    switch r {
    case .success(let d): return "ok:" + String(decoding: d, as: UTF8.self)
    case .failure(let f): return f.name
    }
}

func registerPromptTests() {
    test("contrast: every text colour is at least 7:1 on its panel and box") {
        for (name, ratio) in Palette.contrastPairs() { check(ratio >= 7.0, "\(name) is \(ratio):1") }
        check(Palette.contrastPairs().count == 194, "all pairs covered")
    }
    test("the verb: each kind of write has its own symbol and colour, at a read's size; a read has none") {
        func model(_ verb: String?, _ items: [Item] = [item(1)]) -> PanelModel {
            var u = use(items)
            if let verb { u.verb = verb }
            return panelModel(headers: [theHeader], use: verb == nil ? nil : u, caller: fakeCaller(), status: known)
        }
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        func panel(_ m: PanelModel) -> PanelView { PanelView(model: m, authView: NSView(), target: nil, cancel: nil) }
        for verb in verbs { check(model(verb).verb == verb, "carries \(verb)") }
        check(model(nil).verb == "read" && !model(nil).writes, "no stated use is not a write")
        for verb in ["create", "write", "delete", "move"] { check(model(verb).writes, "\(verb) writes") }
        for verb in ["read", "sign", "decrypt"] { check(!model(verb).writes && Palette.write(verb) == nil, "\(verb) does not write") }
        for verb in ["create", "write", "delete", "move"] { check(model(verb).spoken.contains("asks to \(verb)"), "\(verb) said aloud") }
        let kinds = ["create", "write", "delete", "move"].compactMap { Palette.write($0) }
        check(Set(kinds.map(\.symbol)).count == 4, "four symbols")
        check(Set(kinds.map { $0.fill.usingColorSpace(.sRGB)!.hashValue }).count == 4, "four fills")
        check(!kinds.contains { $0.fill.usingColorSpace(.sRGB) == Palette.deny.usingColorSpace(.sRGB) }, "none is DENY's red")
        let read = panel(model("read"))
        check(!all(read).contains { ($0 as? FillView)?.border != nil && ($0 as? FillView)?.borderWidth == 2 }, "a read has no outline")
        for verb in ["create", "write", "delete", "move"] {
            let p = panel(model(verb))
            check(p.frame.height == read.frame.height, "\(verb) is the size of a read")
            check(all(p).contains { ($0 as? FillView)?.border == Palette.write(verb)!.text }, "\(verb)'s items are outlined in its colour")
        }
        // A move: one item in two vaults, read as one move, with no rule between them; a read of two vaults keeps it.
        func rules(_ v: NSView) -> Int { all(v).filter { $0.frame.height == 1 && ($0 as? FillView)?.fill == Palette.line }.count }
        let two = [item(1, vault: "Private"), item(1, vault: "Infra")]
        let moved = panel(model("move", two)), readTwo = panel(model("read", two))
        check(rules(moved) == 0 && rules(readTwo) == 1, "no rule in a move: \(rules(moved)), \(rules(readTwo))")
        check(moved.frame.height == readTwo.frame.height, "a move is the size of a read")
    }
    test("a batch: each row is drawn in its own kind; the outline is the one kind, or none for a mix") {
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        func onScreen(_ v: NSView) -> CGFloat { v.convert(NSPoint.zero, to: nil).y }
        func batch(_ kinds: [String], verb: String = "write") -> PanelView {
            var u = use(kinds.enumerated().map { n, k in Item(account: "", vault: "Private", item: "item\(n)", field: "f\(n)", verb: k) })
            u.verb = verb
            let p = PanelView(model: panelModel(headers: [theHeader], use: u, caller: fakeCaller(), status: known), authView: NSView(), target: nil, cancel: nil)
            let w = NSWindow(contentRect: p.frame, styleMask: [], backing: .buffered, defer: true)
            w.contentView = p
            return p
        }
        let mix = ["create", "write", "delete", "move", "create"]
        let p = batch(mix)
        // The tiles, top to bottom: each its row's kind.
        let tiles = all(p).compactMap { $0 as? FillView }.filter { $0.identifier == contentIcon && $0.frame.width == 32 && $0.fill != nil }
            .sorted { onScreen($0) > onScreen($1) }
        let fills = tiles.compactMap { t in writeKinds.first { Palette.write($0)!.fill == t.fill } }
        check(fills == mix, "tiles: \(fills)")
        // Each row's field text in its kind's colour.
        for (n, k) in mix.enumerated() {
            let t = all(p).compactMap { $0 as? NSTextField }.first { $0.stringValue.hasSuffix("f\(n)") }
            let a = t?.attributedStringValue
            let colour = a.flatMap { $0.attribute(.foregroundColor, at: $0.length - 1, effectiveRange: nil) as? NSColor }
            check(colour == Palette.write(k)!.text, "row \(n) field in \(k)'s colour")
        }
        let boxes = all(p).compactMap { $0 as? FillView }.filter { $0.fill == Palette.raised }
        check(boxes.count == 1 && boxes[0].border == nil && boxes[0].borderWidth == 1, "a mix has no outline, as a read")
        // One kind: its outline, whatever the request's verb; and the size of the same rows with no item verbs.
        for k in writeKinds {
            let one = batch([k, k, k])
            let box = all(one).compactMap { $0 as? FillView }.first { $0.fill == Palette.raised }
            check(box?.border == Palette.write(k)!.text && box?.borderWidth == 2, "three \(k)s are outlined in \(k)")
            check(one.frame.size == batch([k, k, k].map { _ in "write" }).frame.size, "\(k): a batch is the size of the plain list")
        }
        check(p.frame.size == batch(Array(repeating: "write", count: 5)).frame.size, "a mix is the size of a plain list")
        // A move among other kinds keeps the rule between vaults; a batch of only moves has none.
        func rules(_ v: NSView) -> Int { all(v).filter { $0.frame.height == 1 && ($0 as? FillView)?.fill == Palette.line }.count }
        func two(_ ks: [String]) -> PanelView {
            var u = use([Item(account: "", vault: "Private", item: "a", field: "move to Infra", verb: ks[0]), Item(account: "", vault: "Infra", item: "a", field: "move here", verb: ks[1])])
            u.verb = "write"
            return PanelView(model: panelModel(headers: [theHeader], use: u, caller: fakeCaller(), status: known), authView: NSView(), target: nil, cancel: nil)
        }
        check(rules(two(["move", "move"])) == 0 && rules(two(["move", "create"])) == 1, "rules: \(rules(two(["move", "move"]))), \(rules(two(["move", "create"])))")
    }
    test("a batch is said by kind: how many of each, then each kind's items; a move's two rows are one") {
        var u = use([Item(account: "", vault: "Private", item: "new-a", field: "set token", verb: "create"), Item(account: "", vault: "Private", item: "new-b", field: "set password", verb: "create"),
                     Item(account: "", vault: "Private", item: "old", field: "delete the item", verb: "delete"),
                     Item(account: "", vault: "Private", item: "db", field: "move to Infra", verb: "move"), Item(account: "", vault: "Infra", item: "db", field: "move here from Private", verb: "move")])
        u.verb = "write"
        let s = panelModel(headers: [theHeader], use: u, caller: fakeCaller(), status: known).spoken
        let want = "hitsu asks to create 2 items, delete 1, move 1. Create: new-a set token, new-b set password, in Private, in 1Password. Delete: old delete the item, in Private, in 1Password. "
            + "Move: db move to Infra, in Private, in 1Password; db move here from Private, in Infra, in 1Password. Use Touch ID to allow."
        check(s.contains(want), s)
        // One kind, by item or by request: said as before.
        u.items = u.items.map { var i = $0; i.verb = "delete"; return i }
        let one = panelModel(headers: [theHeader], use: u, caller: fakeCaller(), status: known)
        check(one.kinds == ["delete"] && one.spoken.contains("hitsu asks to delete 5 secrets: new-a set token, new-b set password, old delete the item, db move to Infra, in Private"), one.spoken)
    }
    test("a countdown stands in for the sensor until it works, and not on an error") {
        let sc = scenarios()[0]
        func rings(_ v: NSView) -> [ArmRing] { (v as? ArmRing).map { [$0] } ?? v.subviews.flatMap(rings) }
        let glyph = NSView(), p = PanelView(model: sc.model, authView: glyph, target: nil, cancel: nil)
        p.arming = 1.2
        check(!rings(p)[0].isHidden && glyph.alphaValue == 0 && rings(p)[0].frame == glyph.frame, "counting down")
        p.arming = nil
        check(rings(p)[0].isHidden && glyph.alphaValue == 1, "live")
    }
    test("Touch ID is not evaluating during the arming delay on Full, and starts at once on Narrow") {
        for (level, lo, hi) in [(Level.full, 1.5, 2.2), (Level.narrow, 0.55, 1.1)] {
            let t0 = Date()
            var first: Date?
            let p = offscreenPrompt(level: level, auth: { _, reply in first = first ?? Date(); reply(true, nil) })
            let r = p.run()
            let dt = first.map { $0.timeIntervalSince(t0) } ?? -1
            check(outcomeName(r) == "ok:plain", "\(level): \(outcomeName(r))")
            check(dt >= lo && dt <= hi, "\(level): evaluation began after \(dt) s, want \(lo)...\(hi)")
        }
    }
    test("the unseal runs only after an approval, and a refusal releases nothing") {
        var unsealed = false
        let p = offscreenPrompt(auth: { _, reply in reply(false, LAError(.userCancel)) }, unseal: { _ in unsealed = true; return Data("plain".utf8) })
        check(outcomeName(p.run()) == "cancelled" && !unsealed, "refused")
    }
    test("a click that brings the window forward does not deny") {
        check(!DenyBar(title: "DENY", target: nil, action: nil).acceptsFirstMouse(for: nil), "DENY takes no first click")
    }
    test("Cancel, SIGTERM, a vanished caller and the timeout all end it with nothing released") {
        var p = offscreenPrompt(auth: { _, _ in })
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { p.cancel() }
        check(outcomeName(p.run()) == "cancelled", "cancel")
        p = offscreenPrompt(auth: { _, _ in })
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { kill(getpid(), SIGTERM) }
        check(outcomeName(p.run()) == "cancelled", "SIGTERM")
        var asked = false
        var gone = resolveCaller()
        gone.pid = 999_999
        p = offscreenPrompt(caller: gone, auth: { _, _ in asked = true })
        check(outcomeName(p.run()) == "cancelled" && !asked, "caller gone")
        p = offscreenPrompt(auth: { _, _ in })
        p.timeout = 1
        check(outcomeName(p.run()) == "timeout", "timeout")
    }
    test("a failure after approval is the key's: bad_blob stays bad_blob, anything else is key_invalid") {
        var p = offscreenPrompt(auth: { _, reply in reply(true, nil) }, unseal: { _ in throw Fail.badBlob("x") })
        p.errorDwell = 0.2
        check(outcomeName(p.run()) == "bad_blob", "bad blob")
        p = offscreenPrompt(auth: { _, reply in reply(true, nil) }, unseal: { _ in throw NSError(domain: "x", code: 1) })
        p.errorDwell = 0.2
        check(outcomeName(p.run()) == "key_invalid", "other")
    }
    test("a refusal from the evaluation is classified") {
        check(classify(LAError(.userCancel)).name == "cancelled", "user cancel")
        check(classify(LAError(.authenticationFailed)).name == "cancelled", "failed")
        check(classify(LAError(.biometryLockout)).name == "unavailable", "lockout")
        check(classify(LAError(.biometryNotAvailable)).name == "unavailable", "not available")
        check(classify(NSError(domain: NSOSStatusErrorDomain, code: Int(errSecUserCanceled))).name == "cancelled", "os cancel")
        check(classify(NSError(domain: "other", code: 1)).name == "internal", "other")
    }
}

// MARK: the window's layout, from the render fixtures

func registerLayoutTests() {
    test("nothing in the window is smaller than 13 pt") {
        func fonts(_ v: NSView, _ out: inout [CGFloat]) {
            if let t = v as? NSTextField {
                t.attributedStringValue.enumerateAttribute(.font, in: NSRange(location: 0, length: t.attributedStringValue.length)) { f, _, _ in if let f = f as? NSFont { out.append(f.pointSize) } }
            }
            if let b = v as? NSButton { b.attributedTitle.enumerateAttribute(.font, in: NSRange(location: 0, length: b.attributedTitle.length)) { f, _, _ in if let f = f as? NSFont { out.append(f.pointSize) } } }
            v.subviews.forEach { fonts($0, &out) }
            (v as? NSScrollView)?.documentView.map { fonts($0, &out) }
        }
        for sc in scenarios() {
            let p = PanelView(model: sc.model, authView: NSView(), target: nil, cancel: nil, error: sc.error)
            var sizes: [CGFloat] = []
            fonts(p, &sizes)
            check(!sizes.isEmpty && sizes.min()! >= 13, "\(sc.name): smallest text \(sizes.min() ?? 0) pt")
        }
    }
}
