import Foundation

struct Audit: Decodable {
    let saved, since: Int64
    let checks: [String: String]
    let backup: Int64?
    let counts: [String: Int]
    let events: [AuditEvent]
    var latest: [String: Int64]? = nil
    var alarm: String? = nil
}

struct AuditEvent: Decodable, Identifiable {
    let at: Int64
    let code: String
    let count: Int
    var id: String { "\(at)-\(code)" }
    var title: String { Self.label(code) }

    static func label(_ code: String) -> String {
        let labels = [
            "exposure": "Public firewall rule drift",
            "ssh": "SSH authorization or policy drift",
            "peers": "WireGuard peer drift",
            "config": "Configuration integrity drift",
            "updates": "Security updates failed or stale",
            "backup": "Encrypted backup not configured",
            "microcode": "Host CPU microcode pending",
            "kernel": "Kernel update pending reboot",
            "login": "SSH authentication failures",
            "traffic": "5-min bidirectional traffic reached 2 GB",
            "unmatched": "High NIC traffic with minimal proxy usage",
            "gap": "Reboot, counter reset, or sampling gap",
        ]
        if code.hasSuffix("_ok") {
            let name = [
                "exposure": "Firewall",
                "ssh": "SSH policy",
                "peers": "Tunnel peers",
                "config": "Config integrity",
                "updates": "Security updates",
                "kernel": "Kernel",
                "microcode": "Microcode",
                "backup": "Backup",
            ]
            return (name[String(code.dropLast(3))] ?? "Check") + " recovered"
        }
        return labels[code] ?? "Audit state changed"
    }
}

struct Calibration: Codable {
    let cycle: String
    let day: Int
    let at, official, raw: Int64
}

struct Meter {
    static let defaultQuota: Int64 = 1_000_000_000_000
    let quota: Int64
    let rx, tx, used, saved: Int64
    let since: String
    let calibratedAt: Date?

    var remaining: Int64 { max(0, quota - used) }
    var fraction: Double { Double(used) / Double(max(1, quota)) }
    var threshold: Int? { [90, 80, 50].first { used >= quota / 100 * Int64($0) } }

    static func start(_ timestamp: Int64, day: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: Double(timestamp))
        let month = calendar.dateInterval(of: .month, for: date)!.start
        func boundary(_ m: Date) -> Date {
            let maxDay = calendar.range(of: .day, in: .month, for: m)!.count
            return calendar.date(byAdding: .day, value: min(max(1, day), maxDay) - 1, to: m)!
        }
        let start = date >= boundary(month)
            ? boundary(month)
            : boundary(calendar.date(byAdding: .month, value: -1, to: month)!)
        return start.ISO8601Format().prefix(10).description
    }

    init(_ h: History, day: Int, calibration: Calibration?, quota: Int64 = Meter.defaultQuota) {
        self.quota = max(1, quota)
        let cycle = Self.start(h.saved, day: day)
        since = cycle
        saved = h.saved
        let rows = (h.ledger ?? h.days).filter { $0.date >= cycle }
        rx = rows.reduce(0) { $0 + $1.rx }
        tx = rows.reduce(0) { $0 + $1.tx }
        if let c = calibration, c.cycle == cycle, c.day == day, c.at <= h.saved, c.raw <= rx + tx {
            used = c.official + (rx + tx - c.raw)
            calibratedAt = Date(timeIntervalSince1970: Double(c.at))
        } else {
            used = rx + tx
            calibratedAt = nil
        }
    }
}
