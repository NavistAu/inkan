import CryptoKit
import Foundation

// `build/inkan-test fuzz [seconds] [seed]`: seeded, repeatable. Each case draws from Rng(seed + iteration),
// so the same seed replays the same cases. A crash, a hang (10 s in one case) or a broken invariant stops
// it and prints the target, seed, iteration and the input in base64. Software keys, nothing on screen.

final class Rng {
    var s: UInt64
    init(s: UInt64) { self.s = s }
    func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    func int(_ n: Int) -> Int { n <= 0 ? 0 : Int(next() % UInt64(n)) }
    func chance(_ pct: Int) -> Bool { int(100) < pct }
    func pick<T>(_ a: [T]) -> T { a[int(a.count)] }
    func bytes(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8(truncatingIfNeeded: next()) }) }
}

// MARK: reporting; the case being run is kept in a C buffer so that a crash handler can print it

private let msgCap = 7000
private let msgBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: msgCap)
private var msgLen = 0
private var fuzzSeed: UInt64 = 0, fuzzIter = 0, fuzzInput = Data(), beat = Date()

private func note(_ target: String, _ input: Data) {
    fuzzInput = input
    beat = Date()
    let m = Array("target=\(target) seed=\(fuzzSeed) iter=\(fuzzIter) input(base64)=\(input.prefix(4000).base64EncodedString())\n".utf8).prefix(msgCap)
    m.withUnsafeBufferPointer { msgBuf.update(from: $0.baseAddress!, count: m.count) }
    msgLen = m.count
}

private func bust(_ why: String) -> Never {
    print("FUZZ FAIL  \(why)")
    print(String(decoding: UnsafeBufferPointer(start: msgBuf, count: msgLen), as: UTF8.self), terminator: "")
    print("text: \(String(decoding: fuzzInput.prefix(600), as: UTF8.self).debugDescription)")
    print("replay: build/inkan-test fuzz <seconds> \(fuzzSeed)   (case \(fuzzIter))")
    exit(1)
}

private func expect(_ ok: @autoclosure () -> Bool, _ why: @autoclosure () -> String) { if !ok() { bust(why()) } }

private func guardCrashes() {
    for sig in [SIGILL, SIGTRAP, SIGSEGV, SIGBUS, SIGABRT, SIGFPE] {
        signal(sig) { _ in
            let head = Array("\nFUZZ CRASH\n".utf8)
            _ = write(2, head, head.count)
            _ = write(2, msgBuf, msgLen)
            _exit(1)
        }
    }
    Thread.detachNewThread {
        while true {
            sleep(1)
            if Date().timeIntervalSince(beat) > 10 {
                let head = Array("\nFUZZ HANG (10 s in one case)\n".utf8)
                _ = write(2, head, head.count)
                _ = write(2, msgBuf, msgLen)
                _exit(1)
            }
        }
    }
}

// MARK: generators

private let odd: [[UInt32]] = [
    Array(0...0x1f), Array(0x7f...0x9f), [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x61C, 0x200E, 0x200F],
    [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0xAD, 0x180E], [0x2028, 0x2029], [0xE000, 0xF8FF, 0xF0000, 0x10FFFD],
    [0x378, 0xFFFF, 0x10FFFF, 0xFDD0, 0xE0001], Array(0x300...0x36F), [0xA0, 0x2000, 0x2003, 0x200A, 0x202F, 0x205F, 0x3000, 0x1680],
    Array(0xE0020...0xE007F), Array(0xFE00...0xFE0F), [0x3164, 0xFFA0, 0x2800, 0xFFFC],
]
private let hiding: Set<UInt32> = Set(odd[0] + odd[1] + odd[2] + odd[3] + odd[4])   // what clean must always remove

private func scalar(_ r: Rng) -> Unicode.Scalar {
    switch r.int(10) {
    case 0..<4: return Unicode.Scalar(UInt8(0x61 + r.int(26)))
    case 4..<8: return Unicode.Scalar(r.pick(r.pick(odd)))!
    case 8: while true { if let u = Unicode.Scalar(UInt32(r.int(0x110000))) { return u } }
    default: return r.pick([" ", "/", "."])
    }
}

private func nasty(_ r: Rng, upTo n: Int = 12) -> String {
    var s = String.UnicodeScalarView()
    for _ in 0..<r.int(n + 1) { s.append(scalar(r)) }
    return String(s)
}

