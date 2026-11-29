import Foundation

let args = CommandLine.arguments
if args.count > 1 && args[1] == "selftest" { exit(runSelfTests()) }
if args.count > 1 && args[1] == "fuzz" { exit(runFuzz(seconds: args.count > 2 ? Double(args[2]) ?? 30 : 30, seed: args.count > 3 ? UInt64(args[3]) : nil)) }
if args.count > 2 && args[1] == "render" { exit(renderAll(to: args[2])) }
if args.count > 2 && args[1] == "spawn" {   // a caller that is not a shell: runs the rest as its child
    let p = Process()
    p.executableURL = URL(fileURLWithPath: args[2])
    p.arguments = Array(args[3...])
    try! p.run()
    p.waitUntilExit()
    exit(p.terminationStatus)
}
if args.count > 3 && args[1] == "swap" {   // starts the rest as its child, then becomes args[2], as an impostor would
    var pid: pid_t = 0
    var argv: [UnsafeMutablePointer<CChar>?] = args[3...].map { strdup($0) } + [nil]
    posix_spawn(&pid, args[3], nil, nil, &argv, environ)
    usleep(UInt32(ProcessInfo.processInfo.environment["INKAN_SWAP_DELAY"] ?? "") ?? 0)   // microseconds: lets the child resolve us first
    var next: [UnsafeMutablePointer<CChar>?] = [strdup(args[2]), strdup("nap"), nil]
    execv(args[2], &next)
    exit(1)
}
if args.count > 1 && args[1] == "ask" { print(askAgentToShow().map { "agent \($0)" } ?? "no agent"); exit(0) }   // as the menu asks
if args.count > 1 && args[1] == "nap" { sleep(2); exit(0) }
if args.count > 1 && args[1] == "meets" {   // resolves its parent at once, asks again after the parent has had time to become another program
    let c = resolveCaller()
    let r = requirement(of: c)
    usleep(900_000)
    print("verified=\(c.verified) required=\(r != nil) meets=\(r.map { meets(c, $0) } ?? false)")
    exit(0)
}
if args.count > 1 && args[1] == "probe" {
    if args.count > 2 { usleep(500_000) }
    let c = resolveCaller()
    print("verified=\(c.verified)" + (c.verified ? " name=\(c.name) chain=" + c.chain.map { [$0.name, $0.session ?? $0.script ?? "", $0.place ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }.joined(separator: " > ") : ""))
    exit(0)
}
exit(runCLI(args))
