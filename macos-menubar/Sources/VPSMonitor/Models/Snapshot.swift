import Foundation

struct DayUsage: Decodable {
    let date: String
    let rx, tx: Int64
}

struct History: Decodable {
    let days: [DayUsage]
    let cycle, saved: Int64
    let since: String
    var ledger: [DayUsage]? = nil
}

struct Device: Decodable, Identifiable {
    let id: String
    var label: String? = nil
    let paused: Bool
    var online: Bool? = nil
    var upload: Int64? = nil
    var download: Int64? = nil

    func displayName(using labels: [String: String]) -> String {
        if let label, !label.isEmpty { return label }
        return labels[id] ?? id
    }

    var action: String { paused ? "Resume" : "Pause" }
}

struct Snapshot: Decodable {
    let now, uptime: Int64
    let cpu: Double
    let memory, used, space, occupied, rx, tx: Int64
    let peers: Int
    let clients: [Device]
    let verified, reboot: Bool
    let services: [String: Bool]
    let history: History?
    var audit: Audit? = nil
    var node_name: String? = nil

    var warnings: [String] {
        var a = [String]()
        if !verified { a.append("Baseline check failed; device controls are locked") }
        if services["svp-watch.timer"] != true {
            a.append("Watchdog timer or last audit run failed")
        } else if !servicesOK {
            a.append("One or more core services are not active")
        }
        if reboot { a.append("Reboot required to finish system updates") }
        if let audit {
            if let alarm = audit.alarm, !alarm.isEmpty { a.append(AuditEvent.label(alarm)) }
            for key in ["ssh", "exposure", "peers", "updates", "kernel"] where audit.checks[key] != "ok" {
                a.append(AuditEvent.label(key))
            }
        } else {
            a.append("Security audit data unavailable")
        }
        if now - (history?.saved ?? 0) > 900 { a.append("Traffic counters have not updated recently") }
        return a
    }

    var servicesOK: Bool {
        let required = [
            "svp-meter.service",
            "nftables",
            "vnstat",
            "apt-daily-upgrade.timer",
            "svp-watch.timer",
            "svp-reality.service",
            "svp-local-tls.service",
        ]
        let hasWg = services.first(where: { $0.key.hasPrefix("wg-quick@") })?.value ?? false
        return hasWg && required.allSatisfy { services[$0] == true }
    }
}

func duration(_ seconds: Int64) -> String {
    if seconds >= 86400 { return "\(seconds / 86400)d \(seconds / 3600 % 24)h" }
    if seconds >= 3600 { return "\(seconds / 3600)h \(seconds / 60 % 60)m" }
    return "\(seconds / 60)m"
}

func bytes(_ n: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .decimal
    f.allowsNonnumericFormatting = false
    return f.string(fromByteCount: n)
}