/// word with characters clean removes put in it: it must compare equal to word after cleaning.
private func taint(_ w: String, _ r: Rng) -> String {
    var s = String.UnicodeScalarView()
    for u in w.unicodeScalars { if r.chance(30) { s.append(Unicode.Scalar(r.pick(r.pick(Array(odd[0...4]))))!) }; s.append(u) }
    return String(s)
}

private func randomJSON(_ r: Rng, depth: Int = 0) -> Any {
    switch r.int(depth > 2 ? 6 : 9) {
    case 0: return Int(truncatingIfNeeded: r.next())
    case 1: return r.chance(50)
    case 2: return NSNull()
    case 3: return Double(r.int(1000)) / 7
    case 4, 5: return nasty(r)
    case 6: return (0..<r.int(4)).map { _ in randomJSON(r, depth: depth + 1) }
    default: return Dictionary((0..<r.int(4)).map { _ in (nasty(r, upTo: 4), randomJSON(r, depth: depth + 1)) }, uniquingKeysWith: { a, _ in a })
    }
}

/// A value for a field: usually the right one, sometimes any other type.
private func field(_ r: Rng, _ right: @autoclosure () -> Any) -> Any { r.chance(85) ? right() : randomJSON(r) }

private func requestObject(_ r: Rng) -> [String: Any] {
    var top: [String: Any] = ["v": field(r, 1)]
    let blob = r.chance(80) ? r.bytes(1 + r.int(80)).base64EncodedString() : nasty(r)
    if r.chance(25) { top["blobs"] = field(r, (0..<r.int(35)).map { _ in r.bytes(1 + r.int(20)).base64EncodedString() }) }
    if r.chance(80) || top["blobs"] == nil { top["blob"] = field(r, blob) }
    if r.chance(10) { top["scope"] = field(r, "command") }
    if r.chance(10) { top["surprise"] = randomJSON(r) }
    if r.chance(90) {
        var use: [String: Any] = ["verb": field(r, r.pick(verbs + ["delete", ""]))]
        if r.chance(60) { use["service"] = field(r, nasty(r)) }
        if r.chance(60) { use["for"] = field(r, r.pick(["/usr/bin/" + nasty(r), nasty(r)])) }
        if r.chance(30) { use["everything"] = field(r, r.chance(50)) }
        if r.chance(20) { use["command"] = field(r, (0..<r.int(40)).map { _ in field(r, nasty(r, upTo: 30)) }) }
        if r.chance(5) { use["surprise"] = 1 }
        let n = r.pick([0, 1, 2, 5, 6, 7, 50, 200, 201])
        use["items"] = field(r, (0..<n).map { _ -> Any in
            var d: [String: Any] = ["vault": field(r, nasty(r)), "item": field(r, nasty(r, upTo: 90))]
            if r.chance(60) { d["account"] = field(r, nasty(r)) }
            if r.chance(60) { d["field"] = field(r, nasty(r)) }
            if r.chance(20) { d["verb"] = field(r, r.pick(verbs + ["", "Move"])) }
            if r.chance(15) {
                let kind = r.pick(["kv", "prose", "file", "diff", "bogus"])
                var blk: [String: Any] = ["type": kind]
                if r.chance(50) { blk["title"] = field(r, nasty(r, upTo: 80)) }
                switch kind {
                case "kv":
                    blk["entries"] = [["key": field(r, nasty(r)), "value": field(r, nasty(r, upTo: 120))]]
                case "prose":
                    blk["text"] = field(r, nasty(r, upTo: 200))
                case "file":
                    blk["path"] = field(r, r.pick(["/tmp/does-not-exist.yaml", "relative.yaml", "/dev/null"]))
                    blk["start_line"] = r.pick([0, 1, 10])
                    blk["end_line"] = r.pick([1, 20, 250])
                case "diff":
                    blk["text"] = field(r, "@@ -1,1 +1,1 @@\n-" + nasty(r, upTo: 40) + "\n+" + nasty(r, upTo: 40) + "\n")
                    if r.chance(40) { blk["path"] = "/tmp/does-not-exist.yaml"; blk["anchor"] = r.pick(["before", "after", "other"]) }
                default: break
                }
                d["detail"] = [blk]
            }
            if r.chance(3) { d["surprise"] = 1 }
            return d
        })
        top["use"] = use
    }
    return top
}

