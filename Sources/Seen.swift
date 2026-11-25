import Foundation

// The seen-callers file: for each code hash that has had a secret released, its
// path, first and last use and count. A caller is recorded only after a
// successful unseal, so a request that nobody approved teaches the helper nothing.
// It is writable by the same user: see the design document.

struct SeenEntry: Codable, Equatable {
    var path: String
    var first: String
    var last: String
    var count: Int
}

struct Seen: Equatable {
    var entries: [String: SeenEntry] = [:]

    static func file() throws -> URL { try dataDir().appendingPathComponent("seen.json") }

    static func load() -> Seen {
        guard let url = try? file(), let data = try? Data(contentsOf: url),
              let e = try? JSONDecoder().decode([String: SeenEntry].self, from: data) else { return Seen() }
        return Seen(entries: e)
    }

    func save() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted]
        try writeFile(try Seen.file(), try enc.encode(entries))
    }

    mutating func record(cdhash: String, path: String, now: String) {
        var e = entries[cdhash] ?? SeenEntry(path: path, first: now, last: now, count: 0)
        e.path = path
        e.last = now
        e.count += 1
        entries[cdhash] = e
    }
}

enum CallerStatus: Equatable {
    case known(count: Int, last: String)
    case new
    case changed(lastApproved: String) // same path, another hash: a rebuild looks like this
    case script                        // a shell or interpreter: it runs scripts the helper cannot check
    case injectable                    // other code can be put into it
    case unsigned(String)
    case unverified                    // exited, changed or could not be inspected
}

func assess(_ c: Caller, seen: Seen) -> CallerStatus {
    guard c.verified, let path = c.path else { return .unverified }
    if c.runsScripts { return .script }   // never known, whatever has been approved before
    switch c.signature {
    case .unchecked: return .unverified
    case .invalid(let why): return .unsigned(why)
    case .valid(let hash, _, _):
        if c.injectable { return .injectable }
        if let e = seen.entries[hash] { return .known(count: e.count, last: e.last) }
        if let last = seen.entries.values.filter({ $0.path == path }).map(\.last).max() { return .changed(lastApproved: last) }
        return .new
    }
}

/// Records the caller after a successful unseal. A caller without a valid hash is not recorded,
/// nor one that other code can be put into, and neither is a shell or interpreter: one approval would make every script it runs known.
func recordSeen(_ c: Caller) throws {
    guard !c.runsScripts, !c.injectable, case .valid(let hash, _, _) = c.signature, let path = c.path else { return }
    var seen = Seen.load()
    seen.record(cdhash: hash, path: path, now: ISO8601DateFormatter().string(from: Date()))
    try seen.save()
}
