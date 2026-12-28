import AppKit

// `inkan-test render DIR`: draws every layout to PNG, light and dark, without Touch ID
// and without showing a window, through the same PanelView the app uses.

struct Scenario {
    var name: String
    var model: PanelModel
    var error: ErrorState?
    var contrast = false
    var detailBlocks: [VerifiedBlock]? = nil
    var detailSelected: Int? = nil
}

private func caller(path: String = "/Users/me/.local/bin/ffsop", chain: [(String, Bool)] = [("Hammerspoon", false), ("shuhi", false), ("ffsop", false)],
                    hash: String = "3f9c1d6a0b7e45c2a8d90e3b6f12c4e5a7b8e21a", sig: Signature? = nil) -> Caller {
    Caller(pid: 1, start: 1, path: path, signature: sig ?? .valid(cdhash: hash, adHoc: true, team: nil),
           chain: chain.map { n, i in
               n == "claude" ? ChainLink(name: n, path: "/v/2.1.330", interpreter: false, session: "demo-app-21", place: "~/ws/app")
                   : ChainLink(name: n, path: n == "ffsop" ? path : n == "Hammerspoon" ? "/Applications/Hammerspoon.app/Contents/MacOS/Hammerspoon" : n == "Ghostty" ? "/Applications/Ghostty.app/Contents/MacOS/ghostty" : n == "zsh" ? path : "/x/" + n, interpreter: i)
           }, verified: true)
}

private func use(_ items: [Item], everything: Bool = false, forName: String? = "hitsu", command: [String] = [], verb: String = "read", reason: String? = nil) -> Use {
    Use(verb: verb, service: "1Password", items: items, everything: everything, forName: forName, command: command, reason: reason)
}

private func i(_ account: String, _ vault: String, _ item: String, _ field: String, _ verb: String? = nil) -> Item { Item(account: account, vault: vault, item: item, field: field, verb: verb) }

private let master = theHeader