private func mutate(_ d: Data, _ r: Rng) -> Data {
    var b = d
    for _ in 0..<(1 + r.int(4)) where !b.isEmpty {
        let i = b.startIndex + r.int(b.count)
        switch r.int(7) {
        case 0: b[i] ^= UInt8(1 << r.int(8))
        case 1: b[i] = UInt8(truncatingIfNeeded: r.next())
        case 2: b.insert(contentsOf: r.bytes(1 + r.int(4)), at: i)
        case 3: b.removeSubrange(i..<min(b.endIndex, i + 1 + r.int(8)))
        case 4: b.insert(contentsOf: b[i..<min(b.endIndex, i + 1 + r.int(16))], at: i)
        case 5: b.removeSubrange(i...)
        default: b.insert(contentsOf: Data(r.pick(["\\ud800", "\\u0000", "\\u202e", "1e999", "-0", "[", "]", "{", "}", ",", ":", "\"", "null", "true"]).utf8), at: i)
        }
    }
    return b
}

// MARK: invariants

/// Nothing the window could show that hides, reorders or breaks a line.
private func unsafeIn(_ s: String) -> String? {
    var marks = 0
    for u in s.unicodeScalars {
        let p = u.properties
        switch p.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: return "U+\(String(u.value, radix: 16))"
        case .spaceSeparator where u != " ": return "U+\(String(u.value, radix: 16))"
        case .nonspacingMark, .spacingMark, .enclosingMark: marks += 1; if marks > 2 { return "a run of marks" }
        default: marks = 0
        }
        if hiding.contains(u.value) { return "U+\(String(u.value, radix: 16))" }
    }
    return nil
}
private func expectSafe(_ s: String?, _ what: String, max: Int = 64) {
    guard let s else { return }
    expect(unsafeIn(s) == nil, "\(what) keeps \(unsafeIn(s)!): \(s.debugDescription)")
    expect(s.count <= max, "\(what) is \(s.count) characters")
}

// MARK: targets

private func fuzzSanitise(_ r: Rng) {
    var s = nasty(r, upTo: 200)
    if r.chance(10) { s = String(repeating: s + "a", count: 1 + r.int(60)) }
    let max = r.chance(70) ? 64 : 1 + r.int(120)
    note("sanitise max=\(max)", Data(s.utf8))
    let c = clean(s, max: max)
    expectSafe(c, "clean", max: max)
    expect(clean(c, max: max) == c, "clean is not idempotent: \(c.debugDescription) -> \(clean(c, max: max).debugDescription)")
    expect(c == c.trimmingCharacters(in: .whitespaces), "clean leaves edge spaces")
}

private func fuzzRequest(_ r: Rng) {
    var data = try! JSONSerialization.data(withJSONObject: requestObject(r))
    if r.chance(2) { data = Data(String(repeating: "[", count: 1 + r.int(200_000)).utf8) }
    else if r.chance(30) { data = mutate(data, r) }
    else if r.chance(1) { data = r.bytes(r.int(200)) }
    note("request", data)
    let q: Request
    do { q = try parseRequest(data) } catch let f as Fail where f.name == "bad_request" { return } catch { bust("parseRequest threw \(error), not bad_request") }
    // Accepted: every rule the parser promises must hold of the same bytes, read again independently.
    guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { bust("accepted what is not a JSON object") }
    expect(Set(top.keys).isSubset(of: ["v", "blob", "blobs", "use", "scope"]), "accepted an unknown top-level field")
    expect(((top["v"] as? NSNumber).map { CFGetTypeID($0) != CFBooleanGetTypeID() && $0 == 1 }) == true, "accepted v that is not 1")
    expect((1...maxBlobs).contains(q.blobs.count) && !q.blobs.contains { $0.isEmpty }, "blob count \(q.blobs.count)")
    expect(q.many == (top["blobs"] != nil) && !(q.many && top["blob"] != nil), "blob and blobs together")
    guard let u = q.use else { return expect(top["use"] == nil, "use dropped") }
    let raw = top["use"] as? [String: Any] ?? [:]
    expect(Set(raw.keys).isSubset(of: ["verb", "service", "items", "everything", "for", "command"]), "accepted an unknown use field")
    expect(verbs.contains(u.verb) && raw["verb"] as? String == u.verb, "verb \(u.verb)")
    expect(u.items.count <= maxItems && u.items.count == (raw["items"] as? [Any])?.count ?? 0, "items \(u.items.count)")
    expect(u.command.count <= maxCommand, "command \(u.command.count)")
    for i in u.items {
        for (n, v) in [("account", i.account), ("vault", i.vault), ("item", i.item), ("field", i.field)] { expectSafe(v, "item \(n)") }
        expect(!i.vault.isEmpty && !i.item.isEmpty, "empty vault or item accepted")
        expect(i.verb == nil || (writeKinds.contains(i.verb!) && writeKinds.contains(u.verb)), "an item's verb \(i.verb ?? "") on a \(u.verb)")
    }
    let rawVerbs = (raw["items"] as? [Any] ?? []).map { ($0 as? [String: Any])?["verb"] as? String }
    expect(u.items.map(\.verb) == rawVerbs, "an item's verb changed or dropped")
    for c in u.command { expectSafe(c, "command word") }
    expectSafe(u.service, "service")
    expectSafe(u.forName, "for")
    expect(u.forName.map(hasSlash) != true, "for keeps a path")
    expect(u.service != "" && u.forName != "", "empty string kept as a name")
    expect(u.everything == (raw["everything"] as? Bool ?? false), "everything changed")
}

