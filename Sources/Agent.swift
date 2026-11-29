import AppKit
import CryptoKit
import Foundation
import LocalAuthentication

// `inkan agent`: started at login by launchd, so outside any sandbox. It listens on agent.sock in the data
// folder, and is the only process that asks for Touch ID for its clients. It never holds a secret: a client
// sends each blob without its box, and is answered with the 32-byte key that opens that blob and no other.
// Requests wait in its queue, oldest first, until the person asks for a window (or at once, by Settings).
// One request to a window. See docs/design/batch-window.md, phase 1.

/// The agent's requests, oldest first, and whether the person has asked. Pure: the agent holds it under a lock.
struct Waitlist<T> {
    static var cap: Int { 64 }
    private(set) var items: [T] = []
    private(set) var asked = false     // the person asked: windows follow one another until the queue is empty
    private(set) var showing = false

    /// False when full.
    mutating func add(_ x: T) -> Bool {
        guard items.count < Self.cap else { return false }
        items.append(x)
        return true
    }

    /// The person asked. True if a window is up: that one is brought forward instead.
    mutating func ask() -> Bool {
        if showing { return true }
        if !items.isEmpty { asked = true }
        return false
    }

    /// Takes out the ones whose client or caller has gone, and returns them.
    mutating func prune(_ alive: (T) -> Bool) -> [T] {
        var gone: [T] = [], kept: [T] = []
        for x in items { if alive(x) { kept.append(x) } else { gone.append(x) } }
        items = kept
        if items.isEmpty && !showing { asked = false }
        return gone
    }

    /// Whether a window should open now. With the queue first, only once the person has asked.
    func due(queueFirst: Bool) -> Bool { !showing && !items.isEmpty && (asked || !queueFirst) }

    mutating func take() -> T {
        showing = true
        return items.removeFirst()
    }

    mutating func done() {
        showing = false
        if items.isEmpty { asked = false }
    }
}

final class Guarded<T> {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func with<R>(_ f: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return f(&value)
    }
}

/// One accepted request: its connection, its caller found by the agent, and the heads of its blobs.
final class Waiting {
    let fd: Int32
    let token: audit_token_t
    let caller: Caller
    let heads: [ParsedBlob]
    let use: Use?
    var testUI = ""
    var headers: [Header] { heads.map(\.header) }
    var verb: String { use?.verb ?? "read" }

    init(fd: Int32, token: audit_token_t, caller: Caller, heads: [ParsedBlob], use: Use?) {
        self.fd = fd; self.token = token; self.caller = caller; self.heads = heads; self.use = use
    }

    /// The client is connected, still the process that asked, and its caller still its parent.
    var alive: Bool { connected(fd) && pidVersion(token.pid) == token.pidVersion && stillThere(caller) }

    func model() -> PanelModel { panelModel(headers: headers, use: use, caller: caller, status: assess(caller, seen: Seen.load())) }
}

final class Agent {
    let list = Guarded(Waitlist<Waiting>())
    let session = ownSession()
    var current: Prompt?   // main thread only

    /// A connection, on a thread of its own. A peer that is not this build is closed unread.
    func admit(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        guard let token = peerToken(fd), sameBuild(token) else { close(fd); return }
        let caller = resolveCaller(child: token.pid)   // before a byte is read: as early as the one-shot does
        setTimeout(fd, 10)
        guard let msg = readLine(fd, max: maxStdin + 4096) else { close(fd); return }
        if msg["show"] as? Bool == true {   // the menu: only this build gets here
            if list.with({ $0.ask() }) { DispatchQueue.main.async { self.current?.takeKeyboard() } }
            sendLine(fd, ["pid": getpid()])
            close(fd)
            return
        }
        do {
            guard let open = msg["open"] else { throw Fail.badRequest("the agent takes open or show") }
            if let why = sessionRefusal(peer: token.asid, own: session) { throw Fail.unavailable(why) }
            guard caller.pid > 1, pidVersion(token.pid) == token.pidVersion else { throw Fail.cancelled }   // nobody to answer
            let req = try parseRequest(try JSONSerialization.data(withJSONObject: open))
            let heads = try req.blobs.map { try parseBlob($0, head: true) }
            let use = try bind(req.use, to: heads.map(\.header))
            try refuse(caller, heads.map(\.header))
            let keys = try KeyStore()
            for b in heads { _ = try keys.load(b.keyID) }   // a key that is gone is exit 4, before any window
            let w = Waiting(fd: fd, token: token, caller: caller, heads: heads, use: use)
            #if TEST
            w.testUI = msg["test_ui"] as? String ?? ""
            #endif
            setTimeout(fd, 0)
            enqueue(entry(w.model(), verb: w.verb, outcome: "waiting"), pid: token.pid)
            guard list.with({ $0.add(w) }) else {
                unqueue(pid: token.pid)
                throw Fail.unavailable("too many requests are waiting")
            }
        } catch {
            let f = error as? Fail ?? .internal(clean("\(error)", max: 200))
            sendLine(fd, ["error": f.name, "detail": f.detail])
            close(fd)
        }
    }