func scenarios() -> [Scenario] {
    let my = "my.1password.com"
    func s(_ name: String, _ u: Use?, _ c: Caller, _ st: CallerStatus, h: Header = master, error: ErrorState? = nil, contrast: Bool = false) -> Scenario {
        Scenario(name: name, model: panelModel(headers: [h], use: u, caller: c, status: st), error: error, contrast: contrast)
    }
    let one = use([i(my, "Private", "hitsu-test", "password")])
    let seven = use([i(my, "Infra", "cloudflare-api", "token"), i(my, "Infra", "b2-backup", "keyID"), i(my, "Infra", "b2-backup", "applicationKey"),
                     i(my, "Infra", "authentik-admin", "password"), i(my, "Infra", "neon-prod", "connection-string"),
                     i(my, "Private", "github-pat", "token"), i(my, "Private", "npm-publish", "token")], forName: "claude", command: ["task", "deploy"])
    let rebuilt = caller(hash: "aaaa000000000000000000000000000000003b0c")
    var zsh = caller(path: "/bin/zsh", chain: [("Terminal", false), ("zsh", false)])
    zsh.runsScripts = true
    let unsigned = caller(sig: .invalid("not signed"))
    var unchecked = caller()
    unchecked.signature = .unchecked
    let long = String(repeating: "very-long-name-", count: 6)
    let longUse = use([i(String(repeating: "account", count: 12), clean(long + "vault"), clean(long), clean(String(repeating: "field-", count: 20))),
                       i(my, "Private", "x", "y")],
                      forName: clean(long), command: ["task", clean(long), clean(String(repeating: "arg ", count: 30))])
    let longCaller = caller(path: "/Users/someone-with-a-long-name/Developer/projects/a/very/deeply/nested/directory/structure/that/goes/on/and/on/ffsop-build-final-final2",
                            chain: [("Hammerspoon", false), ("python3.12", true), ("a-wrapper-script-with-an-extremely-long-name-indeed", false), ("ffsop", false)])
    var longHeader = master
    longHeader.label = clean("1Password, " + String(repeating: "long-account-name.", count: 6))
    let agent = caller(chain: [("Ghostty", false), ("zsh", true), ("claude", false), ("task", false), ("shuhi", false), ("ffsop", false)])
    let twelve = use((1...12).map { n in i(my, n <= 5 ? "Infra" : n <= 9 ? "Private" : "Shared", "item-\(n)", n % 2 == 0 ? "password" : "token") }, forName: "claude")
    var secretHeader = master
    secretHeader.cls = "secret"
    secretHeader.label = "Deploy signing key"
    let changed = CallerStatus.changed(lastApproved: "2026-11-21T10:00:00Z")

    return [
        s("01-narrow-one-for", one, caller(), known),
        s("02-narrow-one-no-for", use([i(my, "Private", "hitsu-test", "password")], forName: nil), caller(), known),
        s("03-narrow-three", use([i(my, "Private", "github", "token"), i(my, "Private", "npm", "token"), i(my, "Private", "pypi", "password")], forName: "claude"), caller(), known),
        s("04-narrow-two-vaults", use([i(my, "Private", "github", "token"), i(my, "Infra", "b2-backup", "keyID"), i(my, "Infra", "b2-backup", "applicationKey")], forName: "shuhi"), caller(), known),
        s("05-broad-seven", seven, agent, known),
        s("23-terminal", one, { var c = caller(chain: [("Ghostty", false), ("zsh", true), ("ffsop", false)])
            c.chain[1] = ChainLink(name: "zsh", path: "/bin/zsh", interpreter: true, place: "~/ws/inkan")
            c.chain.insert(ChainLink(name: "zsh", path: "/bin/zsh", interpreter: true, script: "try.sh"), at: 2)
            return c }(), known),
        s("24-agent-open", use([i(my, "Infra", "cloudflare-api", "token")], forName: "terraform"), agent, known),
        s("22-agent", use([i(my, "Infra", "cloudflare-api", "token")], forName: "terraform"), agent, known),
        s("06-broad-two-accounts", use([i(my, "Private", "github", "token"), i("work.1password.com", "Team", "deploy", "key")], forName: "claude"), caller(), known),
        s("07-broad-twelve", twelve, caller(), known),
        s("08-full-new-program", one, caller(), .new),
        s("09-full-changed", one, rebuilt, changed),
        s("10-full-script", one, zsh, .script),
        s("11-full-not-signed", one, unsigned, .unsigned("not signed")),
        s("12-full-not-checked", one, unchecked, .unverified),
        s("13-full-asks-everything", use([], everything: true), caller(), known),
        s("14-full-no-stated-use", nil, caller(), known),
        s("15-full-secret-class", one, caller(), .new, h: secretHeader),
        s("16-full-two-flags", nil, caller(), .new),
        s("17-long-strings-full", longUse, longCaller, changed, h: longHeader),
        s("18-long-strings-narrow", longUse, longCaller, known),
        s("19-error-key-invalid", one, caller(), known, error: errorState(.keyInvalid("x"), sealedBy: "ffsop")),
        s("20-narrow-increase-contrast", one, caller(), known, contrast: true),
        s("21-full-increase-contrast", one, caller(), .new, contrast: true),
        // Writes, as ffsop sends them: a put names the field, the rest say what they do; a move names both vaults.
        s("25-create", use([i(my, "Private", "hitsu-new", "set password")], forName: "ffsop", verb: "create"), caller(), known),
        s("26-edit-put", use([i(my, "Private", "hitsu-test", "set password")], forName: "ffsop", verb: "write"), caller(), known),
        s("27-edit-rename", use([i(my, "Private", "hitsu-test", "rename to hitsu-prod")], forName: "ffsop", verb: "write"), caller(), known),
        s("28-delete", use([i(my, "Private", "hitsu-test", "delete the item")], forName: "ffsop", verb: "delete"), caller(), known),
        s("29-move", use([i(my, "Private", "hitsu-test", "move to Infra"), i(my, "Infra", "hitsu-test", "move here from Private")], forName: "ffsop", verb: "move"), caller(), known),
        s("30-edit-new-program", use([i(my, "Private", "hitsu-test", "set password")], forName: "ffsop", verb: "write"), caller(), .new),
        s("31-edit-seven", use(seven.items, forName: "ffsop", verb: "write"), agent, known),
        s("32-delete-field-increase-contrast", use([i(my, "Private", "hitsu-test", "delete password")], forName: "ffsop", verb: "delete"), caller(), known, contrast: true),
        s("33-sign", use([i(my, "Infra", "release-key", "")], forName: "cosign", verb: "sign"), caller(), known),
        // The agent's reason: its word, in a bar across the top.
        s("34-read-reason", use([i(my, "Infra", "cloudflare-api", "token")], forName: "terraform", reason: "terraform plan for the staging DNS change"), agent, known),
        s("35-create-reason", use([i(my, "Private", "ci-deploy-token", "set token")], forName: "ffsop", verb: "create", reason: "store the new CI deploy token from GitHub so the release job can use it"), agent, known),
        s("36-reason-at-cap", use([i(my, "Infra", "neon-prod", "connection-string")], forName: "psql", reason: "run the\n migration   that adds the audit table to production, after the dry run on staging passed; then check row counts against the backup and report back to the user before anything else"), agent, known),
        s("37-reason-no-agent", use([i(my, "Private", "hitsu-test", "password")], reason: "check the new key before the release"), caller(), known),
        s("38-reason-tall-tree", use([i(my, "Infra", "cloudflare-api", "token")], forName: "terraform", reason: "terraform plan for the staging DNS change"), agent, known),
        // A batch, as ffsop sends a shuhi transaction: one write, each item its own kind. A move is two rows.
        s("40-batch-mixed-one-vault", use([i(my, "Private", "ci-deploy-token", "set token", "create"), i(my, "Private", "release-signing", "set password", "create"),
                                           i(my, "Private", "hitsu-test", "set password", "write"), i(my, "Private", "npm-publish-old", "delete the item", "delete"),
                                           i(my, "Private", "staging-db", "move to Infra", "move"), i(my, "Infra", "staging-db", "move here from Private", "move")],
                                          forName: "ffsop", verb: "write"), caller(), known),
        s("41-batch-mixed-two-vaults", use([i(my, "Infra", "ci-deploy-token", "set token", "create"), i(my, "Private", "release-signing", "set password", "create"),
                                            i(my, "Infra", "cloudflare-api", "set token", "write"), i(my, "Private", "npm-publish-old", "delete the item", "delete"),
                                            i(my, "Private", "staging-db", "move to Infra", "move"), i(my, "Infra", "staging-db", "move here from Private", "move")],
                                           forName: "ffsop", verb: "write"), caller(), known),
        s("42-batch-three-deletes", use([i(my, "Private", "npm-publish-old", "delete the item", "delete"), i(my, "Private", "pypi-2024", "delete the item", "delete"),
                                         i(my, "Private", "hitsu-test", "delete password", "delete")], forName: "ffsop", verb: "write"), caller(), known),
        s("39-reason-short-tree", use([i(my, "Private", "hitsu-test", "password")], forName: nil, reason: "rotate the test key"), caller(chain: [("Ghostty", false), ("ffsop", false)]), known),
        // Item detail companion window: kit-lint exemption with Monokai syntax highlighting & disk verification.
        {
            let kitCaller = Caller(pid: 1, start: 1, path: "/usr/bin/python3.13", signature: .valid(cdhash: "3f9c1d6a0b7e45c2a8d90e3b6f12c4e5a7b8e21a", adHoc: true, team: nil),
                                   chain: [ChainLink(name: "agy", path: "/Applications/Antigravity.app/Contents/MacOS/agy", interpreter: false, session: "agy", place: "~/ws/infra"),
                                           ChainLink(name: "python3.13", path: "/usr/bin/python3.13", interpreter: true, script: "kit-lint")], verified: true)
            let stub: [DetailBlock] = [.prose(title: nil, text: "placeholder")]
            let kitUse = Use(verb: "sign", service: "kit-lint", items: [
                Item(account: "", vault: "svc.backup", item: "svc.backup/kit.yaml", field: "core.unmigrated-kit (exp 2027-03-15)", detail: stub),
                Item(account: "", vault: "svc.openbao", item: "svc.openbao/kit.yaml", field: "core.unmigrated-kit (exp 2027-03-15)", detail: stub),
                Item(account: "", vault: "svc.openbao", item: "svc.openbao/roles/bao-agent/tasks/main.yaml", field: "core.fn-role-kit-root (exp 2027-03-15)", detail: stub),
            ], everything: false, forName: "kit-lint approve", command: [], reason: "Sign 3 kit-lint exemptions for moving shellspec bin tests into unmigrated svc.backup and svc.openbao")
            let verified: [VerifiedBlock] = [
                VerifiedBlock(title: "Exemption", trust: .caller, strippedHidden: false, content: .kv([
                    KVEntry(key: "Rule", value: "core.unmigrated-kit"),
                    KVEntry(key: "Expires", value: "2027-03-15"),
                    KVEntry(key: "Reason", value: "Temporary exemption prior to svc.backup migration")
                ])),
                VerifiedBlock(title: "File Context", trust: .verified("Verified on disk (SHA-256)"), strippedHidden: false,
                              content: .file(canonicalPath: "~/ws/infra/svc.backup/kit.yaml", lines: [
                                  VerifiedFileLine(number: 11, text: "service:", highlighted: false),
                                  VerifiedFileLine(number: 12, text: "  name: \"svc.backup\"", highlighted: false),
                                  VerifiedFileLine(number: 13, text: "  # kit-lint:allow core.unmigrated-kit exp=2027-03-15", highlighted: true),
                                  VerifiedFileLine(number: 14, text: "  legacy: true", highlighted: false),
                                  VerifiedFileLine(number: 15, text: "  retries: 3", highlighted: false)
                              ])),
                VerifiedBlock(title: "Change", trust: .verified("Matches disk (after)"), strippedHidden: false,
                              content: .diff(canonicalPath: "~/ws/infra/svc.backup/kit.yaml", lines: [
                                  VerifiedDiffLine(kind: .hunkHeader, text: "@@ -11,4 +11,5 @@"),
                                  VerifiedDiffLine(kind: .context, text: "   name: \"svc.backup\""),
                                  VerifiedDiffLine(kind: .add, text: "+  # kit-lint:allow core.unmigrated-kit exp=2027-03-15"),
                                  VerifiedDiffLine(kind: .remove, text: "-  legacy: false"),
                                  VerifiedDiffLine(kind: .add, text: "+  legacy: true")
                              ]))
            ]
            return Scenario(name: "43-detail-kit-lint", model: panelModel(headers: [master], use: kitUse, caller: kitCaller, status: .script),
                            detailBlocks: verified, detailSelected: 0)
        }(),
        {
            let stub: [DetailBlock] = [.prose(title: nil, text: "placeholder")]
            let u = use([Item(account: my, vault: "Infra", item: "kit.yaml", field: "core.unmigrated-kit", detail: stub)], forName: "kit-lint", verb: "sign")
            let mismatch: [VerifiedBlock] = [
                VerifiedBlock(title: "File Context", trust: .mismatch("SHA-256 mismatch"), strippedHidden: true,
                              content: .file(canonicalPath: "~/ws/infra/svc.backup/kit.yaml", lines: [
                                  VerifiedFileLine(number: 12, text: "  name: \"svc.backup\"", highlighted: false),
                                  VerifiedFileLine(number: 13, text: "  legacy: true # unexpected edit", highlighted: true)
                              ]))
            ]
            return Scenario(name: "44-detail-mismatch-contrast", model: panelModel(headers: [master], use: u, caller: caller(), status: known),
                            contrast: true, detailBlocks: mismatch, detailSelected: 0)
        }(),
    ]
}

