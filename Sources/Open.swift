import AppKit
import Foundation
import LocalAuthentication

// `inkan open`: one request on stdin, the plaintext on stdout after Touch ID.

/// Prompts are serialised with a lock file: a second request waits unseen, and its 60 s
/// starts when it is shown. The lock is held until this process exits.
/// Returns the lock: its file's time is when a touch last approved something.
func acquirePromptLock(for caller: Caller) throws -> Int32 {
    let fd = Darwin.open(try lockFile().path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw Fail.internal("cannot open the prompt lock") }
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
        guard errno == EWOULDBLOCK else { throw Fail.internal("cannot lock the prompt lock") }
        guard stillThere(caller) else { throw Fail.cancelled }
        usleep(100_000)
    }
    return fd
}

/// One lock for the user, wherever INKAN_DIR and HOME point: two windows must never be up at once.
func lockFile() throws -> URL {
    #if TEST
    return try dataDir().appendingPathComponent("lock")
    #else
    guard let home = getpwuid(getuid())?.pointee.pw_dir else { throw Fail.internal("no home directory") }
    let dir = URL(fileURLWithPath: String(cString: home)).appendingPathComponent("Library/Application Support/inkan")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return dir.appendingPathComponent("lock")
    #endif
}

/// True if a touch approved something in the last 3 s: the finger may still be on the sensor.
func justApproved(_ lock: Int32, now: Date = Date()) -> Bool {
    var st = stat()
    guard fstat(lock, &st) == 0, st.st_size > 0 else { return false }   // made, but nothing approved yet
    return abs(now.timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec)) < 3
}

func noteApproved(_ lock: Int32) { _ = pwrite(lock, "1", 1, 0) }

/// False over SSH or with the screen locked: there is nobody to show the window to.
func windowServerAvailable() -> Bool {
    guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (d["kCGSSessionOnConsoleKey"] as? Bool ?? true) && !(d["CGSSessionScreenIsLocked"] as? Bool ?? false)
}

/// Secrets sealed for one program are not offered to any other: no window, nothing to approve.
func refuse(_ caller: Caller, _ headers: [Header]) throws {
    for h in headers { if let r = h.requires, !meets(caller, r) { throw Fail.wrongCaller(clean(h.sealedBy)) } }
}

func openCommand() throws {
    let caller = resolveCaller()          // first: the parent is resolved once, at the start
    guard caller.pid > 1 else { throw Fail.cancelled }   // already orphaned: nobody to answer
    let req = try parseRequest(try readStdin(limit: maxStdin))
    let blobs = try req.blobs.map { try parseBlob($0) }
    let headers = blobs.map(\.header)
    let use = try bind(req.use, to: headers)
    try refuse(caller, headers)
    let keys = try KeyStore()
    for b in blobs { _ = try keys.load(b.keyID) }         // a key that is gone is exit 4, before any window
    let status = assess(caller, seen: Seen.load())
    let model = panelModel(headers: headers, use: use, caller: caller, status: status)
    let verb = use?.verb ?? "read"
    enqueue(entry(model, verb: verb, outcome: "waiting"))
    defer { unqueue() }
    let lock = try acquirePromptLock(for: caller)

    let unseal: (LAContext) throws -> Data = { ctx in
        noteApproved(lock)
        try refuse(caller, headers)       // it may have changed while the window was up
        var loaded: [Data: Agreer] = [:]  // one key object for all its blobs
        let plains = try blobs.map { b -> Data in
            let key = try loaded[b.keyID] ?? keys.load(b.keyID, context: ctx)
            loaded[b.keyID] = key
            return try openBlob(b, with: key)
        }
        return req.many ? try JSONSerialization.data(withJSONObject: plains.map { $0.base64EncodedString() }) : plains[0]
    }
    let plain: Data
    do {
        plain = try shown(model, caller: caller, headers: headers, lock: lock, unseal: unseal)
    } catch let f as Fail {
        let outcome: String
        switch f {
        case .cancelled: outcome = "denied"
        case .timeout: outcome = "timed out"
        default: outcome = "failed"
        }
        appendLog(entry(model, verb: verb, outcome: outcome))
        throw f
    }
    guard stillThere(caller) else { throw Fail.cancelled }   // it must still be there to read the answer
    try recordSeen(caller)                                   // only now: after an unseal that worked
    appendLog(entry(model, verb: verb, outcome: "approved"))
    out(plain)
}

/// The window, and on approval the plaintext.
private func shown(_ model: PanelModel, caller: Caller, headers: [Header], lock: Int32, unseal: @escaping (LAContext) throws -> Data) throws -> Data {
    let plain: Data
    #if TEST
    // No window, no Touch ID: the test build's own switch, compiled out of the release binary.
    switch ProcessInfo.processInfo.environment["INKAN_TEST_UI"] {
    case "approve"?: plain = try unseal(LAContext())
    case "cancel"?: throw Fail.cancelled
    default: throw Fail.internal("INKAN_TEST_UI must be approve or cancel")
    }
    #else
    guard windowServerAvailable() else { throw Fail.unavailable("no window server: this is an SSH session or the screen is locked") }
    plain = try Prompt(model: model, sealedBy: headers[0].sealedBy, caller: caller, authenticate: Prompt.realAuthenticate, unseal: unseal, soon: justApproved(lock)).run().get()
    #endif
    return plain
}
