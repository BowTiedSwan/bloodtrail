import Foundation

// Only aggregate readings cross this per-user socket. One request byte:
// 0 for the latest sample, 1...60 for that many minutes of history.
private let directory = ProcessInfo.processInfo.environment["BT_AGENT_DIR"]
    ?? NSTemporaryDirectory() + "bloodtrail-agent"

private func sendAll(_ data: Data, to fd: Int32) -> Bool {
    data.withUnsafeBytes { bytes in
        var sent = 0
        while sent < bytes.count {
            let n = write(fd, bytes.baseAddress! + sent, bytes.count - sent)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

private func request(_ minutes: Int) -> JSON? {
    let fd = local_connect(directory)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    guard sendAll(Data([UInt8(minutes)]), to: fd) else { return nil }
    var bytes = Data()
    var block = [UInt8](repeating: 0, count: 8192)
    while bytes.count < 128 * 1024 {
        let n = read(fd, &block, block.count)
        if n < 0 && errno == EINTR { continue }
        if n < 0 { return nil }
        if n == 0 { return try? JSONSerialization.jsonObject(with: bytes) as? JSON }
        bytes.append(contentsOf: block.prefix(n))
    }
    return nil
}

func agentStatus() -> JSON {
    if var cached = request(0), let time = cached["sampled_at_ms"] as? Int {
        let age = millis() - time
        if (0...6000).contains(age) {
            cached["source"] = "collector"
            cached["sample_age_ms"] = age
            return cached
        }
    }
    let old = Ticks()
    usleep(250_000)
    var result = snapshot(from: old, to: Ticks())
    result["source"] = "direct"
    result["sample_age_ms"] = 0
    return result
}

func agentHistory(_ minutes: Int) -> JSON {
    request(minutes) ?? ["samples": [], "available": false, "reason": "Start bt-agent serve or mcp first"]
}

private struct Point {
    let time: Int
    let data: JSON
}

// Aggregate only observations that actually exist. Gaps (including sleep) stay empty.
private func summarize(_ points: [Point], minutes: Int) -> JSON {
    let now = millis()
    let recent = points.filter { $0.time >= now - minutes * 60_000 && $0.time <= now }
    let groups = Dictionary(grouping: recent) { (now - $0.time) / 60_000 }
    let samples: [JSON] = groups.keys.sorted(by: >).compactMap { key in
        guard let group = groups[key], let last = group.last else { return nil }
        let cpu = group.compactMap { $0.data["cpu_percent"] as? Double }
        let ram = group.compactMap { $0.data["memory_used_bytes"] as? UInt64 }
        let free = group.compactMap { $0.data["disk_free_bytes"] as? UInt64 }
        return ["end_ms": last.time, "count": group.count, "cpu_peak_percent": cpu.max() as Any,
                "memory_peak_bytes": ram.max() as Any, "disk_min_free_bytes": free.min() as Any]
    }
    return ["available": true, "samples": samples, "minutes": minutes]
}

final class Collector {
    private let queue = DispatchQueue(label: "bloodtrail.totals")
    private var points = [Point]()
    private var previous: Ticks?

    private func tick() {
        let next = Ticks()
        let data = snapshot(from: previous, to: next)
        previous = next
        let time = millis()
        if let last = points.last, last.time > time { points.removeAll() }
        points.append(Point(time: time, data: data))
        while points.count > 1800 || (points.first?.time ?? time) < time - 3_600_000 {
            points.removeFirst()
        }
        queue.asyncAfter(deadline: .now() + 2) { self.tick() }
    }

    private func respond(_ fd: Int32) {
        defer { close(fd) }
        var minutes: UInt8 = 0
        guard read(fd, &minutes, 1) == 1, minutes <= 60 else { return }
        let saved = queue.sync { points }
        let answer = minutes == 0 ? saved.last?.data : summarize(saved, minutes: Int(minutes))
        if let answer, let data = try? encode(answer) { _ = sendAll(data, to: fd) }
    }

    func start() -> Bool {
        let server = local_listen(directory)
        guard server >= 0 else { return false }
        previous = Ticks()
        usleep(250_000)
        tick()
        DispatchQueue.global(qos: .utility).async {
            while true {
                let fd = local_accept(server)
                if fd >= 0 { self.respond(fd) }
                else if errno != EINTR { usleep(100_000) }
            }
        }
        return true
    }
}