private final class Glyph: FillView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        border = Palette.secondary
        borderWidth = 2
        radius = frame.width / 2
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var fittingSize: NSSize { NSSize(width: 64, height: 64) }
}

func renderPNG(_ s: Scenario, dark: Bool) -> Data {
    Palette.increaseContrastOverride = s.contrast
    let panel = PanelView(model: s.model, authView: Glyph(frame: NSRect(x: 0, y: 0, width: 64, height: 64)), target: nil, cancel: nil, error: s.error, treeOpen: s.name.hasPrefix("24-") || s.name.hasPrefix("38-"))
    if s.name.hasPrefix("02-") { panel.countdown = 0.4 }
    if s.name.hasPrefix("08-") { panel.arming = 1.1 }
    if let sel = s.detailSelected { panel.selectedIndex = sel }
    let margin: CGFloat = 24
    let extraW: CGFloat = s.detailBlocks != nil ? detailGap + detailWidth : 0
    let wrap = FillView(frame: NSRect(x: 0, y: 0, width: panel.frame.width + extraW + 2 * margin, height: panel.frame.height + 2 * margin))
    wrap.fill = NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.45, alpha: 1) : NSColor(white: 0.75, alpha: 1) }
    panel.frame.origin = NSPoint(x: margin, y: margin)
    wrap.addSubview(panel)
    if let blocks = s.detailBlocks, let sel = s.detailSelected, panel.flatItems.indices.contains(sel) {
        let header = DetailHeaderState(itemTitle: panel.flatItems[sel].item, index: sel, total: panel.flatItems.count, hasDetail: true)
        let dv = DetailView(header: header, blocks: blocks, width: detailWidth, height: max(360, panel.frame.height), onPrev: {}, onNext: {}, onClose: {})
        dv.frame.origin = NSPoint(x: panel.frame.maxX + detailGap, y: margin)
        wrap.addSubview(dv)
    }
    wrap.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    wrap.layoutSubtreeIfNeeded()
    let scale = 2
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(wrap.frame.width) * scale, pixelsHigh: Int(wrap.frame.height) * scale, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = wrap.frame.size
    wrap.cacheDisplay(in: wrap.bounds, to: rep)
    return rep.representation(using: .png, properties: [:])!
}

