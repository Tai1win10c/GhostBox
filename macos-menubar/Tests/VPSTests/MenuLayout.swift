import SwiftUI

// Keep the real menu layout, without starting SSH, Tailscale HTTPS, or Loon in the layout test.
enum VPSMonitorApp { static let mark = NSImage(size: NSSize(width: 18, height: 18)) }

enum Connection {
    static let console: URL? = URL(string: "https://console.example.com/")
    static let dashboardURL: URL? = URL(string: "https://my-vps.tailnet-example.ts.net")
    static func fetch(_ device: Device? = nil) async throws -> Snapshot {
        try await Task.sleep(for: .seconds(60))
        throw CancellationError()
    }
    static func fetchEnvelope(_ device: Device? = nil, fresh: Bool = false) async throws -> FetchEnvelope {
        try await Task.sleep(for: .seconds(60))
        throw CancellationError()
    }
    static func testNode() async -> Bool? { nil }
}

@main struct MenuLayout {
    @MainActor static func main() {
        _ = NSApplication.shared
        let model = Monitor(profile: ProfileConfig())
        let devices = ["mac", "iphone", "work", "android"].map {
            Device(id: $0, paused: false, online: $0 == "mac", upload: 120_000_000, download: 340_000_000)
        }
        model.snapshot = Snapshot(
            now: 1797915183,
            uptime: 120000,
            cpu: 7,
            memory: 2_058_051_584,
            used: 420_000_000,
            space: 21_046_689_792,
            occupied: 3_034_583_040,
            rx: 42_000_000_000,
            tx: 41_000_000_000,
            peers: 2,
            clients: devices,
            verified: true,
            reboot: false,
            services: [
                "svp-meter.service": true,
                "wg-quick@wg0": true,
                "nftables": true,
                "vnstat": true,
                "apt-daily-upgrade.timer": true,
                "svp-watch.timer": true,
                "svp-reality.service": true,
                "svp-local-tls.service": true,
                "tailscaled.service": true,
                "svp-dashboard.service": true,
            ],
            history: History(days: [DayUsage(date: "2026-12-22", rx: 42_000_000_000, tx: 41_000_000_000)], cycle: 83_000_000_000, saved: 1797915183, since: "2026-12-15")
        )
        model.snapshot?.audit = Audit(
            saved: 1797915180,
            since: 1797360552,
            checks: [
                "exposure": "ok",
                "ssh": "ok",
                "peers": "ok",
                "config": "ok",
                "updates": "ok",
                "backup": "unknown",
                "microcode": "ok",
                "kernel": "pending",
            ],
            backup: nil,
            counts: ["login": 0, "peer": 0, "config": 0, "traffic": 0, "unknown": 0],
            events: [AuditEvent(at: 1797915000, code: "config", count: 2)]
        )
        let pts = [
            PingPoint(ts: 1797915000, ms: 131.6, jitter: 0.1, loss: 0),
            PingPoint(ts: 1797915030, ms: 132.1, jitter: 0.2, loss: 0),
            PingPoint(ts: 1797915060, ms: 131.4, jitter: 0.1, loss: 0),
        ]
        model.ping = PingSummary(interval_sec: 30, window_min: 60, updated_at: 1797915060, targets: [
            PingTarget(id: "sh_ct", name: "Shanghai Telecom", short: "SH Telecom", group: "CN", ip: "202.96.209.133", color: "#38bdf8", last_ms: 131.4, last_jitter: 0.1, last_loss: 0, avg_ms: 131.7, max_ms: 132.1, loss_1h: 0, points: pts),
            PingTarget(id: "gd_ct", name: "Guangdong Telecom", short: "GD Telecom", group: "CN", ip: "202.96.128.86", color: "#818cf8", last_ms: 161.5, last_jitter: 0.1, last_loss: 0, avg_ms: 161.5, max_ms: 161.8, loss_1h: 0, points: pts),
            PingTarget(id: "zj_cu", name: "East China Unicom", short: "East Unicom", group: "CN", ip: "221.12.1.227", color: "#f59e0b", last_ms: 140.6, last_jitter: 0.1, last_loss: 0, avg_ms: 140.6, max_ms: 141.0, loss_1h: 0, points: pts),
            PingTarget(id: "sh_cm", name: "Shanghai Mobile", short: "SH Mobile", group: "CN", ip: "211.136.112.50", color: "#10b981", last_ms: 155.8, last_jitter: 0.1, last_loss: 0, avg_ms: 155.8, max_ms: 156.0, loss_1h: 0, points: pts),
            PingTarget(id: "cf_global", name: "Global CF", short: "Global CF", group: "GLOBAL", ip: "1.1.1.1", color: "#c084fc", last_ms: 0.9, last_jitter: 0.0, last_loss: 0, avg_ms: 0.9, max_ms: 1.0, loss_1h: 0, points: [PingPoint(ts: 1797915000, ms: 0.9, jitter: 0, loss: 0)]),
        ])
        model.tailscale = TailscaleStatus(
            state: "Running",
            hostname: "vps-node",
            ips: ["100.64.0.1"],
            online: true,
            ssh_enabled: false,
            auto_update: true,
            peers: [
                TailscalePeer(hostname: "workstation", os: "macOS", conn_type: "direct", relay: "", ips: ["100.64.0.2"], online: true, active: true, rx: 1000, tx: 2000),
            ]
        )
        model.channel = .tailscale
        model.rttMs = 165
        model.refreshed = Date()

        let host = NSHostingView(rootView: ContentView(monitor: model))
        host.sizingOptions = [.intrinsicContentSize]
        let panel = NSPanel(
            contentRect: NSRect(x: 100, y: 100, width: 364, height: 450),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        panel.contentView = host
        panel.alphaValue = 0
        panel.orderFront(nil)

        func settle() {
            for _ in 0..<6 {
                panel.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.025))
            }
        }

        settle()
        let compact = host.intrinsicContentSize.height.rounded(.up)
        let top = panel.frame.maxY
        model.pending = devices.last
        settle()
        guard panel.frame.height > compact else { print("Failed expand:", panel.frame.height, compact); exit(4) }
        model.pending = nil
        settle()
        guard abs(panel.frame.height - compact) < 1, abs(panel.frame.maxY - top) < 1 else { print("Failed shrink:", panel.frame.height, compact); exit(5) }
        print("Confirmation dismissed without leaving extra space")
        guard compact < 650 else { print("Menu too tall", compact); exit(6) }
        print("Compact menu height", compact)

        for section in 1...3 {
            model.failed = false
            model.refreshed = Date()
            let otherHost = NSHostingView(rootView: ContentView(monitor: model, initialSection: section))
            otherHost.sizingOptions = [.intrinsicContentSize]
            panel.contentView = otherHost
            for _ in 0..<6 {
                panel.layoutIfNeeded()
                otherHost.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.025))
            }
            let height = otherHost.intrinsicContentSize.height.rounded(.up)
            print("Section \(section) menu height", height)
            guard height > 100 && height < 650 else { exit(7) }
        }
    }
}
