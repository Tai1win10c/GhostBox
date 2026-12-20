import Foundation
import UserNotifications

struct AlertItem {
    let key, token, title: String
    init(_ key: String, _ token: String, _ title: String) {
        self.key = key
        self.token = token
        self.title = title
    }

    static func items(for snapshot: Snapshot, meter: Meter?) -> [AlertItem] {
        var items = [AlertItem]()
        if let m = meter, let threshold = m.threshold {
            items.append(.init("quota", "\(m.since)-\(threshold)", "Estimated cycle usage reached \(threshold)%"))
        }
        guard let audit = snapshot.audit, snapshot.now - audit.saved <= 180 else {
            return items + [.init("missing", "missing", "Server audit data unavailable")]
        }
        let latest = audit.latest ?? [:]
        for key in ["ssh", "exposure", "peers", "config", "traffic", "unmatched", "updates", "kernel", "login", "gap", "backup", "microcode"] {
            guard let at = latest[key] else { continue }
            let active = audit.checks[key].map { $0 != "ok" } ?? (audit.alarm == key)
            let prefix = active || snapshot.now - at < 300 ? "" : "History · "
            let title = key == "kernel" && audit.checks[key] == "pending" ? "New kernel awaiting reboot" : AuditEvent.label(key)
            items.append(.init(key, String(at), prefix + title))
        }
        if let t = audit.backup, snapshot.now - t > 172800 {
            items.append(.init("lateBackup", String(t), "Encrypted backup is over 48 hours old"))
        }
        if !snapshot.servicesOK { items.append(.init("service", "stopped", "Core service is down")) }
        if snapshot.reboot && audit.checks["kernel"] != "pending" {
            items.append(.init("reboot", "pending", "System updates awaiting reboot"))
        }
        return items
    }
}

@MainActor final class Alerts: NSObject, UNUserNotificationCenterDelegate {
    private let defaults = UserDefaults.standard
    private var sent: [String: String] = UserDefaults.standard.dictionary(forKey: "svp_sentAlerts") as? [String: String] ?? [:]
    private var enabled = false
    private var pending = Set<String>()
    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }
    private var bundled: Bool { Bundle.main.bundleIdentifier == "local.ghostbox.VPSMonitor" }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    func status(request: Bool = false) async -> String {
        guard bundled else { return "Unavailable" }
        center.delegate = self
        var settings = await center.notificationSettings()
        if request && settings.authorizationStatus == .notDetermined {
            do { _ = try await center.requestAuthorization(options: [.alert]) }
            catch { return "Unavailable" }
            settings = await center.notificationSettings()
        }
        enabled = [.authorized, .provisional].contains(settings.authorizationStatus)
        if enabled { return "Enabled" }
        return settings.authorizationStatus == .denied ? "Denied" : "Not Set"
    }

    func reset(_ key: String) {
        if sent.removeValue(forKey: key) != nil { defaults.set(sent, forKey: "svp_sentAlerts") }
    }

    func deliver(_ items: [AlertItem]) async {
        guard enabled else { return }
        let fresh = items.filter { sent[$0.key] != $0.token && !pending.contains($0.key) }
        guard let first = fresh.first else { return }
        for item in fresh { pending.insert(item.key) }
        defer { for item in fresh { pending.remove(item.key) } }
        let content = UNMutableNotificationContent()
        content.title = "VPSMonitor · " + (fresh.count > 1 ? "\(fresh.count) Alerts" : "Alert")
        content.body = fresh.prefix(3).map(\.title).joined(separator: ", ") + (fresh.count > 3 ? ". Check Security tab" : "")
        do {
            try await center.add(UNNotificationRequest(identifier: "svp." + first.key, content: content, trigger: nil))
            for item in fresh { sent[item.key] = item.token }
            defaults.set(sent, forKey: "svp_sentAlerts")
        } catch {
            return
        }
    }
}
