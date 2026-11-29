import Foundation

// The request on `inkan open`'s stdin. Parsing is strict: a field it does not
// know is an error, so that an old helper never silently drops something a new
// caller wanted shown. Every string that will be displayed is cleaned.

let maxStdin = 1 << 20
let maxItems = 200
let maxCommand = 32
let maxBlobs = 32
let maxRawString = 4096
let verbs = ["read", "write", "sign", "decrypt", "create", "delete", "move"]   // write: an edit of an item that exists
let writeKinds = ["create", "write", "delete", "move"]   // the verbs that change something, in the order they are said

struct Item: Equatable {
    var account: String, vault: String, item: String, field: String
    var verb: String? = nil   // in a batch of writes, this item's own kind; nil takes the request's
}

struct Use: Equatable {
    var verb: String
    var service: String?
    var items: [Item]
    var everything: Bool
    var forName: String?
    var command: [String]
    var reason: String? = nil   // the agent's own word on why; shown as its word, never checked
}

struct Request {
    var blobs: [Data]
    var many: Bool     // asked with "blobs": the answer is a JSON array
    var use: Use?
}

private func bad(_ m: String) -> Fail { .badRequest(m) }

private func object(_ v: Any?, _ what: String, allowed: Set<String>) throws -> [String: Any] {
    guard let d = v as? [String: Any] else { throw bad("\(what) must be an object") }
    if let extra = d.keys.filter({ !allowed.contains($0) }).sorted().first { throw bad("unknown field \(what).\(extra)") }
    return d
}

private func string(_ d: [String: Any], _ key: String, required: Bool = false) throws -> String? {
    guard let v = d[key] else {
        if required { throw bad("missing \(key)") }
        return nil
    }
    guard let s = v as? String, !(v is NSNumber) else { throw bad("\(key) must be a string") }
    if s.utf8.count > maxRawString { throw bad("\(key) is too long") }
    return s
}

private func isBool(_ v: Any) -> Bool { (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }

func parseRequest(_ data: Data) throws -> Request {
    guard data.count <= maxStdin else { throw bad("request is too large") }
    guard let any = try? JSONSerialization.jsonObject(with: data) else { throw bad("not JSON") }
    let top = try object(any, "request", allowed: ["v", "blob", "blobs", "use", "scope"])

    guard let v = top["v"] as? NSNumber, !isBool(v), v == 1 else { throw bad("v must be 1") }
    let many = top["blobs"] != nil
    guard !many || top["blob"] == nil else { throw bad("blob or blobs, not both") }
    let list = many ? top["blobs"] as? [String] : [try string(top, "blob", required: true)!]
    guard let list, (1...maxBlobs).contains(list.count) else { throw bad("blobs must be 1 to \(maxBlobs) strings") }
    let blobs = try list.map { b64 -> Data in
        guard let d = Data(base64Encoded: b64), !d.isEmpty else { throw bad("blob is not base64") }
        return d
    }
    if let scope = try string(top, "scope"), scope != "command" { throw bad("scope must be \"command\"") }

    guard let u = top["use"] else { return Request(blobs: blobs, many: many, use: nil) }
    let use = try object(u, "use", allowed: ["verb", "service", "items", "everything", "for", "command", "reason"])
    guard let verb = try string(use, "verb", required: true), verbs.contains(verb) else { throw bad("verb must be one of \(verbs.joined(separator: ", "))") }

    var items: [Item] = []
    if let raw = use["items"] {
        guard let arr = raw as? [Any] else { throw bad("items must be an array") }
        guard arr.count <= maxItems else { throw bad("at most \(maxItems) items") }
        for (i, el) in arr.enumerated() {
            let d = try object(el, "items[\(i)]", allowed: ["account", "vault", "item", "field", "verb"])
            var item = Item(account: clean(try string(d, "account") ?? ""), vault: clean(try string(d, "vault", required: true)!),
                            item: clean(try string(d, "item", required: true)!), field: clean(try string(d, "field") ?? ""))
            if item.vault.isEmpty || item.item.isEmpty { throw bad("items[\(i)] needs a vault and an item") }
            // A batch of writes may say each item's kind; a read, a signature or a decryption has no kinds to mix.
            if let v = try string(d, "verb") {
                guard writeKinds.contains(verb) else { throw bad("items[\(i)].verb is only for a write, not a \(verb)") }
                guard writeKinds.contains(v) else { throw bad("items[\(i)].verb must be one of \(writeKinds.joined(separator: ", "))") }
                item.verb = v
            }
            items.append(item)
        }
    }

    var everything = false
    if let e = use["everything"] {
        guard isBool(e), let b = e as? Bool else { throw bad("everything must be true or false") }
        everything = b
    }

    var command: [String] = []
    if let raw = use["command"] {
        guard let arr = raw as? [Any], arr.count <= maxCommand else { throw bad("command must be an array of at most \(maxCommand) strings") }
        for el in arr {
            guard let s = el as? String, !(el is NSNumber), s.utf8.count <= maxRawString else { throw bad("command must be strings") }
            command.append(clean(s))
        }
    }

    // `for` is a program: a path shows as its base name, and no slash is left.
    var forName = try string(use, "for").map { clean(hasSlash($0) ? (clean($0, max: .max) as NSString).lastPathComponent : $0) }.map { String(String.UnicodeScalarView($0.unicodeScalars.filter { $0 != "/" })) }
    if forName?.isEmpty == true { forName = nil }
    var service = try string(use, "service").map { clean($0) }
    if service?.isEmpty == true { service = nil }

    let reason = try string(use, "reason").flatMap(cleanReason)

    return Request(blobs: blobs, many: many, use: Use(verb: verb, service: service, items: items, everything: everything, forName: forName, command: command, reason: reason))
}
