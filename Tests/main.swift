import Foundation

let args = CommandLine.arguments
if args.count > 1 && args[1] == "selftest" { exit(runSelfTests()) }
exit(runCLI(args))
