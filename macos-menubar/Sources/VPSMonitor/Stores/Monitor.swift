import SwiftUI

@MainActor final class Monitor: ObservableObject {
    let profile: ProfileConfig
    private let alerts = Alerts()
    private var connectionsFailed = 0
    private var activeMenus = 0
    private var background: Task<Void, Never>?

    @Published var notificationStatus = "Not Set"
    @Published var backgroundEnabled = UserDefaults.standard.object(forKey: "svp_background") as? Bool ?? true {
        didSet { UserDefaults.standard.set(backgroundEnabled, forKey: "svp_background") }
    }
    @Published var resetDay: Int {
        didSet {
            if oldValue != resetDay { clearCalibration() }
            UserDefaults.standard.set(resetDay, forKey: "svp_resetDay")
        }
    }
    @Published private var calibration = UserDefaults.standard.data(forKey: "svp_calibration")
        .flatMap { try? JSONDecoder().decode(Calibration.self, from: $0) }

    init(profile: ProfileConfig = ProfileConfig.load()) {
        self.profile = profile
        self.resetDay = UserDefaults.standard.object(forKey: "svp_resetDay") as? Int ?? profile.defaultResetDay
    }

    var usage: Meter? {
        snapshot?.history.map { Meter($0, day: resetDay, calibration: calibration, quota: profile.quotaBytes) }
    }
    var calibratedAt: Date? { usage?.calibratedAt }

    var hasLoonProbe: Bool {
        guard let node = profile.loonNodeName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !node.isEmpty else { return false }
        return FileManager.default.isExecutableFile(atPath: "/usr/local/bin/loon-cli")
    }

    func clearCalibration() {
        calibration = nil
        UserDefaults.standard.removeObject(forKey: "svp_calibration")
    }

    func calibrate(_ gb: String) -> Bool {
        let input = gb.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let maxGB = Double(profile.quotaGB) * 1.5
        guard fresh, let m = usage, let s = snapshot, s.now - m.saved < 60, s.verified,
              input.range(of: "^[0-9]{1,5}([.][0-9]{1,9})?$", options: .regularExpression) != nil,
              let n = Double(input), n <= maxGB else { return false }
        let c = Calibration(cycle: m.since, day: resetDay, at: m.saved, official: Int64((n * 1e9).rounded()), raw: m.rx + m.tx)
        calibration = c
        UserDefaults.standard.set(try? JSONEncoder().encode(c), forKey: "svp_calibration")
        return true
    }

    func requestNotifications() async {
        notificationStatus = await alerts.status(request: true)
        if notificationStatus == "Denied" { notice = "Enable notifications for VPSMonitor in System Settings." }
        if let s = snapshot, fresh { await alerts.deliver(AlertItem.items(for: s, meter: usage)) }
    }

    func start() {
        guard background == nil else { return }
        background = Task { [weak self] in
            guard let self else { return }
            self.notificationStatus = await self.alerts.status()
            if self.notificationStatus == "Not Set" { Task { await self.requestNotifications() } }
            while !Task.isCancelled {
                if self.backgroundEnabled && self.activeMenus == 0 {
                    await self.refresh()
                }
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    @Published var pending: Device?
    @Published var snapshot: Snapshot?
    @Published var ping: PingSummary?
    @Published var tailscale: TailscaleStatus?
    @Published var channel: ChannelKind = .wireguard
    @Published var rttMs: Int?
    @Published var refreshed: Date?
    @Published var busy = false
    @Published var testing = false
    @Published var failed = false
    @Published var notice = ""
    @Published var nodeOK: Bool?
    private var nodeFailures = 0
    @Published var rate: (Int64, Int64)?

    var fresh: Bool { !failed && -(refreshed?.timeIntervalSinceNow ?? -999) < 45 }
    var primaryPaused: Bool { snapshot?.clients.first?.paused == true }

    var warnings: [String] {
        guard let s = snapshot, fresh else { return [] }
        var a = s.warnings
        if let level = usage?.threshold { a.append("Estimated cycle usage exceeded \(level)% — verify provider quota") }
        if hasLoonProbe && !primaryPaused && nodeFailures >= 3 {
            a.append("Local proxy node failed 3 consecutive probes")
        }
        if let bad = ping?.targets.first(where: { $0.group == "CN" && ($0.last_loss ?? 0) >= 25 }) {
            a.append("Return-route packet loss detected (\(bad.shortName) \(Int(bad.last_loss ?? 0))%)")
        }
        return a
    }

    func refresh(_ device: Device? = nil, forceFresh: Bool = false) async {
        guard !busy else { return }
        if let d = device {
            guard fresh, snapshot?.verified == true,
                  snapshot?.clients.first(where: { $0.id == d.id })?.paused == d.paused else {
                notice = "State changed; refresh before confirming."
                return
            }
        }
        busy = true
        defer { busy = false }
        do {
            let env = try await Connection.fetchEnvelope(device, fresh: forceFresh)
            let next = env.snapshot
            rate = nil
            if let old = snapshot, next.now > old.now, next.uptime >= old.uptime,
               next.now - old.now < 50, next.rx >= old.rx, next.tx >= old.tx {
                let sec = next.now - old.now
                rate = ((next.rx - old.rx) / sec, (next.tx - old.tx) / sec)
            }
            if next.clients.first?.paused != snapshot?.clients.first?.paused {
                nodeOK = nil
                nodeFailures = 0
            }
            snapshot = next
            if let p = env.ping { ping = p }
            if let ts = env.tailscale { tailscale = ts }
            channel = env.channel
            rttMs = env.rttMs
            refreshed = Date()
            failed = false
            connectionsFailed = 0
            alerts.reset("connection")
            if next.servicesOK { alerts.reset("service") }
            if !next.reboot { alerts.reset("reboot") }
            if next.audit != nil { alerts.reset("missing") }
            notificationStatus = await alerts.status()
            await alerts.deliver(AlertItem.items(for: next, meter: usage))
            if let d = device {
                let label = d.displayName(using: profile.deviceLabels)
                let confirmed = next.verified && next.clients.first(where: { $0.id == d.id })?.paused == !d.paused
                notice = confirmed ? "\(label): proxy \(d.paused ? "resumed" : "paused")." : "Action unconfirmed; refresh to check."
            }
        } catch is CancellationError {
            return
        } catch {
            failed = true
            connectionsFailed += 1
            if connectionsFailed >= 3 {
                await alerts.deliver([AlertItem("connection", "3", "Management tunnel failed 3 consecutive checks")])
            }
            if device != nil { notice = "Could not confirm action. Reconnect and refresh." }
        }
    }

    func probe() async {
        guard hasLoonProbe && !testing && !primaryPaused else { return }
        testing = true
        let success = await Connection.testNode()
        if !primaryPaused {
            nodeOK = success
            nodeFailures = success == false ? nodeFailures + 1 : 0
            if success == true { alerts.reset("node") }
            if nodeFailures >= 3 {
                await alerts.deliver([AlertItem("node", "3", "Proxy node failed 3 consecutive checks")])
            }
        }
        testing = false
    }

    func run() async {
        activeMenus += 1
        defer { activeMenus -= 1 }
        var last = Date.distantPast
        while !Task.isCancelled {
            await refresh()
            if Task.isCancelled { return }
            if hasLoonProbe && Date().timeIntervalSince(last) >= 55 {
                last = Date()
                await probe()
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }
}