private func randomHeader(_ r: Rng) -> Header {
    let placed = r.chance(40)
    return Header(label: "L" + nasty(r, upTo: 30), cls: r.pick(["master", "secret"]), sealedBy: "B" + nasty(r), created: "2026-01-01T00:00:00Z",
                  service: placed ? "S" + nasty(r) : nil, account: placed ? "A" + nasty(r) : nil, vault: placed ? "V" + nasty(r) : nil, requires: r.chance(20) ? "R" + nasty(r) : nil)
}

private let fuzzKeys: [Agreer] = (0..<2).map { _ in try! backend.load(try! backend.create(), context: nil) }

private func fuzzBlob(_ r: Rng) {
    let key = fuzzKeys[0], other = fuzzKeys[1]
    let h = randomHeader(r), plain = r.bytes(r.int(3000))
    guard let blob = try? sealBlob(plain, header: h, recipient: key.publicX963) else { return note("blob", Data()) }   // a header too large to seal
    note("blob", blob)
    do {
        let p = try parseBlob(blob)
        expect(p.header == h, "header changed on the way: \(p.header) != \(h)")
        expect((try? openBlob(p, with: key)) == plain, "an honest blob does not open")
        expect((try? openBlob(p, with: other)) == nil, "a blob opened with another key")
    } catch { bust("an honest blob does not parse: \(error)") }
    // tampering: any change at all, and nothing opens
    for _ in 0..<4 {
        var t = mutate(blob, r)
        if r.chance(15) { // the header of one blob on the body of another, same key
            let o = try! sealBlob(r.bytes(r.int(50)), header: randomHeader(r), recipient: key.publicX963), n = min(blob.count, o.count)
            t = o.prefix(n / 2) + blob.dropFirst(n / 2)
        }
        guard t != blob else { continue }
        note("blob tampered", t)
        do {
            let p = try parseBlob(t)
            if (try? openBlob(p, with: key)) != nil { bust("a tampered blob opened") }
        } catch let f as Fail where f.name == "bad_blob" {} catch { bust("tampered blob threw \(error), not bad_blob") }
    }
}

private func fuzzHeader(_ r: Rng) {
    let text: Data
    if r.chance(50) {
        let o: [String: Any] = Dictionary(uniqueKeysWithValues: ["label", "class", "sealed_by", "created", "service", "account", "vault", "requires", "x"].filter { _ in r.chance(60) }
            .map { ($0, $0 == "class" && r.chance(70) ? r.pick(["master", "secret", "other"]) : r.chance(80) ? nasty(r, upTo: 5) : randomJSON(r)) })
        text = (try? JSONSerialization.data(withJSONObject: o)) ?? Data()
    } else { text = r.bytes(r.int(120)) }
    let body = blobMagic + r.bytes(keyIDLength) + Data([UInt8(text.count >> 8), UInt8(text.count & 0xff)]) + text + r.bytes(65 + 28)
    let b = r.chance(15) ? mutate(body, r) : body
    note("header", b)
    do {
        let h = try parseBlob(b).header
        expect(["master", "secret"].contains(h.cls) && !h.label.isEmpty, "bad class or label accepted")
        expect(h.vault == nil || (h.service != nil && h.account != nil), "a vault without a service and account")
        expect([h.service, h.vault, h.requires].allSatisfy { $0 != "" }, "an empty service, vault or requirement")
    } catch let f as Fail where f.name == "bad_blob" {} catch { bust("parseBlob threw \(error)") }
}

