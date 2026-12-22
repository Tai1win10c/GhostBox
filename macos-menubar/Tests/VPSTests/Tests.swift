import Foundation

func quotas() {
    let now: Int64 = 1797360552
    func history(_ n: Int64) -> History {
        History(days: [DayUsage(date: "2026-12-15", rx: n, tx: 0)], cycle: n, saved: now, since: "2026-12-15")
    }
    for (n, expected) in [(499, 0), (500, 50), (799, 50), (800, 80), (899, 80), (900, 90), (1010, 90)] {
        let m = Meter(history(Int64(n) * 1_000_000_000), day: 15, calibration: nil)
        precondition((m.threshold ?? 0) == expected && m.remaining >= 0)
    }
    let c = Calibration(cycle: "2026-12-15", day: 15, at: now - 60, official: 400, raw: 300)
    let m = Meter(history(440), day: 15, calibration: c)
    precondition(m.used == 540 && m.rx == 440 && m.calibratedAt != nil)
    precondition(Meter(history(440), day: 16, calibration: c).used == 440)
    precondition(Meter(history(200), day: 15, calibration: c).calibratedAt == nil)
    var next = history(300)
    next = History(days: next.days, cycle: 300, saved: now + 32 * 86400, since: next.since)
    precondition(Meter(next, day: 15, calibration: c).used == 0)
    for (ts, expected) in [
        ("2028-02-29T00:00:00Z", "2028-02-29"),
        ("2027-02-27T23:59:59Z", "2027-01-31"),
        ("2027-03-01T00:00:00Z", "2027-02-28"),
    ] {
        let stamp = Int64(ISO8601DateFormatter().date(from: ts)!.timeIntervalSince1970)
        precondition(Meter.start(stamp, day: 31) == expected)
    }
}

func replay() {
    let audit = Audit(
        saved: 500000,
        since: 1,
        checks: ["kernel": "pending", "backup": "stale"],
        backup: 1,
        counts: [:],
        events: [],
        latest: ["unmatched": 123, "ssh": 210, "kernel": 499999]
    )
    let s = Snapshot(
        now: 500000,
        uptime: 1,
        cpu: 1,
        memory: 1,
        used: 1,
        space: 1,
        occupied: 1,
        rx: 1,
        tx: 1,
        peers: 2,
        clients: [],
        verified: true,
        reboot: true,
        services: [
            "svp-meter.service": true,
            "wg-quick@wg0": true,
            "nftables": true,
            "vnstat": true,
            "apt-daily-upgrade.timer": true,
            "svp-watch.timer": true,
            "svp-reality.service": true,
            "svp-local-tls.service": true,
        ],
        history: nil,
        audit: audit
    )
    precondition(s.servicesOK)
    var failed = s.services
    failed["svp-reality.service"] = false
    let bad = Snapshot(
        now: 500000, uptime: 1, cpu: 1, memory: 1, used: 1, space: 1, occupied: 1,
        rx: 1, tx: 1, peers: 2, clients: [], verified: true, reboot: false, services: failed, history: nil
    )
    precondition(!bad.servicesOK)
    let items = AlertItem.items(for: s, meter: nil)
    precondition(Set(items.map(\.key)) == ["ssh", "unmatched", "kernel", "lateBackup"])
    precondition(items.first?.title.hasPrefix("History") == true)
}

