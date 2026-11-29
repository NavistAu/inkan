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
/// is the user's own and writable: its name is only a label, read for a process that is Claude Code.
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
    var injectable = false     // not protected from code put into it: its signature says nothing of what it runs
    var child = getpid()       // the Inkan process it started: this one, or the agent's client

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

@_silgen_name("csops") private func csops(_ pid: pid_t, _ op: UInt32, _ out: UnsafeMutableRawPointer, _ size: Int) -> Int32
@_silgen_name("csops_audittoken") private func csops_audittoken(_ pid: pid_t, _ op: UInt32, _ out: UnsafeMutableRawPointer, _ size: Int, _ token: UnsafeMutablePointer<audit_token_t>) -> Int32

/// The entitlements that let other code into a hardened program.
let openDoors = ["com.apple.security.get-task-allow", "com.apple.security.cs.allow-dyld-environment-variables", "com.apple.security.cs.disable-library-validation"]

/// True if code could have been put into the running program (DYLD_INSERT_LIBRARIES, a library,
/// a debugger): it has no hardened runtime, or an entitlement undoes it. Unreadable counts as true.
/// With an audit token, the process is held by it, and a reused pid is not mistaken for it.
func injectable(pid: pid_t, token: audit_token_t? = nil) -> Bool {
    var flags: UInt32 = 0, t = token ?? audit_token_t()
    let runtime: UInt32 = 0x10000, taskAllow: UInt32 = 0x4, debugged: UInt32 = 0x1000_0000   // CS_RUNTIME, CS_GET_TASK_ALLOW, CS_DEBUGGED
    let read = token == nil ? csops(pid, 0, &flags, 4) : csops_audittoken(pid, 0, &flags, 4, &t)
    guard read == 0, flags & runtime != 0, flags & (taskAllow | debugged) == 0 else { return true }
    var code: SecCode?, stat: SecStaticCode?, info: CFDictionary?
    let guest: [CFString: Any] = token.map { [kSecGuestAttributeAudit: $0.data] } ?? [kSecGuestAttributePid: pid]
    guard SecCodeCopyGuestWithAttributes(nil, guest as CFDictionary, [], &code) == errSecSuccess, let code,
          SecCodeCheckValidity(code, [], nil) == errSecSuccess,   // ties the file read below to what runs
          SecCodeCopyStaticCode(code, [], &stat) == errSecSuccess, let stat,
          SecCodeCopySigningInformation(stat, SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation), &info) == errSecSuccess,
          let d = info as? [String: Any] else { return true }
    let ent = d[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
    if ent == nil, d[kSecCodeInfoEntitlements as String] != nil { return true }
    return openDoors.contains { ent?[$0] != nil && ent?[$0] as? Bool != false }
}

/// The requirement that names the code the caller runs now: its designated requirement, which
/// for an ad hoc signature is that exact build. Nil for a caller nothing can be tied to.
func requirement(of c: Caller) -> String? {
    var code: SecCode?, stat: SecStaticCode?, req: SecRequirement?, text: CFString?
    guard c.verified, !c.runsScripts, !c.injectable, case .valid = c.signature,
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
    guard c.verified, !c.runsScripts, !c.injectable, SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req,
          SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: c.pid] as CFDictionary, [], &code) == errSecSuccess, let code,
          SecCodeCheckValidity(code, [], req) == errSecSuccess else { return false }
    return stillThere(c)
}

/// The kernel counts a process's execs (idversion), and gives a child the count its parent had
/// when it started it. A parent that has exec'd since is not the program that asked: it could
/// have started us, then become the trusted one. Unreadable counts as swapped.
func swapped(parent: pid_t, child: pid_t = getpid()) -> Bool {
    guard let me = uniqueInfo(child), let p = uniqueInfo(parent) else { return true }
    return me[24..<32] != p[16..<24] || me[36..<40] != p[32..<36]
}

/// proc_uniqidentifierinfo, private: uuid 16, uniqueid 8, puniqueid 8, idversion 4, orig_ppidversion 4, reserved 16.
private func uniqueInfo(_ pid: pid_t) -> [UInt8]? {
    var b = [UInt8](repeating: 0, count: 56)
    return proc_pidinfo(pid, 17, 0, &b, 56) == 56 ? b : nil
}

/// The kernel's count of a pid's uses, as an audit token carries it: tells a process from a later one with its pid.
func pidVersion(_ pid: pid_t) -> UInt32? { uniqueInfo(pid).map { $0[32..<36].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } } }

/// A process's parent: getppid for this one, the kernel's word for another.
func parent(of child: pid_t) -> pid_t? { child == getpid() ? getppid() : procInfo(child)?.ppid }

let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "env"]
let interpreters: Set<String> = ["python", "pythonw", "node", "nodejs", "deno", "bun", "ruby", "perl", "php", "lua", "luajit", "osascript",
                                 "java", "pwsh", "powershell", "tclsh", "wish", "rscript", "swift",
                                 // Not interpreters, but they run what they are told to.
                                 "make", "gmake", "ninja", "xargs", "find", "git", "ssh", "awk", "gawk", "expect", "script", "nohup", "open", "sudo",
                                 "time", "nice", "timeout", "uv", "uvx", "npm", "npx", "just", "task", "go", "cargo", "launchctl", "lldb", "gdb"]

/// True if the program at path runs scripts: a shell or an interpreter. The kernel shows
/// only the interpreter for `python3 script.py`, so such a caller's identity says nothing
/// about the script. Matched by the resolved executable's name, case-insensitively and
/// without a version suffix (python3.12, Python in Python.app, node22), never by prefix.
/// A renamed one is not recognised, but most can load code, and are then `injectable`.
func runsScripts(_ path: String) -> Bool {
    let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().lastPathComponent.lowercased()
    for name in [real, URL(fileURLWithPath: path).lastPathComponent.lowercased()] {
        let base = String(name.reversed().drop { "0123456789._-".contains($0) }.reversed())
        let freeThreaded = name.hasPrefix("python") && name.hasSuffix("t") && name.dropFirst(6).dropLast().allSatisfy { "0123456789.".contains($0) }
        if freeThreaded || shells.contains(name) || shells.contains(base) || interpreters.contains(base) { return true }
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

/// Agent harnesses, known by how their makers sign them. A new harness needs only its row.
let harnesses: [(name: String, identifier: String, team: String)] = [
    ("claude", "com.anthropic.claude-code", "Q6L2SF6YDW"),
    ("codex", "codex", "2DC432GLL2"),
    ("agy", "cli", "EQHXZ8M8AV"),
]

/// The harness a process is, as its maker signed it; nil for anything else.
func harness(pid: pid_t) -> String? {
    var code: SecCode?
    guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let code else { return nil }
    return harnesses.first { h in
        var req: SecRequirement?
        let text = "anchor apple generic and identifier \"\(h.identifier)\" and certificate leaf[subject.OU] = \(h.team)"
        return SecRequirementCreateWithString(text as CFString, [], &req) == errSecSuccess && SecCodeCheckValidity(code, [], req) == errSecSuccess
    }?.name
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
            if let h = harness(pid: p) {   // an agent, by its signature: Claude Code's executable is named by version
                // Claude Code's session file names the session; without one (another harness, or a settings folder of
                // its own) the agent is still an agent, named by its harness and the folder it works in.
                let agent = h == "claude" ? agentSession(pid: p, start: info.start) : nil
                link = ChainLink(name: h, path: path, interpreter: false, session: agent?.name ?? h,
                                 place: agent?.place ?? folder(p).map { clean(displayPath($0)) })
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

/// Resolves the parent of child: of this process, or of the agent's client. Call it first thing, before anything slow.
func resolveCaller(child: pid_t = getpid()) -> Caller {
    var unknown = Caller.unknown
    unknown.child = child
    guard let pid = parent(of: child) else { return unknown }
    unknown.pid = pid
    guard pid > 1, let info = procInfo(pid), let path = procPath(pid) else { return unknown }
    let sig = checkSignature(pid: pid)
    let open = injectable(pid: pid)
    let links = chain(from: pid)
    // Still the same process after all that? A parent that exited has been replaced by launchd.
    guard parent(of: child) == pid, procInfo(pid)?.start == info.start, !swapped(parent: pid, child: child) else { return unknown }
    return Caller(pid: pid, start: info.start, path: path, signature: sig, chain: links, verified: true, runsScripts: inkan.runsScripts(path), injectable: open, child: child)
}

/// False once the caller has exited (the parent is then launchd) or been replaced.
func stillThere(_ c: Caller) -> Bool {
    parent(of: c.child) == c.pid && (!c.verified || (procInfo(c.pid)?.start == c.start && !swapped(parent: c.pid, child: c.child)))
}