private func fuzzSeen(_ r: Rng) {
    let url = try! Seen.file()
    var seen = Seen()
    for _ in 0..<r.int(6) { seen.entries[String(r.next(), radix: 16)] = SeenEntry(path: nasty(r), first: nasty(r), last: nasty(r), count: r.int(1_000_000)) }
    let enc = JSONEncoder()
    var data = (try? enc.encode(seen.entries)) ?? Data()
    if r.chance(30) { data = mutate(data, r) } else if r.chance(5) { data = r.bytes(r.int(100)) } else if r.chance(5) { data = (try? JSONSerialization.data(withJSONObject: randomJSON(r), options: .fragmentsAllowed)) ?? Data() }
    note("seen.json", data)
    try! data.write(to: url)
    let got = Seen.load()
    expect(got.entries == ((try? JSONDecoder().decode([String: SeenEntry].self, from: data)) ?? [:]), "seen.json read as something it is not")
    guard (try? JSONDecoder().decode([String: SeenEntry].self, from: data)) == nil || r.chance(50) else { return }
    try! seen.save()
    expect(Seen.load() == seen, "seen.json does not round-trip")
    var s2 = seen
    let hash = r.chance(50) ? (seen.entries.keys.first ?? "h") : "new" + String(r.int(100))
    let before = seen.entries[hash]
    s2.record(cdhash: hash, path: "/p", now: "T")
    expect(s2.entries[hash]?.count == (before?.count ?? 0) + 1 && s2.entries[hash]?.last == "T" && s2.entries[hash]?.first == (before?.first ?? "T"), "record")
    expect(s2.entries.count == seen.entries.count + (before == nil ? 1 : 0), "record added or lost an entry")
    // who is known: the helper's verdict on a caller against the file
    let c = randomCaller(r, hash: hash, seen: seen)
    let want: CallerStatus
    if !c.verified || c.path == nil { want = .unverified }
    else if c.runsScripts { want = .script }
    else if c.signature == .unchecked { want = .unverified }
    else if case .invalid(let why) = c.signature { want = .unsigned(why) }
    else if case .valid(let h, _, _) = c.signature {
        if c.injectable { want = .injectable }
        else if let e = seen.entries[h] { want = .known(count: e.count, last: e.last) }
        else if let last = seen.entries.values.filter({ $0.path == c.path }).map(\.last).max() { want = .changed(lastApproved: last) }
        else { want = .new }
    } else { want = .unverified }
    note("assess", Data("\(c)".utf8))
    expect(assess(c, seen: seen) == want, "assess says \(assess(c, seen: seen)), want \(want) for \(c)")
    // recorded only after a successful unseal, and only a program that can be checked
    try! enc.encode(seen.entries).write(to: url)
    try! recordSeen(c)
    let after = Seen.load().entries
    if !c.runsScripts, !c.injectable, case .valid(let h, _, _) = c.signature, c.path != nil { expect(after[h]?.count == (seen.entries[h]?.count ?? 0) + 1, "a checked caller is not recorded") }
    else { expect(after == seen.entries, "an unchecked caller was recorded") }
}

private func randomCaller(_ r: Rng, hash: String? = nil, seen: Seen = Seen()) -> Caller {
    let paths = ["/Users/me/.local/bin/ffsop", "/Applications/Ghostty.app/Contents/MacOS/ghostty", "/bin/zsh", "/usr/bin/python3", "/x/" + clean(nasty(r))]
    var path: String? = r.chance(90) ? r.pick(paths) : nil
    if let k = seen.entries.values.first?.path, r.chance(30) { path = k }
    let sig: Signature = r.chance(70) ? .valid(cdhash: hash ?? String(r.next(), radix: 16), adHoc: r.chance(50), team: r.chance(30) ? "TEAM" : nil)
        : r.chance(50) ? .invalid(nasty(r)) : .unchecked
    let chain = (0..<r.int(5)).map { _ in
        ChainLink(name: clean(nasty(r)), path: r.pick(paths), interpreter: r.chance(30), session: r.chance(25) ? clean(nasty(r)) : nil,
                  place: r.chance(25) ? clean(nasty(r)) : nil, script: r.chance(20) ? clean(nasty(r)) : nil)
    }
    return Caller(pid: 100, start: 1, path: path, signature: sig, chain: chain, verified: r.chance(85), runsScripts: r.chance(20), injectable: r.chance(20))
}