func pingDecoding() {
    let raw = """
    {"ok":true,"quota_gb":1000,"quota_bytes":1000000000000,
     "panel":{"now":1797915183,"uptime":100,"cpu":5.0,"memory":2000,"used":500,"space":2000,"occupied":300,
              "rx":1000,"tx":1000,"peers":2,"clients":[{"id":"mac","paused":false},{"id":"iphone","paused":false},{"id":"work","paused":false},{"id":"android","paused":false}],
              "verified":true,"reboot":false,"services":{"svp-reality.service":true},"history":null},
     "ping":{"interval_sec":30,"window_min":60,"updated_at":1797915180,"targets":[
       {"id":"sh_ct","name":"Shanghai Telecom","short":"SH Telecom","group":"CN","ip":"202.96.209.133","color":"#38bdf8",
        "last_ms":131.6,"last_jitter":0.1,"last_loss":0.0,"avg_ms":131.6,"max_ms":131.6,"loss_1h":0.0,
        "points":[{"ts":1797915180,"ms":131.6,"jitter":0.1,"loss":0.0}]}]},
     "tailscale":{"state":"Running","hostname":"vps-node","ips":["100.64.0.1"],"online":true,"ssh_enabled":false,"auto_update":true,"peers":[]}}
    """.data(using: .utf8)!
    let env = try! JSONDecoder().decode(DashboardEnvelope.self, from: raw)
    precondition(env.ok && env.quota_gb == 1000 && env.panel.verified)
    precondition(env.ping?.targets.count == 1 && env.ping?.targets.first?.shortName == "SH Telecom")
    precondition(env.tailscale?.ssh_enabled == false && env.tailscale?.auto_update == true)

    var cfg = ProfileConfig()
    cfg.dashboardURL = "https://my-vps.tailnet-example.ts.net"
    precondition(cfg.validatedDashboardURL?.host == "my-vps.tailnet-example.ts.net")
    cfg.dashboardURL = "http://evil.example.com"
    precondition(cfg.validatedDashboardURL == nil)
    cfg.dashboardURL = "http://127.0.0.1:8788"
    precondition(cfg.validatedDashboardURL?.host == "127.0.0.1")
}

@MainActor func testCalibration() {
    precondition(Bundle.main.bundleIdentifier != "local.ghostbox.VPSMonitor")
    let m = Monitor(profile: ProfileConfig())
    let day = m.resetDay
    defer { m.clearCalibration(); m.resetDay = day }
    m.resetDay = 15
    let n: Int64 = 1797360552
    func sample(_ rx: Int64) -> Snapshot {
        Snapshot(
            now: n, uptime: 1, cpu: 1, memory: 1, used: 1, space: 1, occupied: 1, rx: rx, tx: 1, peers: 2,
            clients: [], verified: true, reboot: false, services: [:],
            history: History(days: [DayUsage(date: "2026-12-15", rx: rx, tx: 1)], cycle: rx + 1, saved: n, since: "2026-12-15")
        )
    }
    m.snapshot = sample(123456)
    precondition(!m.calibrate("10"))
    m.refreshed = Date()
    for invalid in ["-3", "nan", "1e12", "1501", "1.0.0", ""] {
        precondition(!m.calibrate(invalid))
    }
    precondition(m.calibrate("10.5"))
    m.snapshot = sample(123556)
    precondition(m.usage?.used == 10500000100)
    m.resetDay = 16
    precondition(m.calibratedAt == nil && m.usage?.used == 123557)
    precondition(m.calibrate("0"))
    m.clearCalibration()
    precondition(m.calibratedAt == nil && m.usage?.used == 123557)
}

@MainActor func staleDataLocksAndAlarm() {
    let m = Monitor(profile: ProfileConfig())
    precondition(!m.fresh)
    m.refreshed = Date()
    precondition(m.fresh)
    m.failed = true
    precondition(!m.fresh)
    m.failed = false
    m.refreshed = Date(timeIntervalSinceNow: -60)
    precondition(!m.fresh)
}

func noDeviceInjection() async {
    for badID in ["admin", "root", "all", "mac;id", "../etc"] {
        do {
            _ = try await Connection.fetch(Device(id: badID, paused: false))
            preconditionFailure("unexpected command accepted: \(badID)")
        } catch Connection.Failure.rejected {
            // Expected
        } catch {
            preconditionFailure("unexpected error for \(badID)")
        }
    }
}

@main struct Checks {
    @MainActor static func main() async {
        quotas()
        replay()
        pingDecoding()
        testCalibration()
        if CommandLine.arguments.contains("--live") {
            do {
                let env = try await Connection.fetchEnvelope()
                let s = env.snapshot
                guard let a = s.audit, let h = s.history else { fatalError("missing audit") }
                let m = Meter(h, day: 1, calibration: nil)
                precondition(s.verified && s.peers == 2 && a.checks["ssh"] == "ok")
                print("Live panel decoded via \(env.channel.rawValue) (rtt=\(env.rttMs.map(String.init) ?? "nil")ms)", m.used, s.rx + s.tx, "pingTargets=", env.ping?.targets.count ?? 0)
            } catch {
                print("Live fetch failed")
                exit(1)
            }
        }
        staleDataLocksAndAlarm()
        await noDeviceInjection()
        print("quota, ping, stale state, action validation passed")
    }
}
