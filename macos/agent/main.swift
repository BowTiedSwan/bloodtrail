import Foundation

let help = """
Usage: bt-agent COMMAND [--json]
  status                       CPU, memory, swap and disk with sample age
  cpu | memory [--top N]       system metric, or top N processes (1...50)
  disk                         free and total bytes
  app --app NAME [--top N]     match process or app name, including helpers
  network [--app NAME] [--top N] [--addresses]   established TCP by process
  history [--last 30m]         aggregate history (1...60 minutes)
  diagnose                     threshold checks on one sample
  serve                        collect totals every two seconds until stopped
  mcp [--allow-addresses]      read-only MCP server over stdio
Query output is JSON by default. Names are case-insensitive substrings.
"""

func cli(_ command: String, _ options: [String]) throws -> JSON {
    var args = JSON()
    var flags = options.makeIterator()
    var seen = Set<String>()
    while let flag = flags.next() {
        guard seen.insert(flag).inserted else { throw Failure("Duplicate option: \(flag)") }
        switch flag {
        case "--json": continue
        case "--top":
            guard let text = flags.next(), let n = Int(text) else { throw Failure("Expected --top N") }
            args["limit"] = n
        case "--app":
            guard let text = flags.next(), !text.hasPrefix("--") else { throw Failure("Expected --app NAME") }
            args["app"] = text
        case "--addresses": args["include_addresses"] = true
        case "--last":
            guard let text = flags.next(), text.last == "m", let n = Int(text.dropLast())
            else { throw Failure("Expected --last 1m through 60m") }
            args["minutes"] = n
        default: throw Failure("Unknown option: \(flag)")
        }
    }
    let query: Query
    switch command {
    case "status": query = .status
    case "cpu", "memory":
        if args.isEmpty {
            if command == "memory" { return memory() }
            return agentStatus().filter { !$0.key.hasPrefix("memory") && !$0.key.hasPrefix("disk") && !$0.key.hasPrefix("swap") }
        }
        query = .top
        args["sort"] = command
    case "disk" where args.isEmpty: return disk()
    case "app": query = .app
    case "network": query = .network
    case "history": query = .history
    case "diagnose": query = .diagnose
    default: throw Failure(help)
    }
    try query.validate(args)
    return try query.run(args)
}

signal(SIGPIPE, SIG_IGN)
let argv = Array(CommandLine.arguments.dropFirst())
do {
    switch argv {
    case [], ["-h"], ["--help"]: print(help)
    case ["serve"]:
        guard Collector().start() else { throw Failure("Collector already running or private socket unavailable") }
        print("ready")
        fflush(stdout)
        dispatchMain()
    case ["mcp"], ["mcp", "--allow-addresses"]: runMCP(allowAddresses: argv.count == 2)
    default:
        let result = try cli(argv[0], Array(argv.dropFirst()))
        print(String(decoding: try encode(result), as: UTF8.self))
    }
} catch {
    fputs("\(error)\n", stderr)
    exit(1)
}
