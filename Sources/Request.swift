import Foundation

// The request on `inkan open`'s stdin. Parsing is strict: a field it does not
// know is an error, so that an old helper never silently drops something a new
// caller wanted shown. Every string that will be displayed is cleaned.

let maxStdin = 1 << 20
let maxItems = 200
let maxCommand = 32
let maxBlobs = 32
let maxRawString = 4096
let maxDetailBlocks = 16
let maxKVEntries = 32
let maxKVValueBytes = 1024
let maxProseBytes = 4096
let maxDiffBytes = 32768
let maxDiffLines = 400
let maxPathBytes = 1024
let maxFileSpan = 200
let maxHighlights = 32
let verbs = ["read", "write", "sign", "decrypt", "create", "delete", "move"]   // write: an edit of an item that exists
let writeKinds = ["create", "write", "delete", "move"]   // the verbs that change something, in the order they are said

struct Item: Equatable {
    var account: String, vault: String, item: String, field: String
    var verb: String? = nil   // in a batch of writes, this item's own kind; nil takes the request's
    var detail: [DetailBlock]? = nil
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

private func string(_ d: [String: Any], _ key: String, required: Bool = false, maxBytes: Int = maxRawString) throws -> String? {
    guard let v = d[key] else {
        if required { throw bad("missing \(key)") }
        return nil
    }
    guard let s = v as? String, !(v is NSNumber) else { throw bad("\(key) must be a string") }
    if s.utf8.count > maxBytes { throw bad("\(key) is too long") }
    return s
}

private func isBool(_ v: Any) -> Bool { (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }

private func integer(_ d: [String: Any], _ key: String, required: Bool = false) throws -> Int? {
    guard let v = d[key] else {
        if required { throw bad("missing \(key)") }
        return nil
    }
    guard let n = v as? NSNumber, !isBool(n) else { throw bad("\(key) must be an integer") }
    let dbl = n.doubleValue
    guard dbl.isFinite, dbl == floor(dbl), dbl >= Double(Int.min), dbl <= Double(Int.max) else {
        throw bad("\(key) must be an integer")
    }
    return n.intValue
}

private func validSHA256(_ s: String) -> Bool {
    guard s.utf8.count == 64 else { return false }
    return s.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
}

private func validAbsolutePath(_ s: String) -> Bool {
    s.hasPrefix("/") && !s.utf8.contains(0) && s.utf8.count <= maxPathBytes
}

private func parseDetail(_ raw: Any, _ whereAt: String) throws -> [DetailBlock] {
    guard let arr = raw as? [Any], (1...maxDetailBlocks).contains(arr.count) else {
        throw bad("\(whereAt).detail must be an array of 1 to \(maxDetailBlocks) blocks")
    }
    return try arr.enumerated().map { idx, el in
        let ctx = "\(whereAt).detail[\(idx)]"
        guard let d = el as? [String: Any] else { throw bad("\(ctx) must be an object") }
        guard let kind = try string(d, "type", required: true) else { throw bad("missing \(ctx).type") }
        let title = try string(d, "title").map { clean($0) }
        switch kind {
        case "kv":
            _ = try object(d, ctx, allowed: ["type", "title", "entries"])
            guard let rawEntries = d["entries"] as? [Any], (1...maxKVEntries).contains(rawEntries.count) else {
                throw bad("\(ctx).entries must be an array of 1 to \(maxKVEntries) objects")
            }
            let entries: [KVEntry] = try rawEntries.enumerated().map { j, rawE in
                let ed = try object(rawE, "\(ctx).entries[\(j)]", allowed: ["key", "value"])
                let k = clean(try string(ed, "key", required: true)!)
                if k.isEmpty { throw bad("\(ctx).entries[\(j)].key must not be empty") }
                let v = try string(ed, "value", required: true, maxBytes: maxKVValueBytes)!
                return KVEntry(key: k, value: v)
            }
            return .kv(title: title, entries: entries)
        case "prose":
            _ = try object(d, ctx, allowed: ["type", "title", "text"])
            let text = try string(d, "text", required: true, maxBytes: maxProseBytes)!
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw bad("\(ctx).text must not be empty") }
            return .prose(title: title, text: text)
        case "file":
            _ = try object(d, ctx, allowed: ["type", "title", "path", "start_line", "end_line", "highlight", "sha256"])
            let path = try string(d, "path", required: true, maxBytes: maxPathBytes)!
            guard validAbsolutePath(path) else { throw bad("\(ctx).path must be an absolute path") }
            let start = try integer(d, "start_line", required: true)!
            let end = try integer(d, "end_line", required: true)!
            guard start >= 1, end >= start, end - start + 1 <= maxFileSpan else {
                throw bad("\(ctx) line range must be 1-based and at most \(maxFileSpan) lines")
            }
            var highlights: [Int] = []
            if let rawH = d["highlight"] {
                guard let hArr = rawH as? [Any], hArr.count <= maxHighlights else {
                    throw bad("\(ctx).highlight must be an array of at most \(maxHighlights) integers")
                }
                for hEl in hArr {
                    guard let n = hEl as? NSNumber, !isBool(n), n.doubleValue == floor(n.doubleValue), n.intValue >= 1 else {
                        throw bad("\(ctx).highlight must contain positive integers")
                    }
                    highlights.append(n.intValue)
                }
            }
            let sha = try string(d, "sha256")
            if let sha, !validSHA256(sha) { throw bad("\(ctx).sha256 must be 64 lowercase hex characters") }
            return .file(title: title, path: path, startLine: start, endLine: end, highlight: highlights, sha256: sha)
        case "diff":
            _ = try object(d, ctx, allowed: ["type", "title", "text", "path", "anchor", "sha256"])
            // Stored raw (not sanitised) so anchored verification compares exact bytes/tabs/Unicode against disk.
            let text = try string(d, "text", required: true, maxBytes: maxDiffBytes)!
            guard !text.isEmpty else { throw bad("\(ctx).text must not be empty") }
            let lineCount = text.split(separator: "\n", omittingEmptySubsequences: false).count
            guard lineCount <= maxDiffLines else { throw bad("\(ctx).text exceeds \(maxDiffLines) lines") }
            let path = try string(d, "path", maxBytes: maxPathBytes)
            let anchorRaw = try string(d, "anchor")
            if (path == nil) != (anchorRaw == nil) { throw bad("\(ctx).path and \(ctx).anchor must be provided together") }
            if let path, !validAbsolutePath(path) { throw bad("\(ctx).path must be an absolute path") }
            var anchor: DiffAnchor? = nil
            if let anchorRaw {
                guard let a = DiffAnchor(rawValue: anchorRaw) else { throw bad("\(ctx).anchor must be before or after") }
                anchor = a
            }
            let sha = try string(d, "sha256")
            if let sha {
                guard path != nil else { throw bad("\(ctx).sha256 requires \(ctx).path") }
                guard validSHA256(sha) else { throw bad("\(ctx).sha256 must be 64 lowercase hex characters") }
            }
            return .diff(title: title, text: text, path: path, anchor: anchor, sha256: sha)
        default:
            throw bad("\(ctx).type must be one of kv, prose, file, diff")
        }
    }
}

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
            let d = try object(el, "items[\(i)]", allowed: ["account", "vault", "item", "field", "verb", "detail"])
            var item = Item(account: clean(try string(d, "account") ?? ""), vault: clean(try string(d, "vault", required: true)!),
                            item: clean(try string(d, "item", required: true)!), field: clean(try string(d, "field") ?? ""))
            if item.vault.isEmpty || item.item.isEmpty { throw bad("items[\(i)] needs a vault and an item") }
            // A batch of writes may say each item's kind; a read, a signature or a decryption has no kinds to mix.
            if let v = try string(d, "verb") {
                guard writeKinds.contains(verb) else { throw bad("items[\(i)].verb is only for a write, not a \(verb)") }
                guard writeKinds.contains(v) else { throw bad("items[\(i)].verb must be one of \(writeKinds.joined(separator: ", "))") }
                item.verb = v
            }
            if let rawDetail = d["detail"] {
                item.detail = try parseDetail(rawDetail, "items[\(i)]")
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
