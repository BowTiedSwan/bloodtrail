import Foundation

private func diagnostics() -> JSON {
    let data = agentStatus()
    var findings = [String]()
    if let cpu = data["cpu_percent"] as? Double, cpu >= 85 {
        findings.append("CPU at or above 85% in this sample. Check top_processes sorted by cpu.")
    }
    if let pressure = data["memory_pressure"] as? String, pressure != "normal" {
        findings.append("Memory pressure: \(pressure). Check top_processes sorted by memory.")
    }
    if let free = data["disk_free_bytes"] as? UInt64, free < 10 * 1024 * 1024 * 1024 {
        findings.append("Less than 10 GiB available on the system disk.")
    }
    return ["status": data, "findings": findings,
            "unavailable": data.filter { $0.value is NSNull }.keys.sorted()]
}

private let limitSchema: JSON = ["type": "integer", "minimum": 1, "maximum": 50, "default": 5]
private let appSchema: JSON = ["type": "string", "minLength": 1, "maxLength": 128,
                               "description": "Case-insensitive substring of app or process name"]

enum Query: String, CaseIterable {
    case status = "system_status"
    case top = "top_processes"
    case app = "app_details"
    case network = "network_connections"
    case history = "resource_history"
    case diagnose = "system_diagnose"

    var summary: String {
        switch self {
        case .status: return "CPU share of total capacity, memory pressure, RAM, swap and system disk in bytes, with sample age."
        case .top: return "Rank your readable processes by CPU share of total capacity or physical footprint in bytes."
        case .app: return "Show matching processes and bundled helpers, largest footprints first. Includes CPU share."
        case .network: return "Established TCP counts for your readable processes, including local sockets. Only request IPs and ports with user permission."
        case .history: return "One-minute buckets of peak CPU and RAM and minimum free disk during this collector session. Missing intervals are omitted."
        case .diagnose: return "Flag CPU >=85%, elevated memory pressure or <10 GiB free disk in one sample."
        }
    }

    var fields: [String: JSON] {
        switch self {
        case .status, .diagnose: return [:]
        case .top: return ["limit": limitSchema, "sort": ["type": "string", "enum": ["cpu", "memory"], "default": "cpu"]]
        case .app: return ["app": appSchema, "limit": limitSchema]
        case .network: return ["app": appSchema, "limit": limitSchema,
                               "include_addresses": ["type": "boolean", "default": false]]
        case .history: return ["minutes": ["type": "integer", "minimum": 1, "maximum": 60, "default": 30]]
        }
    }

    func tool(allowAddresses: Bool) -> JSON {
        var properties = fields
        if !allowAddresses { properties.removeValue(forKey: "include_addresses") }
        let schema: JSON = ["type": "object", "properties": properties, "additionalProperties": false,
                            "required": self == .app ? ["app"] : []]
        return ["name": rawValue, "description": summary, "inputSchema": schema,
                "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]]
    }

    func validate(_ args: JSON) throws {
        if self == .app && args["app"] == nil { throw Failure("app is required") }
        for (key, value) in args {
            guard let field = fields[key] else { throw Failure("Unexpected argument: \(key)") }
            switch field["type"] as? String {
            case "integer":
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      let i = value as? Int, let min = field["minimum"] as? Int,
                      let max = field["maximum"] as? Int, (min...max).contains(i)
                else { throw Failure("Invalid integer or out of range: \(key)") }
            case "string":
                guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      text.unicodeScalars.count <= 128,
                      (field["enum"] as? [String])?.contains(text) != false
                else { throw Failure("Invalid value: \(key)") }
            case "boolean":
                guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID()
                else { throw Failure("Expected boolean: \(key)") }
            default: throw Failure("Invalid parameter")
            }
        }
    }

    func run(_ args: JSON) throws -> JSON {
        let limit = args["limit"] as? Int ?? 5
        let name = args["app"] as? String
        switch self {
        case .status: return agentStatus()
        case .top: return try ranked(sort: args["sort"] as? String ?? "cpu", limit: limit)
        case .app: return try ranked(sort: "memory", limit: limit, app: name)
        case .network: return try connections(app: name, limit: limit, addresses: args["include_addresses"] as? Bool ?? false)
        case .history: return agentHistory(args["minutes"] as? Int ?? 30)
        case .diagnose: return diagnostics()
        }
    }
}
