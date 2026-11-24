import Darwin
import Foundation
import Security

// Who is asking, as far as the helper can establish itself. In the one-shot
// model the caller is this process's parent, so its identity is there to inspect.
// The parent is resolved once, at the start; if it exits, changes or cannot be
// checked, the caller is unverified and the request is treated as Full.

enum Signature: Equatable {
    case valid(cdhash: String, adHoc: Bool, team: String?)
    case invalid(String)
    case unchecked
}

struct ChainLink: Equatable {
    var name: String
    var path: String
    var interpreter: Bool
    var session: String? = nil   // an agent's session name, e.g. "demo-app-21"
    var place: String? = nil     // the folder that session, or a shell, works in
    var script: String? = nil    // the script a shell or interpreter runs
}

/// The Claude Code session a process is, from the file Claude Code keeps per process. The
/// start time must match, so that a reused pid is not given a dead session's name. The file
/// is the user's own and writable: it says which agent, and is not a check of one.
func agentSession(pid: pid_t, start: UInt64, home: String = NSHomeDirectory()) -> (name: String, place: String)? {
    struct S: Decodable { var pid: Int32; var name: String?; var cwd: String?; var procStart: String }
    guard let d = FileManager.default.contents(atPath: "\(home)/.claude/sessions/\(pid).json"), let s = try? JSONDecoder().decode(S.self, from: d),
          s.pid == pid else { return nil }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    guard let began = f.date(from: s.procStart), abs(began.timeIntervalSince1970 - Double(start) / 1_000_000) < 2 else { return nil }
    return (clean(s.name ?? "unnamed"), clean(displayPath(s.cwd ?? "")))
}

struct Caller: Equatable {
    var pid: pid_t
    var start: UInt64          // process start, microseconds: tells a pid from its reuse
    var path: String?
    var signature: Signature
    var chain: [ChainLink]     // outermost first, ending with the caller itself
    var verified: Bool
    var runsScripts = false    // a shell or interpreter: what it runs cannot be checked

    var name: String { path.map { clean(($0 as NSString).lastPathComponent) } ?? "unknown program" }
    static let unknown = Caller(pid: 0, start: 0, path: nil, signature: .unchecked, chain: [], verified: false)
}

func procInfo(_ pid: pid_t) -> (ppid: pid_t, start: UInt64)? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return (pid_t(info.pbi_ppid), info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
}

func checkSignature(pid: pid_t) -> Signature {
    var code: SecCode?
    guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let code else { return .unchecked }
    let status = SecCodeCheckValidity(code, [], nil)
    guard status == errSecSuccess else {
        return .invalid(status == errSecCSUnsigned ? "not signed" : "signature does not validate (\(status))")
    }
    var staticCode: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
          SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let d = info as? [String: Any], let unique = d[kSecCodeInfoUnique as String] as? Data
    else { return .unchecked }
    let flags = (d[kSecCodeInfoFlags as String] as? UInt32) ?? 0
    return .valid(cdhash: hex(unique), adHoc: flags & SecCodeSignatureFlags.adhoc.rawValue != 0, team: d[kSecCodeInfoTeamIdentifier as String] as? String)
}

/// The requirement that names the code the caller runs now: its designated requirement, which
/// for an ad hoc signature is that exact build. Nil for a caller nothing can be tied to.
func requirement(of c: Caller) -> String? {
    var code: SecCode?, stat: SecStaticCode?, req: SecRequirement?, text: CFString?
    guard c.verified, !c.runsScripts, case .valid = c.signature,
          SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: c.pid] as CFDictionary, [], &code) == errSecSuccess, let code,
          SecCodeCopyStaticCode(code, [], &stat) == errSecSuccess, let stat,
          SecCodeCopyDesignatedRequirement(stat, [], &req) == errSecSuccess, let req,
          SecRequirementCopyString(req, [], &text) == errSecSuccess, let text,
          meets(c, text as String) else { return nil }
    return text as String
}

/// True only if the caller is verified and the code it runs meets the requirement.
func meets(_ c: Caller, _ requirement: String) -> Bool {
    var code: SecCode?, req: SecRequirement?
    guard c.verified, !c.runsScripts, SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req,
          SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: c.pid] as CFDictionary, [], &code) == errSecSuccess, let code,
          SecCodeCheckValidity(code, [], req) == errSecSuccess else { return false }
    return stillThere(c) && !swapped(parent: c.pid)
}

