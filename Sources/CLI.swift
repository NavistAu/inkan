import Foundation

// Exit codes: 0 ok, 1 helper failed, 2 malformed request, 3 nobody approved, 4 key gone.
enum Fail: Error {
    case `internal`(String), badBlob(String), badRequest(String)
    case cancelled, timeout, unavailable(String)
    case keyInvalid(String), wrongCaller(String)
    case relayed(String, String)   // the agent's error, its name and detail, passed on as it came

    static let codes: [String: Int32] = ["internal": 1, "bad_blob": 1, "bad_request": 2, "cancelled": 3, "timeout": 3, "unavailable": 3, "key_invalid": 4, "wrong_caller": 4]

    var code: Int32 {
        switch self {
        case .internal, .badBlob: return 1
        case .badRequest: return 2
        case .cancelled, .timeout, .unavailable: return 3
        case .keyInvalid, .wrongCaller: return 4
        case .relayed(let n, _): return Fail.codes[n] ?? 1
        }
    }
    var name: String {
        switch self {
        case .internal: return "internal"
        case .badBlob: return "bad_blob"
        case .badRequest: return "bad_request"
        case .cancelled: return "cancelled"
        case .timeout: return "timeout"
        case .unavailable: return "unavailable"
        case .keyInvalid: return "key_invalid"
        case .wrongCaller: return "wrong_caller"
        case .relayed(let n, _): return Fail.codes[n] == nil ? "internal" : n
        }
    }
    var detail: String {
        switch self {
        case .internal(let m), .badBlob(let m), .badRequest(let m), .unavailable(let m), .keyInvalid(let m), .relayed(_, let m): return m
        case .wrongCaller(let by): return "sealed for the build of \(by) that sealed it, and the caller is not that"
        case .cancelled: return "not approved"
        case .timeout: return "no approval in time"
        }
    }
}

func readStdin(limit: Int) throws -> Data {
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(0, &buf, buf.count)
        if n < 0 { throw Fail.internal("cannot read stdin") }
        if n == 0 { return data }
        data.append(buf, count: n)
        if data.count > limit { throw Fail.badRequest("input is too large") }
    }
}

func out(_ d: Data) { FileHandle.standardOutput.write(d) }

private func usage() -> Fail { .badRequest("usage: inkan key new|list|rm ID | seal --label L --class master|secret [--key ID] [--service S --account A --vault V] [--lock] | open | agent | menu") }

/// Runs one command and returns the exit status. The error goes to stderr as one JSON line.
func runCLI(_ args: [String]) -> Int32 {
    do {
        try dispatch(Array(args.dropFirst()))
        return 0
    } catch let f as Fail {
        let line = (try? JSONSerialization.data(withJSONObject: ["error": f.name, "detail": f.detail], options: [.sortedKeys])) ?? Data()
        FileHandle.standardError.write(line + Data("\n".utf8))
        return f.code
    } catch {
        let d = clean("\(error)", max: 200)
        let line = (try? JSONSerialization.data(withJSONObject: ["error": "internal", "detail": d])) ?? Data()
        FileHandle.standardError.write(line + Data("\n".utf8))
        return 1
    }
}

private func dispatch(_ a: [String]) throws {
    switch a.first {
    case "key":
        let ks = try KeyStore()
        switch (a.dropFirst().first, a.count) {
        case ("new", 2): print(try ks.create())
        case ("list", 2):
            for id in ks.list() { print(id + (id == ks.defaultID ? " default" : "")) }
        case ("rm", 3): try ks.remove(a[2])
        default: throw usage()
        }
    case "seal": try seal(Array(a.dropFirst()))
    case "open": try openCommand()
    case "menu": menuCommand()
    case "agent": try agentCommand()
    default: throw usage()
    }
}

private func seal(_ a: [String]) throws {
    let caller = resolveCaller()
    var label: String?, cls: String?, key: String?
    var service: String?, account: String?, vault: String?, lock = false
    var i = 0
    while i < a.count {
        if a[i] == "--lock" { lock = true; i += 1; continue }
        guard i + 1 < a.count else { throw usage() }
        switch a[i] {
        case "--label": label = a[i + 1]
        case "--class": cls = a[i + 1]
        case "--key": key = a[i + 1]
        case "--service": service = clean(a[i + 1])
        case "--account": account = clean(a[i + 1])
        case "--vault": vault = clean(a[i + 1])
        default: throw usage()
        }
        i += 2
    }
    guard let label, let cls, ["master", "secret"].contains(cls) else { throw usage() }
    guard !label.isEmpty, clean(label) == label else { throw Fail.badRequest("label must be one printable line of at most 64 characters") }
    let placed = [service, account, vault].compactMap { $0 }
    guard placed.isEmpty || (placed.count == 3 && service != "" && vault != "") else { throw usage() }
    let requires = lock ? requirement(of: caller) : nil
    guard !lock || requires != nil else { throw Fail.badRequest("--lock needs a signed caller that is not a shell or interpreter") }
    let plain = try readStdin(limit: maxPlaintext)

    let ks = try KeyStore()
    let id = try key ?? ks.defaultID ?? ks.create()
    // The public key comes from the key itself, not from a file that could be swapped.
    guard let idData = Data(hexString: id) else { throw Fail.badRequest("not a key id") }
    let pub = try ks.load(idData).publicX963
    let by = clean(parentPath().map { ($0 as NSString).lastPathComponent } ?? "unknown")
    let header = Header(label: label, cls: cls, sealedBy: by, created: ISO8601DateFormatter().string(from: Date()),
                        service: service, account: account, vault: vault, requires: requires)
    out(try sealBlob(plain, header: header, recipient: pub).base64EncodedData() + Data("\n".utf8))
}

extension Data {
    init?(hexString s: String) {
        guard s.count % 2 == 0 else { return nil }
        var d = Data()
        var it = s.makeIterator()
        while let a = it.next(), let b = it.next() {
            guard let v = UInt8(String([a, b]), radix: 16) else { return nil }
            d.append(v)
        }
        self = d
    }
}
