import AppKit
import Foundation
import LocalAuthentication

// `inkan open`: one request on stdin, the plaintext on stdout after Touch ID.

/// Prompts are serialised with a lock file: a second request waits unseen, and its 60 s
/// starts when it is shown. The lock is held until this process exits.
func acquirePromptLock(for caller: Caller) throws {
    let fd = Darwin.open(try dataDir().appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { throw Fail.internal("cannot open the prompt lock") }
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
        guard errno == EWOULDBLOCK else { throw Fail.internal("cannot lock the prompt lock") }
        guard stillThere(caller) else { throw Fail.cancelled }
        usleep(100_000)
    }
}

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
    try acquirePromptLock(for: caller)

    let unseal: (LAContext) throws -> Data = { ctx in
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
    #if TEST
    // No window, no Touch ID: the test build's own switch, compiled out of the release binary.
    switch ProcessInfo.processInfo.environment["INKAN_TEST_UI"] {
    case "approve"?: plain = try unseal(LAContext())
    case "cancel"?: throw Fail.cancelled
    default: throw Fail.internal("INKAN_TEST_UI must be approve or cancel")
    }
    #else
    guard windowServerAvailable() else { throw Fail.unavailable("no window server: this is an SSH session or the screen is locked") }
    let status = assess(caller, seen: Seen.load())
    let model = panelModel(headers: headers, use: use, caller: caller, status: status)
    plain = try Prompt(model: model, sealedBy: headers[0].sealedBy, caller: caller, authenticate: Prompt.realAuthenticate, unseal: unseal).run().get()
    #endif
    guard stillThere(caller) else { throw Fail.cancelled }   // it must still be there to read the answer
    try recordSeen(caller)                                   // only now: after an unseal that worked
    out(plain)
}
