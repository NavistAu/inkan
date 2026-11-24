import CryptoKit
import Foundation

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
    let d = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("inkan-test-\(UUID().uuidString)")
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
}

// MARK: sanitising

func registerSanitiseTests() {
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
            #"{"v":1,"blob":"\#(goodBlob)","use":{"verb":"delete"}}"#,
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
