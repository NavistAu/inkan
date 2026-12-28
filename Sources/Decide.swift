import Foundation

// What the window says, as data: what is asking (the process tree, naming the agent), what
// it asks for, and where that is. Nothing else. Nothing here draws, so it is all tested.

enum Level: String { case narrow, broad, full }

struct Flag: Equatable {
    var word: String     // beside what it is about, in the tree or over the list
    var level: Level
}

struct TreeRow: Equatable {
    var name: String
    var path: String          // for an app's icon; "" if none
    var session: String?      // an agent's session, or the script a shell runs
    var place: String?
    var tag: String?          // what is wrong with this program
    var strong = false        // the agent, or the program the secrets are for
    var important = false     // always shown; the rest fold away
    var detail: String?       // path, signature and hash, for a flagged program
}

struct ItemRow: Equatable {
    var item: String
    var field: String
    var kind: String? = nil   // its own kind of write in a mixed batch; nil is the request's verb
    var detail: [DetailBlock]? = nil
}

struct Group: Equatable {
    var service: String       // "1Password"
    var account: String       // only when there are several
    var vault: String
    var place: String { [service, account, vault].filter { !$0.isEmpty }.joined(separator: " › ") }
    var rows: [ItemRow]
}

struct PanelModel {
    var level: Level
    var tree: [TreeRow]
    var heading: String?      // "7 secrets", when there are many
    var groups: [Group]       // one row "Everything" when the use is everything or not stated
    var everything: Bool
    var verb: String          // one of `verbs`; anything but "read" is said over the items, and "write" most
    var spoken: String
    var reason: String? = nil   // the agent's word, cleaned and cut; not Inkan's
    var speaker = 0             // the tree row the reason is from: the agent, or the program it is for, or the caller
    var writes: Bool { !["read", "sign", "decrypt"].contains(verb) }   // create, write (an edit), delete, move
    func kind(_ r: ItemRow) -> String { r.kind ?? verb }
    /// The kinds the rows are, in the order of `verbs`: one, unless a batch of writes mixes them.
    var kinds: [String] { let ks = Set(groups.flatMap { $0.rows.map(kind) }); return verbs.filter(ks.contains) }
}

let broadThreshold = 5

