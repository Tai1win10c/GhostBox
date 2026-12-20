import SwiftUI

// Keep the real menu layout, without starting SSH or Loon in the layout test.
enum VPSMonitorApp { static let mark = NSImage(size: NSSize(width: 18, height: 18)) }

enum Connection {
    static let console: URL? = URL(string: "https://console.example.com/")
    static func fetch(_ device: Device?) async throws -> Snapshot {
        try await Task.sleep(for: .seconds(60))
        throw CancellationError()
    }
    static func testNode() async -> Bool? { nil }
}

@main struct MenuLayout {
    @MainActor static func main() {
        _ = NSApplication.shared
        let model = Monitor(profile: ProfileConfig())
        let devices = ["mac", "iphone", "work", "android"].map { Device(id: $0, paused: false) }
        model.snapshot = Snapshot(
            now: 10,
            uptime: 10,
            cpu: 7,
            memory: 100,
            used: 30,
            space: 100,
            occupied: 20,
            rx: 1,
            tx: 1,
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
            ],
            history: History(days: [DayUsage(date: "2026-12-15", rx: 10, tx: 20)], cycle: 30, saved: 10, since: "2026-12-15")
        )
        model.snapshot?.audit = Audit(
            saved: 10,
            since: 1,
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
            counts: ["login": 0, "peer": 0, "config": 0, "traffic": 0],
            events: [AuditEvent(at: 9, code: "config", count: 2)]
        )
        model.refreshed = Date()

        let host = NSHostingView(rootView: ContentView(monitor: model))
        host.sizingOptions = [.intrinsicContentSize]
        let panel = NSPanel(
            contentRect: NSRect(x: 100, y: 100, width: 348, height: 450),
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
        guard panel.frame.height > compact else { exit(4) }
        model.pending = nil
        settle()
        guard abs(panel.frame.height - compact) < 1, abs(panel.frame.maxY - top) < 1 else { exit(5) }
        print("Confirmation dismissed without leaving extra space")
        guard compact < 650 else { print("Menu too tall", compact); exit(6) }
        print("Compact menu height", compact)

        for section in 1...2 {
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