/// The kernel counts a process's execs (idversion), and gives a child the count its parent had
/// when it started it. A parent that has exec'd since is not the program that asked: it could
/// have started us, then become the trusted one. Unreadable counts as swapped.
func swapped(parent: pid_t) -> Bool {
    // proc_uniqidentifierinfo, private: uuid 16, uniqueid 8, puniqueid 8, idversion 4, orig_ppidversion 4, reserved 16.
    func info(_ pid: pid_t) -> [UInt8]? {
        var b = [UInt8](repeating: 0, count: 56)
        return proc_pidinfo(pid, 17, 0, &b, 56) == 56 ? b : nil
    }
    guard let me = info(getpid()), let p = info(parent) else { return true }
    return me[24..<32] != p[16..<24] || me[36..<40] != p[32..<36]
}

let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "env"]
let interpreters: Set<String> = ["python", "pythonw", "node", "nodejs", "deno", "bun", "ruby", "perl", "php", "lua", "luajit", "osascript",
                                 "java", "pwsh", "powershell", "tclsh", "wish", "rscript", "swift"]

/// True if the program at path runs scripts: a shell or an interpreter. The kernel shows
/// only the interpreter for `python3 script.py`, so such a caller's identity says nothing
/// about the script. Matched by the resolved executable's name, case-insensitively and
/// without a version suffix (python3.12, Python in Python.app, node22), never by prefix.
/// Remaining limit: a renamed or copied interpreter is not recognised.
func runsScripts(_ path: String) -> Bool {
    let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().lastPathComponent.lowercased()
    for name in [real, URL(fileURLWithPath: path).lastPathComponent.lowercased()] {
        let base = String(name.reversed().drop { "0123456789._-".contains($0) }.reversed())
        if shells.contains(name) || shells.contains(base) || interpreters.contains(base) { return true }
    }
    return false
}

func isInterpreter(_ name: String) -> Bool { runsScripts("/x/" + name) }

/// The parent and start time of any process, other users' too (login is root's).
func parentInfo(_ pid: pid_t) -> (ppid: pid_t, start: UInt64)? {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let t = info.kp_proc.p_un.__p_starttime
    return (info.kp_eproc.e_ppid, UInt64(t.tv_sec) * 1_000_000 + UInt64(t.tv_usec))
}

func folder(_ pid: pid_t) -> String? {
    var v = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, size) == size else { return nil }
    return withUnsafeBytes(of: &v.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
}

/// The script a shell or interpreter runs: its first argument, only if that names a file. No
/// other argument is ever read out: they can hold secrets.
func scriptName(_ pid: pid_t) -> String? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
    let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
    // argc, the executable's path, padding, then the arguments.
    var parts = buf[4..<size].split(separator: 0, maxSplits: 3, omittingEmptySubsequences: true)
    guard argc > 1, parts.count >= 3 else { return nil }
    parts.removeFirst(2)
    let arg = String(decoding: parts[0], as: UTF8.self)
    guard !arg.hasPrefix("-") else { return nil }
    let path = arg.hasPrefix("/") ? arg : (folder(pid) ?? "") + "/" + arg
    return FileManager.default.fileExists(atPath: path) ? clean((path as NSString).lastPathComponent) : nil
}

/// The process chain from pid upwards, outermost first. A shell shows its script, or the
/// folder it is in; login and env, which only start other programs, are left out.
func chain(from pid: pid_t) -> [ChainLink] {
    var links: [ChainLink] = []
    var p = pid
    for _ in 0..<24 {
        guard p > 1, let info = parentInfo(p) else { break }
        if let path = procPath(p) {
            let name = (path as NSString).lastPathComponent
            var link = ChainLink(name: clean(name), path: path, interpreter: runsScripts(path))
            if let agent = agentSession(pid: p, start: info.start) {   // its executable is named by version
                link = ChainLink(name: "claude", path: path, interpreter: false, session: agent.name, place: agent.place)
            } else if link.interpreter {
                link.script = scriptName(p)
                if link.script == nil, shells.contains(name) { link.place = folder(p).map { clean(displayPath($0)) } }
            }
            if name != "login" && name != "env" { links.append(link) }
        }
        p = info.ppid
    }
    return links.reversed()
}

/// Resolves the parent. Call it first thing, before anything slow.
func resolveCaller() -> Caller {
    let pid = getppid()
    var unknown = Caller.unknown
    unknown.pid = pid
    guard pid > 1, let info = procInfo(pid), let path = procPath(pid) else { return unknown }
    let sig = checkSignature(pid: pid)
    let links = chain(from: pid)
    // Still the same process after all that? A parent that exited has been replaced by launchd.
    guard getppid() == pid, procInfo(pid)?.start == info.start, !swapped(parent: pid) else { return unknown }
    return Caller(pid: pid, start: info.start, path: path, signature: sig, chain: links, verified: true, runsScripts: inkan.runsScripts(path))
}

/// False once the caller has exited (the parent is then launchd) or been replaced.
func stillThere(_ c: Caller) -> Bool {
    getppid() == c.pid && (!c.verified || procInfo(c.pid)?.start == c.start)
}
