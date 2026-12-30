import Foundation

typealias JSON = [String: Any]
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func encode(_ object: JSON) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
}

func millis() -> Int { Int(Date().timeIntervalSince1970 * 1000) }
func rounded(_ n: Double) -> Double { (n * 100).rounded() / 100 }

struct Ticks {
    let total, idle: UInt64
    let time = ProcessInfo.processInfo.systemUptime

    init?() {
        var t: UInt64 = 0, i: UInt64 = 0
        guard cpu_ticks(&t, &i) == 1 else { return nil }
        idle = i
        total = t
    }

    func delta(from old: Ticks) -> UInt64? {
        guard total > old.total, idle >= old.idle, idle - old.idle <= total - old.total else { return nil }
        return total - old.total
    }
}

func memory() -> JSON {
    var total: UInt64 = 0, used: UInt64 = 0
    let ok = bt_memory(&total, &used) == 1
    let pressure: [Int32: String] = [1: "normal", 2: "warning", 4: "critical"]
    let swap = swap_used()
    return ["memory_used_bytes": ok ? used as Any : NSNull(),
            "memory_total_bytes": ok ? total as Any : NSNull(),
            "memory_pressure": pressure[pressure_level()] as Any,
            "swap_used_bytes": swap >= 0 ? swap as Any : NSNull()]
}

func disk() -> JSON {
    var free: UInt64 = 0, total: UInt64 = 0
    let ok = bt_disk(&free, &total) == 1
    return ["disk_free_bytes": ok ? free as Any : NSNull(),
            "disk_total_bytes": ok ? total as Any : NSNull()]
}

func snapshot(from old: Ticks?, to now: Ticks?) -> JSON {
    var result = memory().merging(disk()) { a, _ in a }
    result["sampled_at_ms"] = millis()
    result["cpu_percent"] = NSNull()
    result["cpu_window_ms"] = NSNull()
    if let old, let now, let total = now.delta(from: old) {
        result["cpu_percent"] = rounded(100 * (1 - Double(now.idle - old.idle) / Double(total)))
        result["cpu_window_ms"] = Int((now.time - old.time) * 1000)
    }
    return result
}

private struct Process {
    let pid: UInt32
    let started, ticks, bytes: UInt64
    let name: String

    func appName() -> String {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = Int(bt_path(pid, &buffer, buffer.count))
        let path = String(decoding: buffer.prefix(n), as: UTF8.self)
        // Include helpers under the outermost app bundle without returning paths.
        if let end = path.range(of: ".app/") {
            return path[..<end.lowerBound].split(separator: "/").last.map(String.init) ?? name
        }
        return path.split(separator: "/").last.map(String.init) ?? name
    }
}

private func processes() throws -> [UInt32: Process] {
    var words = [UInt64](repeating: 0, count: 4096 * 9)
    var n = Int(bt_procs(&words, words.count))
    if n > 4096 && n <= 100_000 {
        words = Array(repeating: 0, count: (n + 64) * 9)
        n = Int(bt_procs(&words, words.count))
    }
    guard n > 0, n <= words.count / 9 else { throw Failure("Process list unavailable") }
    var result = [UInt32: Process]()
    for i in stride(from: 0, to: n * 9, by: 9) {
        guard words[i+2] == getuid(), words[i+6] != 0 else { continue }
        let pid = UInt32(words[i])
        let name = words[(i+7)...(i+8)].withUnsafeBytes {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        result[pid] = Process(pid: pid, started: words[i+3], ticks: words[i+4], bytes: words[i+5], name: name)
    }
    return result
}

func ranked(sort: String, limit: Int, app: String? = nil) throws -> JSON {
    let needsCPU = sort == "cpu" || app != nil
    let before = needsCPU ? try processes() : [:]
    let start = ProcessInfo.processInfo.systemUptime
    if needsCPU { usleep(250_000) }
    let current = try processes()
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    // mac.m reports per-process CPU time in 100 ns units.
    let capacity = elapsed * 10_000_000 * Double(ProcessInfo.processInfo.activeProcessorCount)
    var rows = [(Process, Double?, String?)]()
    for p in current.values {
        let bundle = app == nil ? nil : p.appName()
        if let app, bundle?.localizedCaseInsensitiveContains(app) != true,
           !p.name.localizedCaseInsensitiveContains(app) { continue }
        var cpu: Double?
        if let old = before[p.pid], old.started == p.started, p.ticks >= old.ticks, capacity > 0 {
            cpu = rounded(min(100, 100 * Double(p.ticks - old.ticks) / capacity))
        }
        if sort == "cpu" && cpu == nil { continue }
        rows.append((p, cpu, bundle))
    }
    rows.sort {
        if sort == "cpu", $0.1 != $1.1 { return ($0.1 ?? 0) > ($1.1 ?? 0) }
        return $0.0.bytes == $1.0.bytes ? $0.0.pid < $1.0.pid : $0.0.bytes > $1.0.bytes
    }
    let entries: [JSON] = rows.prefix(limit).map { p, cpu, bundle in
        var entry: JSON = ["pid": p.pid, "process": p.name, "app": bundle ?? p.appName(),
                           "footprint_bytes": p.bytes]
        if needsCPU { entry["cpu_percent"] = cpu as Any }
        return entry
    }
    var answer: JSON = ["processes": entries, "matched": rows.count, "sampled_at_ms": millis()]
    if needsCPU { answer["cpu_window_ms"] = Int(elapsed * 1000) }
    return answer
}

func connections(app: String?, limit: Int, addresses: Bool) throws -> JSON {
    var buffer = [UInt8](repeating: 0, count: 20 * 4096)
    var rows = [(Int, JSON)]()
    var denied = 0, checked = 0, truncated = false
    for p in try processes().values {
        let name = p.appName()
        if let app, !name.localizedCaseInsensitiveContains(app),
           !p.name.localizedCaseInsensitiveContains(app) { continue }
        let count = Int(bt_tcp(p.pid, &buffer, buffer.count))
        guard count >= 0 else { denied += 1; continue }
        checked += 1
        guard count > 0 else { continue }
        if count == buffer.count / 20 { truncated = true }
        var row: JSON = ["pid": p.pid, "app": name, "established": count]
        if addresses {
            var peers = [JSON]()
            for i in 0..<min(count, limit) {
                let offset = i * 20
                let family = buffer[offset] == 4 ? AF_INET : AF_INET6
                var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                let valid = buffer.withUnsafeBytes {
                    inet_ntop(family, $0.baseAddress! + offset + 4, &text, socklen_t(INET6_ADDRSTRLEN)) != nil
                }
                if valid {
                    peers.append(["address": String(cString: text),
                                  "port": Int(buffer[offset+2]) * 256 + Int(buffer[offset+3])])
                }
            }
            row["peers"] = peers
            if count > limit { truncated = true }
        }
        rows.append((count, row))
    }
    rows.sort { $0.0 > $1.0 }
    return ["sampled_at_ms": millis(), "processes": rows.prefix(limit).map(\.1),
            "checked": checked, "denied": denied, "truncated": truncated || rows.count > limit]
}
