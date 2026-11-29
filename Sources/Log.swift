import Foundation

// What the menu shows: requests waiting for their window, and the record of past ones. Names only,
// never a value. Both live in the data directory, which is the user's own and writable: the menu
// shows them, and nothing decides by them.

struct LogEntry: Codable, Equatable {
    var time: String      // ISO 8601
    var who: String       // the agent's session, or the program the secrets are for, or the caller
    var verb: String
    var what: [String]    // "Private › github · password"
    var outcome: String   // waiting, approved, denied, timed out, failed
    var reason: String? = nil   // the agent's word: for the menu's Waiting list only, never written to the log
}

let logLimit = 512 * 1024
let logKeep = 500

/// The request as the menu says it, from what the window shows.
func entry(_ m: PanelModel, verb: String, outcome: String, now: Date = Date()) -> LogEntry {
    let agent = m.tree.last { $0.strong && $0.session != nil }?.session
    let who = agent ?? m.tree.last { $0.strong }?.name ?? m.tree.last?.name ?? "unknown"
    let what = m.groups.flatMap { g in g.rows.map { ([g.place, $0.item].filter { !$0.isEmpty }.joined(separator: " › ")) + ($0.field.isEmpty ? "" : " · " + $0.field) } }
    return LogEntry(time: ISO8601DateFormatter().string(from: now), who: clean(who), verb: verb, what: what, outcome: outcome, reason: m.reason)
}

func logFile() throws -> URL { try dataDir().appendingPathComponent("log.jsonl") }

/// Appends one line; past logLimit, keeps the last logKeep lines.
func appendLog(_ e: LogEntry) {
    var e = e
    e.reason = nil   // the log keeps names and outcomes only
    guard let url = try? logFile(), var line = try? JSONEncoder().encode(e) else { return }
    line.append(0x0A)
    var data = (try? Data(contentsOf: url)) ?? Data()
    data.append(line)
    if data.count > logLimit {
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true).suffix(logKeep)
        data = Data(lines.joined(separator: [0x0A])) + Data([0x0A])
    }
    try? writeFile(url, data)
}

/// The last n entries, newest first. A line that does not parse is skipped.
func readLog(last n: Int) -> [LogEntry] {
    guard let url = try? logFile(), let data = try? Data(contentsOf: url) else { return [] }
    let dec = JSONDecoder()
    return data.split(separator: 0x0A).suffix(n).reversed().compactMap { try? dec.decode(LogEntry.self, from: Data($0)) }
}

// MARK: waiting

func queueDir() throws -> URL {
    let d = try dataDir().appendingPathComponent("queue")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return d
}

/// Says this request is waiting; removed when the process ends (unqueue), or seen as stale by its pid.
func enqueue(_ e: LogEntry) {
    guard let d = try? queueDir(), let data = try? JSONEncoder().encode(e) else { return }
    try? writeFile(d.appendingPathComponent("\(getpid()).json"), data)
}

func unqueue() {
    guard let d = try? queueDir() else { return }
    unlink(d.appendingPathComponent("\(getpid()).json").path)
}

/// Requests waiting now, oldest first.
func waiting(alive: (pid_t) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) -> [LogEntry] { waiters(alive: alive).map(\.entry) }

/// Each waiting request and its process (the file's name), oldest first. A file whose process is gone is removed.
func waiters(alive: (pid_t) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) -> [(pid: pid_t, entry: LogEntry)] {
    guard let d = try? queueDir(), let names = try? FileManager.default.contentsOfDirectory(atPath: d.path) else { return [] }
    var out: [(pid: pid_t, entry: LogEntry)] = []
    for n in names where n.hasSuffix(".json") {
        let url = d.appendingPathComponent(n)
        guard let pid = pid_t(n.dropLast(5)), alive(pid) else { unlink(url.path); continue }
        if let data = try? Data(contentsOf: url), let e = try? JSONDecoder().decode(LogEntry.self, from: data) { out.append((pid, e)) }
    }
    return out.sorted { ($0.entry.time, $0.pid) < ($1.entry.time, $1.pid) }
}

// MARK: services

struct ServiceAnswer: Equatable {
    var out: String
    var action: String?   // what the menu may offer, e.g. "connect"; sent back as {"req":{"op":"<action>"}}
}

/// What a service says of itself: a socket in providers/ that answers {"req":{"op":"status"}} with one
/// line, {"out":"<a few words>"}, and may add "action". Nil if it does not answer.
func serviceStatus(_ socket: String, timeout: TimeInterval = 0.5) -> String? { serviceAsk(socket, "status", timeout: timeout)?.out }

/// One request to a service, one answer. The menu sends an action only when it is clicked.
func serviceAsk(_ socket: String, _ op: String, timeout: TimeInterval = 0.5) -> ServiceAnswer? {
    guard op.allSatisfy({ $0.isLetter }) else { return nil }
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))   // a service that hangs up kills nothing
    var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let path = Array(socket.utf8)
    guard path.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &addr.sun_path) { b in for (i, c) in path.enumerated() { b[i] = c } }
    let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard ok == 0 else { return nil }
    let ask = Array("{\"req\":{\"op\":\"\(op)\"}}\n".utf8)
    guard write(fd, ask, ask.count) == ask.count else { return nil }
    var buf = [UInt8](repeating: 0, count: 4096), got = 0
    while got < buf.count {
        let n = read(fd, &buf[got], buf.count - got)
        if n <= 0 { break }
        got += n
        if buf[..<got].contains(0x0A) { break }
    }
    guard let line = buf[..<got].split(separator: 0x0A).first,
          let d = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { return nil }
    let action = (d["action"] as? String).map { clean($0, max: 20) }.flatMap { $0.allSatisfy(\.isLetter) && !$0.isEmpty ? $0 : nil }
    if let s = d["out"] as? String { return ServiceAnswer(out: clean(s, max: 40), action: action) }
    if let e = d["error"] as? String { return ServiceAnswer(out: clean(e, max: 40)) }
    return nil
}

struct Service {
    var name: String
    var socket: String
    var status: String
    var action: String?
}

/// Each service: its name (the socket's, without .sock) and what it says, or "not running".
func services() -> [Service] {
    guard let d = try? dataDir().appendingPathComponent("providers"),
          let names = try? FileManager.default.contentsOfDirectory(atPath: d.path) else { return [] }
    return names.filter { $0.hasSuffix(".sock") }.sorted().map { n in
        let p = d.appendingPathComponent(n).path, a = serviceAsk(p, "status")
        return Service(name: clean(String(n.dropLast(5)), max: 30), socket: p, status: a?.out ?? "not running", action: a?.action)
    }
}