func shortDate(_ iso: String) -> String {
    guard let d = ISO8601DateFormatter().date(from: iso) else { return "" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateFormat = "d MMM"
    return f.string(from: d)
}

func accounts(_ use: Use) -> [String] {
    var seen: [String] = []
    for i in use.items where !seen.contains(i.account) { seen.append(i.account) }
    return seen
}

/// The flag on the calling program itself, if it has not been approved before, unchanged.
func callerFlag(_ status: CallerStatus) -> Flag? {
    switch status {
    case .known: return nil
    case .new: return Flag(word: "new", level: .full)
    case .changed(let last): return Flag(word: "changed " + shortDate(last), level: .full)
    case .script: return Flag(word: "script", level: .full)
    case .injectable: return Flag(word: "unprotected", level: .full)
    case .unsigned: return Flag(word: "unsigned", level: .full)
    case .unverified: return Flag(word: "unknown", level: .full)
    }
}

/// The count is of the items named or the blobs released, whichever is more: the items are the caller's word.
func decide(use: Use?, status: CallerStatus, blobs: Int = 1) -> (Level, [Flag]) {
    var flags = [callerFlag(status)].compactMap { $0 }
    guard let use, !use.items.isEmpty, !use.everything else {
        return (.full, flags + [Flag(word: "everything", level: .full)])
    }
    let full = !flags.isEmpty, count = max(use.items.count, blobs)
    if count > broadThreshold { flags.append(Flag(word: "\(count) secrets", level: .broad)) }
    if accounts(use).count > 1 { flags.append(Flag(word: "\(accounts(use).count) accounts", level: .broad)) }
    return (full ? .full : flags.isEmpty ? .narrow : .broad, flags)
}

func groups(_ use: Use) -> [Group] {
    let manyAccounts = accounts(use).count > 1
    var out: [Group] = []
    for i in use.items {
        let g = Group(service: use.service ?? "", account: manyAccounts ? i.account : "", vault: i.vault, rows: [])
        let row = ItemRow(item: i.item, field: i.field, kind: i.verb == use.verb ? nil : i.verb, detail: i.detail)
        guard let ix = out.firstIndex(where: { $0.place == g.place }) else { out.append(g); out[out.count - 1].rows = [row]; continue }
        // An item's fields go on its one row, except items with detail stay distinct so each can be inspected cleanly.
        if row.detail == nil,
           let k = out[ix].rows.firstIndex(where: { $0.detail == nil && $0.item == row.item && $0.kind == row.kind && !$0.field.isEmpty && !row.field.isEmpty }) {
            out[ix].rows[k].field += ", " + row.field
        } else {
            out[ix].rows.append(row)
        }
    }
    return out
}

/// For secrets sealed with the vault they belong to, the use must say exactly those vaults:
/// what the window shows is then what is released, not the caller's word.
func bind(_ use: Use?, to headers: [Header]) throws -> Use? {
    let placed = headers.filter { $0.vault != nil }
    if placed.isEmpty {
        guard headers.count == 1 else { throw Fail.badRequest("several blobs must each be sealed with a vault") }
        return use
    }
    guard placed.count == headers.count, Set(placed.map(\.service)).count == 1 else { throw Fail.badRequest("blobs of different kinds") }
    guard var use, !use.items.isEmpty, !use.everything else { return use }
    func key(_ a: String, _ v: String) -> [String] { [clean(a), clean(v)] }
    guard Set(use.items.map { key($0.account, $0.vault) }) == Set(placed.map { key($0.account!, $0.vault!) }) else {
        throw Fail.badRequest("the items are not in the vaults of the blobs")
    }
    use.service = clean(placed[0].service!)
    return use
}

func displayPath(_ p: String) -> String {
    let home = NSHomeDirectory()
    return p == home ? "~" : p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
}

/// An app's own name, "Ghostty" rather than its executable "ghostty".
func programName(_ l: ChainLink) -> String {
    guard l.session == nil, let r = l.path.range(of: ".app/Contents/MacOS/") else { return l.name }
    return clean((String(l.path[..<r.lowerBound]) as NSString).lastPathComponent)
}

func tree(_ caller: Caller, flag: Flag?, forName: String?) -> [TreeRow] {
    var rows: [TreeRow] = []
    for l in caller.chain {
        let row = TreeRow(name: programName(l), path: l.path, session: l.session ?? l.script, place: l.place, tag: nil, strong: l.session != nil)
        // A program's helper of the same name, or a script's own subshell, adds nothing.
        if !(l.session != nil && row.strong), let p = rows.last, p.name == row.name, p.session == row.session, row.place == nil { continue }
        rows.append(row)
    }
    if caller.chain.last?.path != caller.path || rows.isEmpty {   // the chain could not be read
        rows.append(TreeRow(name: caller.name, path: caller.path ?? "", tag: nil)) }
    if let flag {
        rows[rows.count - 1].tag = flag.word
        var d = [caller.path.map(displayPath) ?? "path not known"]
        if case .valid(let h, let adHoc, let team) = caller.signature { d += [adHoc ? "ad hoc" : (team.map { "team \($0)" } ?? "signed"), h.count > 9 ? "\(h.prefix(4))…\(h.suffix(4))" : h] }
        rows[rows.count - 1].detail = d.joined(separator: " · ")
    }
    if let f = forName {
        if let ix = rows.firstIndex(where: { $0.name.lowercased() == f.lowercased() }) { rows[ix].strong = true }
        else { rows.append(TreeRow(name: f, path: "", place: "claimed", tag: nil, strong: true)) }
    }
    // Shown: the agent, the program it is for (or the caller), anything flagged, and with no agent the app it began in.
    let agent = rows.contains { $0.session != nil && $0.strong }
    for i in rows.indices { rows[i].important = rows[i].strong || rows[i].tag != nil || i == rows.count - 1 || (i == 0 && !agent) }
    return rows
}

func panelModel(headers: [Header], use: Use?, caller: Caller, status: CallerStatus) -> PanelModel {
    let (level, flags) = decide(use: use, status: status, blobs: headers.count)
    let rows = tree(caller, flag: callerFlag(status), forName: use?.forName)
    let everything = flags.contains { $0.word == "everything" }
    let gs = everything ? headers.map { Group(service: clean($0.service ?? $0.label), account: Set(headers.map(\.account)).count > 1 ? clean($0.account ?? "") : "", vault: clean($0.vault ?? ""), rows: [ItemRow(item: "Everything", field: "")]) } : groups(use!)
    let heading = flags.filter { $0.level == .broad }.map(\.word).joined(separator: ", ")
    func words(_ parts: [String?]) -> String { parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ") }
    let who: [String] = rows.map { words([$0.name, $0.session, $0.place, $0.tag]) }
    func what(_ gs: [Group]) -> String {
        gs.map { g in
            let items: [String] = g.rows.map { words([$0.item, $0.field]) }
            return ([items.joined(separator: ", ")] + [g.vault, g.account, g.service].filter { !$0.isEmpty }.map { "in " + $0 }).joined(separator: ", ")
        }.joined(separator: "; ")
    }
    let reason = use?.reason.flatMap(cleanReason)
    let verb = use.map { verbs.contains($0.verb) ? $0.verb : "write" } ?? "read"   // a verb not known is treated as the strongest
    var model = PanelModel(level: level, tree: rows, heading: heading.isEmpty ? nil : heading, groups: gs, everything: everything, verb: verb, spoken: "", reason: reason,
                           speaker: rows.lastIndex { $0.strong && $0.session != nil } ?? rows.lastIndex { $0.strong } ?? rows.count - 1)
    // The request first: what VoiceOver reads when the window opens.
    let asker = use?.forName.map { clean($0) } ?? rows.last { $0.strong }?.session ?? caller.name
    let warnings = flags.map { "Warning: " + ($0.level == .full && $0.word != "everything" ? caller.name + ", " : "") + $0.word + ". " }.joined()
    let count = gs.reduce(0) { $0 + $1.rows.count }
    let secrets = everything ? "" : (count == 1 ? "a secret: " : "\(count) secrets: ")
    // Said as the rows' kind: a batch of deletes sent as one write is a delete.
    var asks = (model.kinds.count == 1 ? model.kinds[0] : verb) + " " + secrets + what(gs) + "."
    if model.kinds.count > 1 {
        // A mixed batch, by kind: how many of each, then each kind's items. A move's two rows are one item moved.
        let parts: [(kind: String, n: Int, what: String)] = model.kinds.map { k in
            let of = gs.map { g in Group(service: g.service, account: g.account, vault: g.vault, rows: g.rows.filter { model.kind($0) == k }) }.filter { !$0.rows.isEmpty }
            let rs = of.flatMap(\.rows)
            return (k, k == "move" ? Set(rs.map(\.item)).count : rs.count, what(of))
        }
        let counts: [String] = parts.enumerated().map { n, p in
            let noun = n > 0 ? "" : p.n == 1 ? " item" : " items"
            return "\(p.kind) \(p.n)\(noun)"
        }
        let lists: [String] = parts.map { p in p.kind.prefix(1).uppercased() + p.kind.dropFirst() + ": " + p.what + "." }
        asks = counts.joined(separator: ", ") + ". " + lists.joined(separator: " ")
    }
    model.spoken = warnings + asker + " asks to " + asks + (reason.map { " Its reason: “" + $0 + "”." } ?? "") + " Use Touch ID to allow. Press Escape to deny. Asked through " + who.joined(separator: ", then ") + "."
    return model
}
