import AppKit
import CryptoKit
import Foundation

func registerDetailTests() {
    test("cleanMultiline preserves newlines, expands tabs, and flags hidden/bidi chars") {
        let a = cleanMultiline("line1\r\n\tindented\rline3")
        check(a.text == "line1\n    indented\nline3", "normalises CRLF/CR and tabs")
        check(!a.strippedHidden, "no hidden chars stripped")

        let b = cleanMultiline("ok \u{202E}hidden\u{200B}text")
        check(b.text == "ok hiddentext", "strips bidi and zero-width")
        check(b.strippedHidden, "flags strippedHidden")

        let c = cleanMultiline("a\u{0301}\u{0302}\u{0303}")
        check(c.text == "a\u{0301}\u{0302}", "caps combining marks at 2")
        check(c.strippedHidden, "flags excess combining mark")

        let d = cleanMultiline("abcdef", maxChars: 4)
        check(d.text == "abc…", "truncates at maxChars")
    }

    test("parseRequest parses all four detail block types and preserves raw diff text") {
        let sha = String(repeating: "a", count: 64)
        let rawDiff = "@@ -1,1 +1,1 @@\n-\told\u{202E}\n+\tnew\n"
        let obj: [String: Any] = [
            "v": 1,
            "blob": Data([1, 2, 3]).base64EncodedString(),
            "use": [
                "verb": "sign",
                "service": "kit-lint",
                "items": [[
                    "vault": "svc.backup",
                    "item": "svc.backup/kit.yaml",
                    "field": "core.unmigrated-kit",
                    "detail": [
                        ["type": "kv", "title": "Exemption", "entries": [["key": "Rule", "value": "core.unmigrated-kit"]]],
                        ["type": "prose", "text": "Needed prior to migration."],
                        ["type": "file", "path": "/tmp/kit.yaml", "start_line": 10, "end_line": 20, "highlight": [13], "sha256": sha],
                        ["type": "diff", "path": "/tmp/kit.yaml", "anchor": "after", "sha256": sha, "text": rawDiff]
                    ]
                ]]
            ]
        ]
        let req = try parseRequest(try JSONSerialization.data(withJSONObject: obj))
        let blocks = req.use?.items.first?.detail
        check(blocks?.count == 4, "4 detail blocks parsed")
        if case .diff(_, let text, let path, let anchor, let gotSha)? = blocks?.last {
            check(text == rawDiff, "diff.text stored raw without sanitising tabs/bidi")
            check(path == "/tmp/kit.yaml" && anchor == .after && gotSha == sha, "diff anchor fields preserved")
        } else {
            check(false, "expected diff block")
        }
    }

    test("parseRequest rejects invalid detail payloads") {
        func reqWith(_ detail: Any) -> Data {
            let obj: [String: Any] = [
                "v": 1, "blob": Data([1]).base64EncodedString(),
                "use": ["verb": "sign", "items": [["vault": "v", "item": "i", "detail": detail]]]
            ]
            return try! JSONSerialization.data(withJSONObject: obj)
        }
        check(fails("bad_request") { try parseRequest(reqWith([])) }, "empty detail array")
        check(fails("bad_request") { try parseRequest(reqWith([["type": "unknown"]])) }, "unknown block type")
        check(fails("bad_request") { try parseRequest(reqWith([["type": "prose", "text": "ok", "extra": 1]])) }, "unknown field in block")
        check(fails("bad_request") { try parseRequest(reqWith([["type": "file", "path": "relative.yaml", "start_line": 1, "end_line": 2]])) }, "relative file path")
        check(fails("bad_request") { try parseRequest(reqWith([["type": "file", "path": "/a.yaml", "start_line": 5, "end_line": 4]])) }, "end_line < start_line")
        check(fails("bad_request") { try parseRequest(reqWith([["type": "file", "path": "/a.yaml", "start_line": 1, "end_line": 202]])) }, "span > 200")
        check(fails("bad_request") { try parseRequest(reqWith([["type": "file", "path": "/a.yaml", "start_line": 1, "end_line": 2, "sha256": "nothex"]])) }, "bad sha256")
        check(fails("bad_request") { try parseRequest(reqWith([["type": "diff", "text": "x", "path": "/a.yaml"]])) }, "diff path without anchor")
        check(fails("bad_request") { try parseRequest(reqWith([["type": "diff", "text": "x", "anchor": "after"]])) }, "diff anchor without path")
        check(fails("bad_request") { try parseRequest(reqWith([["type": "diff", "text": "x", "sha256": String(repeating: "a", count: 64)]])) }, "diff sha256 without path")
    }

    test("Decide.groups does not merge items that carry detail") {
        let b1: [DetailBlock] = [.prose(title: nil, text: "Exemption 1")]
        let b2: [DetailBlock] = [.prose(title: nil, text: "Exemption 2")]
        let u = Use(verb: "sign", service: "kit-lint", items: [
            Item(account: "", vault: "svc.backup", item: "kit.yaml", field: "rule-a", detail: b1),
            Item(account: "", vault: "svc.backup", item: "kit.yaml", field: "rule-b", detail: b2)
        ], everything: false, forName: "kit-lint", command: [])
        let gs = groups(u)
        check(gs.count == 1 && gs[0].rows.count == 2, "two separate rows for same file with detail")
        check(gs[0].rows[0].detail == b1 && gs[0].rows[1].detail == b2, "each row keeps its own detail")
    }

    test("DetailVerify: file slice, symlink canonical path, SHA-256 match and mismatch") {
        let dir = tempDir()
        let realFile = dir.appendingPathComponent("kit.yaml")
        let content = "name: svc.backup\n# kit-lint:allow core.unmigrated-kit\nlegacy: true\n"
        try content.write(to: realFile, atomically: true, encoding: .utf8)
        let link = dir.appendingPathComponent("link.yaml")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: realFile)
        let sha = SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()

        let ok = verifyBlock(.file(title: "Context", path: link.path, startLine: 1, endLine: 3, highlight: [2], sha256: sha))
        check(ok.trust == .verified("Verified on disk (SHA-256)"), "verified with sha256")
        if case .file(let shownPath, let lines) = ok.content {
            check(shownPath?.hasSuffix("/kit.yaml") == true, "symlink resolved to canonical path")
            check(lines.count == 3 && lines[1].highlighted && !lines[0].highlighted, "3 lines with line 2 highlighted")
        } else { check(false, "expected file content") }

        let badSha = String(repeating: "0", count: 64)
        let mismatch = verifyBlock(.file(title: "Context", path: realFile.path, startLine: 1, endLine: 2, highlight: [], sha256: badSha))
        check(mismatch.trust == .mismatch("SHA-256 mismatch"), "sha256 mismatch flagged")
        if case .file(_, let lines) = mismatch.content {
            check(lines.count == 2, "disk lines still shown on sha256 mismatch")
        } else { check(false, "expected file lines even on sha256 mismatch") }
    }

    test("DetailVerify: rejects FIFO, binary, oversized, and out-of-range files") {
        let dir = tempDir()
        let fifo = dir.appendingPathComponent("pipe").path
        check(mkfifo(fifo, 0o600) == 0, "created fifo")
        check(readLocalFile(path: fifo) == .failure(.notRegularFile), "rejects FIFO without blocking")

        let bin = dir.appendingPathComponent("bin.dat")
        try Data([0x41, 0x00, 0x42]).write(to: bin)
        check(readLocalFile(path: bin.path) == .failure(.binaryOrInvalidUTF8), "rejects binary NUL file")

        let big = dir.appendingPathComponent("big.txt")
        try Data(repeating: 0x41, count: 64).write(to: big)
        check(readLocalFile(path: big.path, maxBytes: 32) == .failure(.tooLarge), "rejects oversized file")

        let small = dir.appendingPathComponent("small.yaml")
        try "a: 1\n".write(to: small, atomically: true, encoding: .utf8)
        let oob = verifyBlock(.file(title: nil, path: small.path, startLine: 5, endLine: 10, highlight: [], sha256: nil))
        if case .mismatch(let why) = oob.trust { check(why.contains("past end of file"), "out-of-range reported") } else { check(false, "expected mismatch") }
    }

    test("DetailVerify: anchored diff before/after, raw tabs, Trojan Source bidi, and smuggled lines") {
        let dir = tempDir()
        let f = dir.appendingPathComponent("Makefile")
        try "all:\n\techo hi\n".write(to: f, atomically: true, encoding: .utf8)

        let afterOk = "--- a/Makefile\n+++ b/Makefile\n@@ -1,2 +1,2 @@\n all:\n-\techo old\n+\techo hi\n"
        let vAfter = verifyBlock(.diff(title: nil, text: afterOk, path: f.path, anchor: .after, sha256: nil))
        check(vAfter.trust == .verified("Matches disk (after)"), "anchored after with real tab matches disk")

        let beforeDiff = "@@ -1,2 +1,2 @@\n all:\n-\techo hi\n+\techo new\n"
        let vBefore = verifyBlock(.diff(title: nil, text: beforeDiff, path: f.path, anchor: .before, sha256: nil))
        check(vBefore.trust == .verified("Matches disk (before)"), "anchored before matches disk")

        // Trojan Source bidi mismatch must fail raw verification rather than matching after sanitisation
        let bidiDiff = "@@ -1,2 +1,2 @@\n all:\n-\techo old\n+\techo hi\u{202E}\n"
        let vBidi = verifyBlock(.diff(title: nil, text: bidiDiff, path: f.path, anchor: .after, sha256: nil))
        if case .mismatch = vBidi.trust { check(true, "bidi mismatch caught") } else { check(false, "bidi discrepancy must fail verification") }
        check(vBidi.strippedHidden, "bidi char also flagged as strippedHidden")

        // Smuggled line outside hunk must fail verification
        let smuggled = "@@ -1,2 +1,2 @@\n all:\n-\techo old\n+\techo hi\n+smuggled fake line\n"
        let vSmuggled = verifyBlock(.diff(title: nil, text: smuggled, path: f.path, anchor: .after, sha256: nil))
        if case .mismatch(let why) = vSmuggled.trust { check(why.contains("Malformed"), "smuggled line rejected") } else { check(false, "smuggled line must fail") }

        // Empty-file creation hunk
        let empty = dir.appendingPathComponent("new.yaml")
        try "".write(to: empty, atomically: true, encoding: .utf8)
        let createDiff = "@@ -0,0 +1,1 @@\n+hello: world\n"
        let vCreate = verifyBlock(.diff(title: nil, text: createDiff, path: empty.path, anchor: .before, sha256: nil))
        check(vCreate.trust == .verified("Matches disk (before)"), "empty-file creation hunk matches empty file")
    }

    test("Syntax: language inference and Monokai token colouring") {
        check(SyntaxLanguage.from(path: "/a/kit.yaml") == .yaml, "yaml")
        check(SyntaxLanguage.from(path: "/a/tasks/main.yml") == .yaml, "yml")
        check(SyntaxLanguage.from(path: "/a/app.py") == .python, "python")
        check(SyntaxLanguage.from(path: "/a/main.swift") == .swift, "swift")
        check(SyntaxLanguage.from(path: "/a/Makefile") == .shell, "Makefile")
        check(SyntaxLanguage.from(path: "/a/unknown.xyz") == .plain, "plain")

        let a = highlightLine("legacy: true # kit-lint:allow", language: .yaml, font: mono(12.5))
        check(a.string == "legacy: true # kit-lint:allow", "preserves exact text")
        let keyColor = a.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let boolColor = a.attribute(.foregroundColor, at: 8, effectiveRange: nil) as? NSColor
        let commentColor = a.attribute(.foregroundColor, at: 15, effectiveRange: nil) as? NSColor
        check(keyColor == Palette.synKey, "yaml key coloured")
        check(boolColor == Palette.synNumber, "yaml boolean coloured")
        check(commentColor == Palette.synComment, "yaml comment coloured")
    }

    test("DetailPanel: docking geometry fits right, flips left, or shifts on narrow screens") {
        let vis = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let centerMain = NSRect(x: 100, y: 300, width: 790, height: 420)
        let (m1, d1) = dockFrames(main: centerMain, detailSize: NSSize(width: 520, height: 420), visible: vis)
        check(m1 == centerMain && d1.minX == centerMain.maxX + detailGap && d1.maxX <= vis.maxX, "docks right when room exists")

        let rightMain = NSRect(x: 620, y: 300, width: 790, height: 420)
        let (m2, d2) = dockFrames(main: rightMain, detailSize: NSSize(width: 520, height: 420), visible: vis)
        check(m2 == rightMain && d2.maxX == rightMain.minX - detailGap && d2.minX >= vis.minX, "flips left near right edge")

        let narrow = NSRect(x: 0, y: 0, width: 1200, height: 900)
        let midMain = NSRect(x: 205, y: 300, width: 790, height: 420)
        let (m3, d3) = dockFrames(main: midMain, detailSize: NSSize(width: 520, height: 420), visible: narrow)
        check(m3.minX >= narrow.minX && d3.maxX <= narrow.maxX && d3.minX == m3.maxX + detailGap, "shifts both to fit narrow display")
    }

    test("DetailView renders all block types, keeps core PanelView 790 pt, and LogEntry omits detail") {
        let blocks: [VerifiedBlock] = [
            VerifiedBlock(title: "Exemption", trust: .caller, strippedHidden: false,
                          content: .kv([KVEntry(key: "Rule", value: "core.unmigrated-kit"), KVEntry(key: "Expires", value: "2027-03-15")])),
            VerifiedBlock(title: "Notes", trust: .caller, strippedHidden: false, content: .prose("Temporary exemption.")),
            VerifiedBlock(title: "File", trust: .verified("Verified on disk"), strippedHidden: false,
                          content: .file(canonicalPath: "~/ws/infra/svc.backup/kit.yaml", lines: [
                              VerifiedFileLine(number: 12, text: "name: svc.backup", highlighted: false),
                              VerifiedFileLine(number: 13, text: "# kit-lint:allow core.unmigrated-kit", highlighted: true)
                          ])),
            VerifiedBlock(title: "Diff", trust: .verified("Matches disk (after)"), strippedHidden: false,
                          content: .diff(canonicalPath: "~/ws/infra/svc.backup/kit.yaml", lines: [
                              VerifiedDiffLine(kind: .hunkHeader, text: "@@ -12,1 +12,2 @@"),
                              VerifiedDiffLine(kind: .context, text: " name: svc.backup"),
                              VerifiedDiffLine(kind: .add, text: "+# kit-lint:allow core.unmigrated-kit")
                          ]))
        ]
        let dv = DetailView(header: DetailHeaderState(itemTitle: "svc.backup/kit.yaml", index: 0, total: 3, hasDetail: true),
                            blocks: blocks, onPrev: {}, onNext: {}, onClose: {})
        check(dv.frame.width == detailWidth, "detail view is 520 pt wide")

        let u = Use(verb: "sign", service: "kit-lint", items: [
            Item(account: "", vault: "svc.backup", item: "svc.backup/kit.yaml", field: "core.unmigrated-kit",
                 detail: [.prose(title: nil, text: "SENSITIVE-DETAIL-SHOULD-NOT-LOG")])
        ], everything: false, forName: "kit-lint", command: [])
        let model = panelModel(headers: [theHeader], use: u, caller: fakeCaller(), status: known)
        let pv = PanelView(model: model, authView: NSView(), target: nil, cancel: nil)
        check(pv.frame.width == panelWidth, "core panel stays strictly 790 pt")
        check(pv.flatItems.count == 1 && pv.flatItems[0].detail != nil, "flatItems exposes detail row")

        let log = entry(model, verb: "sign", outcome: "approved")
        let encoded = String(data: try JSONEncoder().encode(log), encoding: .utf8) ?? ""
        check(!encoded.contains("SENSITIVE-DETAIL-SHOULD-NOT-LOG"), "detail payload never written to LogEntry")
    }
}