private func fuzzSession(_ r: Rng) {
    let home = tempDir(), dir = home.appendingPathComponent(".claude/sessions")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let pid = pid_t(1 + r.int(99_999)), start = UInt64(1_700_000_000_000_000) + UInt64(r.int(100_000_000)) * 1000
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    let mode = r.int(4)   // 0 matches, 1 a reused pid (another start), 2 another pid inside, 3 anything
    let at = Double(start) / 1_000_000 + (mode == 1 ? Double(r.pick([-1, 1]) * (3 + r.int(100_000))) : Double(r.int(1800)) / 1000 - 0.9)
    let name = r.chance(80) ? nasty(r, upTo: 40) : nil, cwd = r.chance(80) ? "/Users/me/" + nasty(r, upTo: 40) : nil
    var o: [String: Any] = ["pid": mode == 2 ? Int(pid) + 1 : Int(pid), "procStart": f.string(from: Date(timeIntervalSince1970: at))]
    o["name"] = name; o["cwd"] = cwd
    var data = try! JSONSerialization.data(withJSONObject: mode == 3 ? randomJSON(r) : o, options: .fragmentsAllowed)
    if mode == 3 && r.chance(50) { data = mutate(try! JSONSerialization.data(withJSONObject: o), r) }
    note("session file mode=\(mode) start=\(start) pid=\(pid)", data)
    try! data.write(to: dir.appendingPathComponent("\(pid).json"))
    let got = agentSession(pid: pid, start: start, home: home.path)
    if mode == 0 { expect(got?.name == clean(name ?? "unnamed") && got?.place == clean(displayPath(cwd ?? "")), "a matching session is not read: \(String(describing: got))") }
    if mode == 1 || mode == 2 { expect(got == nil, "a session of another process was named: \(String(describing: got))") }
    if let got { expectSafe(got.name, "session name"); expectSafe(got.place, "session place") }
    try? FileManager.default.removeItem(at: home)
}

private func isBroad(_ use: Use, _ blobs: Int) -> Bool { use.items.count > 5 || blobs > 5 || Set(use.items.map(\.account)).count > 1 }

private func expectedLevel(_ use: Use?, _ status: CallerStatus, _ blobs: Int) -> Level {
    guard case .known = status else { return .full }
    guard let use, !use.items.isEmpty, !use.everything else { return .full }
    return isBroad(use, blobs) ? .broad : .narrow
}