    /// The main thread: a window when one is due, the queue kept clean between.
    func run() -> Never {
        while true {
            pump()
            for w in list.with({ $0.prune { $0.alive } }) { unqueue(pid: w.token.pid); close(w.fd) }   // gone at once, nothing logged
            guard list.with({ !$0.items.isEmpty && !$0.showing }) else { continue }
            let queueFirst = loadConfig().focus == .queue
            guard list.with({ $0.due(queueFirst: queueFirst) }) else { continue }
            #if !TEST
            guard windowServerAvailable() else { continue }   // the screen is locked: it waits until it is not
            #endif
            guard let lock = tryPromptLock() else { continue }   // a one-shot window is up
            var asked = false
            let w = list.with { l -> Waiting in asked = l.asked; return l.take() }
            show(w, lock: lock, asked: asked)
            close(lock)
            list.with { $0.done() }
        }
    }

    private func pump() {
        #if TEST
        usleep(20_000)
        #else
        let app = NSApplication.shared
        if let e = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.1), inMode: .default, dequeue: true) { app.sendEvent(e) }
        #endif
    }

    private func tryPromptLock() -> Int32? {
        guard let path = try? lockFile().path else { return nil }
        let fd = Darwin.open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return fd
    }

    /// One window for one request; then its keys, or its error, to its client.
    private func show(_ w: Waiting, lock: Int32, asked: Bool) {
        defer { unqueue(pid: w.token.pid); close(w.fd) }
        guard w.alive else { return }
        let model = w.model()   // the level now, not on arrival: a caller approved a moment ago is known
        let unseal: (LAContext) throws -> Data = { ctx in
            noteApproved(lock)
            try refuse(w.caller, w.headers)   // it may have changed while the window was up
            let store = try KeyStore()
            // Fresh key references, made under this window's context and dropped with this closure: phase 0 found that
            // an invalidated context still opens a key through a reference made under it.
            var loaded: [Data: Agreer] = [:]
            let keys = try w.heads.map { b -> String in
                let key = try loaded[b.keyID] ?? store.load(b.keyID, context: ctx)
                loaded[b.keyID] = key
                return try blobKey(b, with: key).withUnsafeBytes { Data($0) }.base64EncodedString()
            }
            return try JSONSerialization.data(withJSONObject: ["keys": keys])
        }
        let result: Result<Data, Fail>
        #if TEST
        // No window, no Touch ID: the client's INKAN_TEST_UI says what the person did.
        switch w.testUI {
        case "approve": result = Result(catching: { try unseal(LAContext()) }).mapError { $0 as? Fail ?? .internal("\($0)") }
        case "cancel": result = .failure(.cancelled)
        default: result = .failure(.internal("INKAN_TEST_UI must be approve or cancel"))
        }
        #else
        let p = Prompt(model: model, sealedBy: w.headers[0].sealedBy, caller: w.caller, authenticate: Prompt.realAuthenticate, unseal: unseal, soon: justApproved(lock))
        p.focus = asked ? .forward : nil   // asked for: it takes the keyboard
        p.leaveAs = .accessory
        p.alsoGone = { !connected(w.fd) || pidVersion(w.token.pid) != w.token.pidVersion }
        current = p
        result = p.run()
        current = nil
        #endif
        switch result {
        case .success(var answer):
            defer { answer.resetBytes(in: 0..<answer.count) }
            guard w.alive, let line = try? JSONSerialization.jsonObject(with: answer) as? [String: Any], sendLine(w.fd, line) else { return }   // gone: the keys are dropped
            setTimeout(w.fd, 5)
            if readLine(w.fd, max: 64)?["opened"] as? Bool == true, w.alive {
                try? recordSeen(w.caller)   // only now: after an unseal that worked
                appendLog(entry(model, verb: w.verb, outcome: "approved"))
            } else {
                appendLog(entry(model, verb: w.verb, outcome: "failed"))
            }
        case .failure(let f):
            let outcome: String
            switch f {
            case .cancelled: outcome = "denied"
            case .timeout: outcome = "timed out"
            default: outcome = "failed"
            }
            appendLog(entry(model, verb: w.verb, outcome: outcome))
            sendLine(w.fd, ["error": f.name, "detail": f.detail])
        }
    }
}

func agentCommand() throws -> Never {
    signal(SIGPIPE, SIG_IGN)   // phase 0: a client that left killed the agent as it was answered. EPIPE instead
    let dir = try dataDir()
    chmod(dir.path, 0o700)
    let one = Darwin.open(dir.appendingPathComponent("agent.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard one >= 0, flock(one, LOCK_EX | LOCK_NB) == 0 else {
        FileHandle.standardError.write(Data("inkan agent: another agent runs for \(dir.path)\n".utf8))
        exit(0)   // not a failure: launchd need not start it again
    }
    let path = agentSocketPath()
    guard let listener = listenUnix(path) else { throw Fail.internal("cannot listen on \(path)") }
    let agent = Agent()
    #if !TEST
    NSApplication.shared.setActivationPolicy(.accessory)
    #endif
    Thread.detachNewThread {
        while true {
            let fd = accept(listener, nil, nil)
            if fd >= 0 { Thread.detachNewThread { agent.admit(fd) } }
        }
    }
    agent.run()
}
