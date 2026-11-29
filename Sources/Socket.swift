import Darwin
import Foundation
import Security

// Unix sockets, and who is at the other end of one: the agent's socket, and the services' in providers/.

func unixAddress(_ path: String) -> sockaddr_un? {
    var a = sockaddr_un()
    a.sun_family = sa_family_t(AF_UNIX)
    let p = Array(path.utf8)
    guard p.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &a.sun_path) { b in for (i, c) in p.enumerated() { b[i] = c } }
    return a
}

/// A connected socket, or the errno that says why not; ENAMETOOLONG when the path cannot be a socket's.
/// SO_NOSIGPIPE: a peer that hangs up is EPIPE, not the end of this process.
func connectUnix(_ path: String) -> (fd: Int32, err: Int32) {
    guard var a = unixAddress(path) else { return (-1, ENAMETOOLONG) }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return (-1, errno) }
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard r == 0 else { let e = errno; close(fd); return (-1, e) }
    return (fd, 0)
}

/// Listens on path, mode 0600, replacing a socket left by an agent that died.
func listenUnix(_ path: String) -> Int32? {
    guard var a = unixAddress(path) else { return nil }
    unlink(path)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    let old = umask(0o077)
    let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
    umask(old)
    guard fd >= 0, bound, chmod(path, 0o600) == 0, listen(fd, 64) == 0 else { close(fd); return nil }
    return fd
}

/// Send and receive time limits; 0 waits for ever.
func setTimeout(_ fd: Int32, _ seconds: TimeInterval) {
    var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
}

/// One JSON object and a newline. False if the peer has gone.
@discardableResult
func sendLine(_ fd: Int32, _ o: [String: Any]) -> Bool {
    guard var d = try? JSONSerialization.data(withJSONObject: o) else { return false }
    d.append(0x0A)
    var sent = 0
    while sent < d.count {
        let n = d.withUnsafeBytes { write(fd, $0.baseAddress! + sent, $0.count - sent) }
        guard n > 0 else { return false }
        sent += n
    }
    return true
}

/// One line, parsed as a JSON object. Nil at the end, past max, on bytes after the line (one line is all a peer
/// may send before it is answered) or on anything that is not an object.
func readLine(_ fd: Int32, max: Int) -> [String: Any]? {
    var d = Data(), buf = [UInt8](repeating: 0, count: 65536)
    while d.count <= max {
        let n = read(fd, &buf, buf.count)
        guard n > 0 else { return nil }
        d.append(buf, count: n)
        if buf[..<n].contains(0x0A) {
            guard d.last == 0x0A, d.firstIndex(of: 0x0A) == d.count - 1 else { return nil }
            return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
    }
    return nil
}

/// True while the peer is connected and silent: a peer that hangs up, or says more before it is answered, is gone.
func connected(_ fd: Int32) -> Bool {
    var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    return poll(&p, 1, 0) == 0
}

// MARK: the agent's socket

func agentSocketPath() -> String { dataRoot().appendingPathComponent("agent.sock").path }

enum Route: Equatable { case agent, oneShot, sandboxed }

/// What `inkan open` does, by how connecting to the agent went.
func route(connectError e: Int32) -> Route {
    switch e {
    case 0: return .agent
    case EPERM, EACCES: return .sandboxed   // the socket is there to the agent, and this sandbox does not list it
    default: return .oneShot                 // ENOENT, ECONNREFUSED: no agent; ENAMETOOLONG: a folder too deep for one
    }
}

func sandboxRefusal(_ path: String) -> Fail {
    .unavailable("this sandbox does not allow Inkan's socket: add \(path) to sandbox.network.allowUnixSockets")
}

/// The menu asks the agent to show its oldest request, or to bring the window that is up forward.
/// The agent's pid, or nil with no agent.
func askAgentToShow() -> pid_t? {
    let fd = connectUnix(agentSocketPath()).fd
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    setTimeout(fd, 2)
    guard sendLine(fd, ["show": true]), let pid = readLine(fd, max: 256)?["pid"] as? Int32, pid > 1 else { return nil }
    return pid
}

// MARK: who is at the other end

extension audit_token_t {
    var pid: pid_t { pid_t(bitPattern: val.5) }
    var asid: Int32 { Int32(bitPattern: val.6) }
    var pidVersion: UInt32 { val.7 }
    var data: Data { withUnsafeBytes(of: self) { Data($0) } }
}

/// The peer's audit token: pid, pid version and audit session, fixed when it connected.
func peerToken(_ fd: Int32) -> audit_token_t? {
    var t = audit_token_t()
    var len = socklen_t(MemoryLayout<audit_token_t>.size)
    return getsockopt(fd, 0, 0x006, &t, &len) == 0 ? t : nil   // SOL_LOCAL, LOCAL_PEERTOKEN
}

func selfToken() -> audit_token_t? {
    var t = audit_token_t()
    var n = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
    let r = withUnsafeMutablePointer(to: &t) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &n) } }
    return r == KERN_SUCCESS ? t : nil
}

/// This process's audit session and its flags (AU_SESSION_FLAG_*).
func ownSession() -> (asid: Int32, flags: UInt64)? {
    var ai = auditinfo_addr()
    guard getaudit_addr(&ai, Int32(MemoryLayout<auditinfo_addr>.size)) == 0 else { return nil }
    return (ai.ai_asid, ai.ai_flags)
}

let sessionRemote: UInt64 = 0x1000, sessionConsole: UInt64 = 0x2000   // bsm/audit.h

/// Why a peer in this session gets no window, or nil. Measured: a terminal, tmux and a sandboxed command share the
/// console session; an SSH login has its own, flagged remote and without console access.
func sessionRefusal(peer: Int32, own: (asid: Int32, flags: UInt64)?) -> String? {
    guard let own else { return "the login session cannot be read" }
    guard peer == own.asid else { return "the request comes from another login session (an SSH login?): Inkan shows it no window" }
    guard own.flags & sessionConsole != 0, own.flags & sessionRemote == 0 else { return "this login session is remote or has no console: Inkan shows it no window" }
    return nil
}

private func uniqueHash(_ c: SecCode) -> Data? {
    var s: SecStaticCode?, info: CFDictionary?
    guard SecCodeCopyStaticCode(c, [], &s) == errSecSuccess, let s,
          SecCodeCopySigningInformation(s, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
    return (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
}

/// True only if the peer runs this very build, validly signed, and no other code can be in it.
func sameBuild(_ t: audit_token_t) -> Bool {
    var code: SecCode?, me: SecCode?
    guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: t.data] as CFDictionary, [], &code) == errSecSuccess, let code,
          SecCodeCheckValidity(code, [], nil) == errSecSuccess,
          SecCodeCopySelf([], &me) == errSecSuccess, let me,
          let theirs = uniqueHash(code), theirs == uniqueHash(me) else { return false }
    return !injectable(pid: t.pid, token: t)
}