func renderAll(to dir: String) -> Int32 {
    _ = NSApplication.shared
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for stale in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where stale.hasSuffix(".png") {
        try? FileManager.default.removeItem(atPath: dir + "/" + stale)
    }
    for (name, config, recording) in [("settings", Config(shortcut: Shortcut(keyCode: 40, flags: [.control, .option, .command], chars: "k")), false),
                                      ("settings-recording", Config(focus: .hidden), true), ("settings-none", Config(), false)] {
        for dark in [false, true] {
            let v = SettingsView(config: config)
            v.keyField.recording = recording
            let path = "\(dir)/\(name)-\(dark ? "dark" : "light").png"
            do { try snapshot(v, dark: dark).write(to: URL(fileURLWithPath: path)) } catch { print("cannot write \(path)"); return 1 }
        }
    }
    for s in scenarios() {
        for dark in [false, true] {
            let path = "\(dir)/\(s.name)-\(dark ? "dark" : "light").png"
            do { try renderPNG(s, dark: dark).write(to: URL(fileURLWithPath: path)) } catch { print("cannot write \(path)"); return 1 }
        }
    }
    return 0
}

/// A view as the window would draw it, on the window's own background.
func snapshot(_ v: NSView, dark: Bool) -> Data {
    let wrap = FillView(frame: v.frame)
    wrap.fill = .windowBackgroundColor
    wrap.addSubview(v)
    let w = NSWindow(contentRect: wrap.frame, styleMask: [.titled], backing: .buffered, defer: false)   // a radio draws its state only in a window
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.contentView = wrap
    wrap.layoutSubtreeIfNeeded()
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(wrap.frame.width) * 2, pixelsHigh: Int(wrap.frame.height) * 2, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = wrap.frame.size
    wrap.cacheDisplay(in: wrap.bounds, to: rep)
    return rep.representation(using: .png, properties: [:])!
}
