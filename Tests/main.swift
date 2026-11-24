import Foundation

let args = CommandLine.arguments
if args.count > 1 && args[1] == "selftest" { exit(runSelfTests()) }
if args.count > 2 && args[1] == "render" { exit(renderAll(to: args[2])) }
if args.count > 2 && args[1] == "spawn" {   // a caller that is not a shell: runs the rest as its child
    let p = Process()
    p.executableURL = URL(fileURLWithPath: args[2])
    p.arguments = Array(args[3...])
    try! p.run()
    p.waitUntilExit()
    exit(p.terminationStatus)
}
if args.count > 1 && args[1] == "probe" {
    let c = resolveCaller()
    print("verified=\(c.verified)" + (c.verified ? " name=\(c.name) chain=" + c.chain.map { [$0.name, $0.session ?? $0.script ?? "", $0.place ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }.joined(separator: " > ") : ""))
    exit(0)
}
exit(runCLI(args))
