import SwiftUI

private final class MenuUI: ObservableObject {
    @Published var section = 0
    @Published var officialGB = ""
    @Published var calibrationNotice = ""
    @Published var showEvents = false
    init(section: Int = 0) { self.section = section }
}

struct ContentView: View {
    @ObservedObject var monitor: Monitor
    @StateObject private var ui: MenuUI

    init(monitor: Monitor, initialSection: Int = 0) {
        self.monitor = monitor
        _ui = StateObject(wrappedValue: MenuUI(section: initialSection))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Picker("Tab", selection: $ui.section) {
                Text("Overview").tag(0)
                Text("Traffic").tag(1)
                Text("Security").tag(2)
            }.pickerStyle(.segmented).labelsHidden()

            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    switch ui.section {
                    case 1: traffic
                    case 2: security
                    default: overview
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 410)
            .id(ui.section)

            if !monitor.notice.isEmpty {
                HStack {
                    Text(monitor.notice).font(.caption)
                    Spacer()
                    Button("OK") { monitor.notice = "" }.buttonStyle(.link)
                }
            }
            Divider()
            HStack {
                if let url = Connection.console {
                    Link(destination: url) { Label("Provider Console", systemImage: "server.rack") }
                        .help("Open your VPS provider portal for power & billing")
                } else {
                    Text("Out-of-Band · Zero Public Panel").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("WireGuard + SSH").font(.caption).foregroundStyle(.secondary)
            }.font(.callout)
        }
        .padding(16)
        .frame(width: 348)
        .fixedSize(horizontal: false, vertical: true)
        .background { MenuPanelSizer() }
        .task { await monitor.run() }
        .onChange(of: ui.section) { _, _ in monitor.pending = nil }
        .onChange(of: monitor.resetDay) { _, _ in ui.calibrationNotice = "" }
        .onDisappear { monitor.pending = nil }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(nsImage: VPSMonitorApp.mark)
                .renderingMode(.original)
                .resizable()
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(monitor.snapshot?.node_name?.isEmpty == false ? monitor.snapshot!.node_name! : monitor.profile.title)
                    .font(.headline)
                Text(monitor.profile.subtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if monitor.busy { ProgressView().controlSize(.small) }
            Button { Task { await monitor.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                .disabled(monitor.busy)
                .help("Refresh server status now")
            Button { NSApplication.shared.terminate(nil) } label: { Image(systemName: "xmark.circle") }
                .help("Quit VPSMonitor")
        }.buttonStyle(.borderless)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 10) {
            row(
                "Control Tunnel",
                monitor.fresh ? "Connected" : monitor.failed ? "Disconnected" : "Checking...",
                state: monitor.fresh ? true : monitor.failed ? false : nil
            )
            if monitor.hasLoonProbe {
                HStack {
                    indicator(monitor.testing || monitor.primaryPaused ? nil : monitor.nodeOK)
                    Text("Local Proxy Node")
                    Spacer()
                    Text(monitor.primaryPaused ? "Paused" : monitor.testing ? "Probing" : monitor.nodeOK.map { $0 ? "OK" : "Failed" } ?? "Idle")
                        .foregroundStyle(.secondary)
                    Button("Test") { Task { await monitor.probe() } }
                        .controlSize(.small)
                        .disabled(monitor.testing || monitor.primaryPaused)
                }
            }
            if monitor.failed {
                Label("Control tunnel unreachable; actions locked", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let s = monitor.snapshot, monitor.fresh {
                if let warning = monitor.warnings.first {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                if let meter = monitor.usage {
                    HStack {
                        Text("Estimated Cycle")
                        Spacer()
                        Text(bytes(meter.used)).bold().monospacedDigit()
                        Text("/ " + bytes(meter.quota)).foregroundStyle(.secondary)
                    }
                    ProgressView(value: min(1, max(0, meter.fraction)))
                        .tint(meter.fraction >= 0.7 ? .orange : .blue)
                    HStack {
                        Text("↓ " + (monitor.rate.map { bytes($0.0) + "/s" } ?? "—"))
                        Spacer()
                        Text("↑ " + (monitor.rate.map { bytes($0.1) + "/s" } ?? "—"))
                    }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Divider()
                }
                HStack {
                    resource("CPU", s.cpu)
                    Spacer()
                    resource("RAM", 100 * Double(s.used) / Double(max(1, s.memory)))
                    Spacer()
                    resource("Disk", 100 * Double(s.occupied) / Double(max(1, s.space)))
                }
                Divider()
                ForEach(s.clients) { device in
                    HStack(spacing: 8) {
                        Image(systemName: iconName(for: device.id))
                            .font(.title3)
                            .frame(width: 23)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.displayName(using: monitor.profile.deviceLabels)).font(.headline)
                            Text(
                                (device.paused ? "Paused" : "Active") + " · "
                                    + (device.online.map { $0 ? "Online" : "Idle" } ?? "Unknown")
                                    + " · ↑" + (device.upload.map(bytes) ?? "—")
                                    + " ↓" + (device.download.map(bytes) ?? "—")
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(device.action) { monitor.pending = device }
                            .controlSize(.small)
                            .disabled(!s.verified || monitor.busy)
                    }
                }
                if let d = monitor.pending { confirmation(d) }
            }
        }
    }

    private func iconName(for id: String) -> String {
        let lower = id.lowercased()
        if lower.contains("mac") || lower.contains("work") || lower.contains("pc") || lower.contains("laptop") {
            return "laptopcomputer"
        }
        if lower.contains("ipad") || lower.contains("tablet") {
            return "ipad"
        }
        return "iphone"
    }

    @ViewBuilder private func confirmation(_ d: Device) -> some View {
        let name = d.displayName(using: monitor.profile.deviceLabels)
        VStack(alignment: .leading, spacing: 7) {
            Text("\(d.action) proxy for \(name)?").bold()
            Text(
                d.paused
                    ? "Restores TCP proxy access for this device. Reloading the proxy may briefly interrupt other active sessions."
                    : "Pauses TCP proxy access for this device. Reloading the proxy may briefly interrupt other active sessions."
            )
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { monitor.pending = nil }
                Button("Confirm " + d.action) {
                    monitor.pending = nil
                    Task { await monitor.refresh(d) }
                }
                .buttonStyle(.borderedProminent)
                .tint(d.paused ? .blue : .red)
                .disabled(monitor.busy)
            }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var traffic: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let s = monitor.snapshot, monitor.fresh, let meter = monitor.usage {
                HStack {
                    Text("Estimated Cycle").font(.headline)
                    Spacer()
                    Text(bytes(meter.used)).monospacedDigit().bold()
                    Text("/ " + bytes(meter.quota)).foregroundStyle(.secondary)
                }
                ProgressView(value: min(1, max(0, meter.fraction)))
                    .tint(meter.fraction >= 0.7 ? .orange : .blue)
                HStack {
                    Text("Remaining ~" + bytes(max(0, meter.remaining)))
                    Spacer()
                    Text(String(format: "%.1f%%", meter.fraction * 100))
                }.font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("↓ " + bytes(meter.rx))
                    Spacer()
                    Text("↑ " + bytes(meter.tx))
                }.font(.caption).monospacedDigit()
                Text("Raw NIC bytes since UTC \(meter.since) · updated \(stamp(meter.saved))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(monitor.calibratedAt.map { "Calibrated on " + date($0) } ?? "Not calibrated against provider portal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                Text("Per-device stats track aggregate proxy payload only and exclude protocol overhead.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let h = s.history {
                    Divider()
                    TrafficChart(days: h.days)
                    Text("Last 7 UTC days · tracked since \(h.since)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                unavailable
            }
            Divider()
            Text("Provider Quota Calibration").font(.headline)
            Text("Enter official cycle usage in GB from your VPS portal.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                TextField("Official GB", text: $ui.officialGB)
                    .textFieldStyle(.roundedBorder)
                Button("Apply") {
                    ui.calibrationNotice = monitor.calibrate(ui.officialGB) ? "Calibrated" : "Invalid value or stale server snapshot"
                    if ui.calibrationNotice == "Calibrated" { ui.officialGB = "" }
                }.disabled(!monitor.fresh)
                Button("Clear") { monitor.clearCalibration(); ui.calibrationNotice = "Calibration cleared" }
                    .disabled(monitor.calibratedAt == nil)
            }
            if !ui.calibrationNotice.isEmpty {
                Text(ui.calibrationNotice).font(.caption).foregroundStyle(.secondary)
            }
            Stepper("Billing reset day (UTC): \(monitor.resetDay)", value: $monitor.resetDay, in: 1...31)
                .font(.caption)
            Text("Changing the reset day clears existing calibration.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var security: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let s = monitor.snapshot, monitor.fresh, let audit = s.audit {
                let auditFresh = audit.saved > 0 && s.now >= audit.saved && s.now - audit.saved <= 180
                let required = ["exposure", "ssh", "peers", "config", "updates", "backup", "microcode", "kernel"]
                HStack {
                    Text("Security Checks").font(.headline)
                    Button("Check") { Task { await monitor.refresh() } }
                        .controlSize(.small)
                        .disabled(monitor.busy)
                    Spacer()
                    Text(!auditFresh ? "Stale" : required.allSatisfy { audit.checks[$0] == "ok" } ? "All Passing" : "Review Needed")
                        .foregroundStyle(.secondary)
                }
                auditRow("Firewall Exposure", key: "exposure", audit: audit, fresh: auditFresh, ok: "Verified")
                auditRow("SSH Policy", key: "ssh", audit: audit, fresh: auditFresh)
                auditRow("Identities", key: "peers", audit: audit, fresh: auditFresh, ok: "\(s.peers) WG · \(s.clients.count) VLESS")
                auditRow("Config Integrity", key: "config", audit: audit, fresh: auditFresh)
                auditRow("Auto Security Updates", key: "updates", audit: audit, fresh: auditFresh, ok: "Current")
                auditRow("Encrypted Backup", key: "backup", audit: audit, fresh: auditFresh, ok: audit.backup.map { stamp($0) } ?? "Unset")
                auditRow("Host Microcode", key: "microcode", audit: audit, fresh: auditFresh)
                auditRow("Kernel", key: "kernel", audit: audit, fresh: auditFresh)
                row("Watchdog Timer", s.services["svp-watch.timer"] == true ? "Active" : "Check", state: s.services["svp-watch.timer"])
                Text("Checked \(stamp(audit.saved)) · since \(stamp(audit.since))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                Text(s.now - audit.since < 86400 ? "Last 24h (since start)" : "Last 24 Hours").font(.headline)
                countRow("SSH Auth Failures", audit.counts["login"])
                countRow("Unknown WG Peers", audit.counts["unknown"], unit: "")
                countRow("Peer Drift Alerts", audit.counts["peer"])
                countRow("Config Drift Alerts", audit.counts["config"])
                countRow("Traffic Alerts", audit.counts["traffic"])
                Button(ui.showEvents ? "Hide Event Log" : "Show Event Log (up to 48)") { ui.showEvents.toggle() }
                    .buttonStyle(.link)
                if ui.showEvents {
                    if audit.events.isEmpty {
                        Text("No events recorded").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(audit.events) { event in
                            HStack(alignment: .top) {
                                Text(event.title + (event.count > 1 ? " ×\(event.count)" : ""))
                                Spacer()
                                Text(stamp(event.at)).foregroundStyle(.secondary)
                            }.font(.caption)
                        }
                    }
                }
            } else {
                unavailable
                Text("Server did not return security audit telemetry.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !monitor.warnings.isEmpty {
                ForEach(monitor.warnings, id: \.self) { warning in
                    Text(warning).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            Toggle("Poll in background when closed", isOn: $monitor.backgroundEnabled)
                .toggleStyle(.switch)
                .controlSize(.small)
            HStack {
                Text("Notifications")
                Spacer()
                Text(monitor.notificationStatus).foregroundStyle(.secondary)
                Button(monitor.notificationStatus == "Enabled" ? "Allowed" : "Enable") { Task { await monitor.requestNotifications() } }
                    .disabled(monitor.notificationStatus == "Enabled")
                    .controlSize(.small)
            }
            Text("VPS audits every 60s; MenuBar polls every 5m while closed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func auditRow(_ title: String, key: String, audit: Audit, fresh: Bool, ok: String = "OK") -> some View {
        let status = fresh
            ? (key == "backup" && audit.backup == nil && audit.checks[key] == "ok" ? "unknown" : (audit.checks[key] ?? "unknown"))
            : "stale"
        let statusText: String = {
            switch status {
            case "ok": return ok
            case "change": return "Changed"
            case "failed": return "Failed"
            case "stale": return "Stale"
            case "pending":
                if key == "microcode" { return "Pending" }
                if key == "kernel" { return "Reboot" }
                return "Pending"
            default: return key == "backup" ? "Unset" : "Unknown"
            }
        }()
        return row(title, statusText, state: status == "ok" ? true : (status == "unknown" ? nil : false))
    }

    private func countRow(_ title: String, _ count: Int?, unit: String = "") -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(count.map { $0 < 0 ? "Unknown" : "\($0)" + unit } ?? "Unknown").foregroundStyle(.secondary)
        }.font(.callout)
    }

    private func stamp(_ seconds: Int64) -> String {
        guard seconds > 0 else { return "Unknown" }
        return date(Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    private func date(_ value: Date) -> String {
        value.formatted(date: .abbreviated, time: .shortened)
    }

    private var unavailable: some View {
        Label("No recent data — check control tunnel", systemImage: "questionmark.circle")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    }

    private func row(_ title: String, _ value: String, state: Bool?) -> some View {
        HStack {
            indicator(state)
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }

    private func indicator(_ ok: Bool?) -> some View {
        Circle().fill(ok.map { $0 ? Color.green : Color.orange } ?? Color.secondary).frame(width: 8, height: 8)
    }

    private func resource(_ name: String, _ value: Double) -> some View {
        HStack(spacing: 5) {
            Text(name).foregroundStyle(.secondary)
            Text(String(format: "%.0f%%", value)).monospacedDigit().bold()
        }.font(.callout)
    }
}

private struct MenuPanelSizer: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, bounds.height > 0 else { return }
                let delta = ceil(bounds.height) - window.contentRect(forFrameRect: window.frame).height
                guard abs(delta) >= 1 else { return }
                var frame = window.frame
                frame.origin.y -= delta
                frame.size.height += delta
                window.setFrame(frame, display: true)
            }
        }
    }
}