private func fuzzDecide(_ r: Rng) {
    let words = ["alpha", "beta", "gamma"]
    let n = r.pick([0, 1, 2, 5, 6, 7, 30])
    let oneAccount = r.pick(words), single = r.chance(50)
    let items = (0..<n).map { _ in Item(account: single ? oneAccount : r.pick(words), vault: r.pick(words), item: clean("i" + nasty(r)), field: r.chance(50) ? clean(nasty(r, upTo: 5)) : "") }
    let u = Use(verb: r.pick(verbs), service: r.chance(70) ? "1Password" : nil, items: items, everything: r.chance(15), forName: r.chance(50) ? clean(r.pick(["ffsop", "Ghostty", "ghostty", nasty(r)])) : nil, command: [])
    var headers = [randomHeader(r)]
    if r.chance(60) {   // sealed to the vaults: the same two words, dirtied
        headers = (0..<1 + r.int(r.chance(20) ? 8 : 3)).map { _ in var h = randomHeader(r); h.service = "svc"; h.account = taint(r.pick(words), r); h.vault = taint(r.pick(words), r); return h }
        if r.chance(30) { headers[0].service = "other" }
        if r.chance(10) { headers[0].vault = nil }
    } else if r.chance(10) { headers.append(randomHeader(r)) }
    let status: CallerStatus = r.pick([known, .new, .changed(lastApproved: r.pick(["2026-11-21T10:00:00Z", "junk"])), .script, .unsigned("x"), .unverified, known, known])
    let caller = randomCaller(r)
    note("decide", Data("\(String(describing: u)) \(headers) \(status)".utf8))
    let bound: Use?
    do { bound = try bind(r.chance(10) ? nil : u, to: headers) } catch let f as Fail where f.name == "bad_request" { return } catch { bust("bind threw \(error)") }
    if headers.contains(where: { $0.vault != nil }), let b = bound, !b.items.isEmpty, !b.everything {
        let sealedTo = Set(headers.map { [clean($0.account!), clean($0.vault!)] })
        expect(Set(b.items.map { [$0.account, $0.vault] }) == sealedTo && b.service == clean(headers[0].service!), "bind let through items not in the vaults of the blobs")
    }
    let m = panelModel(headers: headers, use: bound, caller: caller, status: status)
    let want = expectedLevel(bound, status, headers.count)
    expect(m.level == want, "level \(m.level), the flags justify \(want)")
    expect(m.everything == (bound == nil || bound!.items.isEmpty || bound!.everything), "everything is \(m.everything)")
    let counted = !m.everything && isBroad(bound!, headers.count)
    expect((m.heading != nil) == counted, "heading \(String(describing: m.heading)) for \(want)")
    expect(!m.tree.isEmpty && m.tree.last!.important && m.tree.allSatisfy { $0.tag == nil || $0.important }, "the caller or a flagged program is folded away")
    if case .known = status {} else { expect(m.tree.contains { $0.tag != nil } && m.spoken.unicodeScalars.starts(with: "Warning: ".unicodeScalars), "a flagged caller is not marked") }
    expect(m.spoken.contains("Touch ID") && m.spoken.contains("Escape"), "spoken lacks the instructions")
    for t in m.tree { for (w, s) in [("tree name", t.name), ("tree session", t.session), ("tree place", t.place), ("tree tag", t.tag)] { expectSafe(s, w, max: 100) } }
    for g in m.groups { for (w, s) in [("group service", g.service), ("group account", g.account), ("group vault", g.vault)] { expectSafe(s, w) }
        for row in g.rows { expectSafe(row.item, "row item"); expectSafe(row.field, "row field", max: 1000) } }
    expectSafe(m.heading, "heading")
    expectSafe(m.spoken, "spoken", max: 100_000)
    if !m.everything, let b = bound {   // what the window shows is what is released
        let shown = m.groups.flatMap { g in g.rows.map { (g.vault, $0.item, $0.field) } }
        for i in b.items { expect(shown.contains { $0.0 == i.vault && $0.1 == i.item && (i.field.isEmpty || $0.2.range(of: i.field, options: .literal) != nil) }, "an item asked for is not shown: \(i)") }
    }
}

private func fuzzInterpreters(_ r: Rng) {
    let names = shells.union(interpreters).sorted()
    var n = r.pick(names)
    if r.chance(30) { n = n.uppercased() }
    let suffix = String((0..<r.int(5)).map { _ in r.pick(Array("0123456789._-")) })
    note("runsScripts", Data((n + suffix).utf8))
    expect(runsScripts("/usr/bin/" + n + suffix), "\(n + suffix) is not taken for a program that runs scripts")
    let decoy = n + "q" + (r.chance(50) ? suffix : "")
    expect(!runsScripts("/usr/bin/" + decoy), "\(decoy) is taken for an interpreter: matched by prefix")
    expect(!runsScripts("/Users/me/" + n + "/ffsop"), "a folder named \(n) makes its program an interpreter")
}

func runFuzz(seconds: Double, seed: UInt64?) -> Int32 {
    fuzzSeed = seed ?? UInt64(Date().timeIntervalSince1970 * 1000) & 0xFFFF_FFFF
    print("fuzz: seed \(fuzzSeed), \(Int(seconds)) s")
    _ = freshDir()
    guardCrashes()
    let targets: [(String, (Rng) -> Void)] = [("request", fuzzRequest), ("sanitise", fuzzSanitise), ("blob", fuzzBlob), ("header", fuzzHeader),
                                                    ("seen", fuzzSeen), ("session", fuzzSession), ("decide", fuzzDecide), ("interpreters", fuzzInterpreters)]
    var counts = [Int](repeating: 0, count: targets.count)
    let began = Date()
    while fuzzIter == 0 || Date().timeIntervalSince(began) < seconds {
        let r = Rng(s: fuzzSeed &+ UInt64(fuzzIter) &* 0xD1B5_4A32_D192_ED03)
        let t = fuzzIter % targets.count
        note(targets[t].0, Data())
        targets[t].1(r)
        counts[t] += 1
        fuzzIter += 1
    }
    print("PASS  fuzz: \(fuzzIter) cases in \(String(format: "%.1f", Date().timeIntervalSince(began))) s, seed \(fuzzSeed): " + zip(targets, counts).map { "\($0.0.0) \($0.1)" }.joined(separator: ", "))
    return 0
}
