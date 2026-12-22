import SwiftUI

private final class MenuUI: ObservableObject {
    @Published var section = 0
    @Published var officialGB = ""
    @Published var calibrationNotice = ""
    @Published var showEvents = false
    @Published var pingFilterCN = true
    @Published var selectedPingID: String? = nil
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
        VStack(alignment: .leading, spacing: 9) {
            header
            Picker("Tab", selection: $ui.section) {
                Text("Overview").tag(0)
                Text("Routes").tag(1)
                Text("Traffic").tag(2)
                Text("Security").tag(3)
            }.pickerStyle(.segmented).labelsHidden()

            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    switch ui.section {
                    case 1: network
                    case 2: traffic
                    case 3: security
                    default: overview
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 430)
            .id(ui.section)

            if let d = monitor.pending { confirmation(d) }

            if !monitor.notice.isEmpty {
                HStack(spacing: 6) {
                    Text(monitor.notice).font(.caption)
                    Spacer()
                    Button("OK") { monitor.notice = "" }.buttonStyle(.link).font(.caption)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
            }

            Divider()
            HStack(spacing: 12) {
                if let url = Connection.console {
                    Link(destination: url) { Label("Provider Console", systemImage: "server.rack") }
                        .help("Open your VPS provider portal for power & billing")
                }
                if let dash = Connection.dashboardURL {
                    Link(destination: dash) { Label("Web Panel", systemImage: "globe") }
                        .help("Open the private Tailscale web dashboard")
                }
                if Connection.console == nil && Connection.dashboardURL == nil {
                    Text("Out-of-Band · Zero Public Panel").foregroundStyle(.secondary)
                }
                Spacer()
                Text(monitor.channel == .tailscale ? "Tailscale HTTPS" : "WireGuard + SSH")
                    .foregroundStyle(.secondary)
            }.font(.caption)
        }
        .padding(14)
        .frame(width: 364)
        .fixedSize(horizontal: false, vertical: true)
        .background { MenuPanelSizer() }
        .task { await monitor.run() }
        .onChange(of: ui.section) { _, _ in monitor.pending = nil }
        .onChange(of: monitor.resetDay) { _, _ in ui.calibrationNotice = "" }
        .onDisappear { monitor.pending = nil }
    }

    // MARK: - Header
    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: VPSMonitorApp.mark)
                .renderingMode(.original)
                .resizable()
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(monitor.snapshot?.node_name?.isEmpty == false ? monitor.snapshot!.node_name! : monitor.profile.title)
                        .font(.system(size: 13.5, weight: .bold))
                        .lineLimit(1)
                    channelPill
                }
                Text(headerSubtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if monitor.busy { ProgressView().controlSize(.mini) }
            if let dash = Connection.dashboardURL {
                Link(destination: dash) { Image(systemName: "globe") }
                    .help("Open private Tailscale web dashboard")
            }
            Button { Task { await monitor.refresh(forceFresh: true) } } label: { Image(systemName: "arrow.clockwise") }
                .disabled(monitor.busy)
                .help("Refresh server status now")
            Button { NSApplication.shared.terminate(nil) } label: { Image(systemName: "xmark.circle") }
                .help("Quit VPSMonitor")
        }.buttonStyle(.borderless)
    }

    private var channelPill: some View {
        let text: String
        let color: Color
        if monitor.failed {
            text = "Offline"; color = .orange
        } else if !monitor.fresh {
            text = "Checking"; color = .secondary
        } else if monitor.channel == .tailscale {
            text = monitor.rttMs.map { "TS \($0)ms" } ?? "Tailscale"
            color = .green
        } else {
            text = "WG Rescue"; color = .blue
        }
        return pill(text, color: color)
    }

    private var headerSubtitle: String {
        var parts = [monitor.profile.subtitle]
        if let s = monitor.snapshot, monitor.fresh {
            parts.append("up " + duration(s.uptime))
            if monitor.tailscale?.ssh_enabled == false { parts.append("443 Only") }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Tab 0: Compact Bento Overview
    private var overview: some View {
        VStack(alignment: .leading, spacing: 8) {
            if monitor.failed {
                Label("Control tunnel unreachable; device actions locked", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            if let s = monitor.snapshot, monitor.fresh {
                if let warning = monitor.warnings.first {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }

                // Bento 1: Cycle Quota Card + Live Rate & Optional TCP Probe
                if let meter = monitor.usage {
                    bentoCard {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Cycle Usage").font(.caption).foregroundStyle(.secondary)
                            Text(bytes(meter.used)).font(.system(size: 14, weight: .bold, design: .monospaced))
                            Text("/ " + bytes(meter.quota)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            Spacer()
                            pill(
                                String(format: "%.1f%%", meter.fraction * 100),
                                color: meter.fraction >= 0.85 ? .red : (meter.fraction >= 0.65 ? .orange : .green)
                            )
                        }
                        QuotaBar(rx: meter.rx, tx: meter.tx, fraction: meter.fraction)
                        HStack(spacing: 6) {
                            Text("Left " + bytes(max(0, meter.remaining)))
                            Text("·").foregroundStyle(.tertiary)
                            Text("↓" + (monitor.rate.map { bytes($0.0) + "/s" } ?? "—") + " ↑" + (monitor.rate.map { bytes($0.1) + "/s" } ?? "—"))
                            Spacer(minLength: 2)
                            if monitor.hasLoonProbe { tcpMiniChip }
                        }
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                }

                // Bento 2: 3-Column Inline CPU | RAM | Disk
                bentoCard {
                    HStack(spacing: 0) {
                        resourceColumn(
                            title: "CPU",
                            pct: s.cpu,
                            sub: String(format: "%.1f%%", s.cpu)
                        )
                        Divider().frame(height: 30).padding(.horizontal, 8)
                        let memPct = 100 * Double(s.used) / Double(max(1, s.memory))
                        resourceColumn(
                            title: "RAM",
                            pct: memPct,
                            sub: "\(compactBytes(s.used))/\(compactBytes(s.memory))"
                        )
                        Divider().frame(height: 30).padding(.horizontal, 8)
                        let diskPct = 100 * Double(s.occupied) / Double(max(1, s.space))
                        resourceColumn(
                            title: "Disk",
                            pct: diskPct,
                            sub: "Free \(compactBytes(max(0, s.space - s.occupied)))"
                        )
                    }
                }

                // Bento 3: Compact Return-Route Ping & Loss Strip (tap -> Routes tab)
                bentoCard {
                    Button { ui.section = 1 } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text("Return-Route Ping").font(.caption).fontWeight(.semibold).foregroundStyle(.primary)
                                if let targets = monitor.ping?.targets.filter({ $0.group == "CN" }), !targets.isEmpty {
                                    let maxLoss = targets.compactMap(\.last_loss).max() ?? 0
                                    pill(
                                        maxLoss == 0 ? "0% Loss" : String(format: "%.0f%% Loss", maxLoss),
                                        color: maxLoss == 0 ? .green : (maxLoss < 15 ? .orange : .red)
                                    )
                                }
                                Spacer()
                                Text("Chart ›").font(.caption2).foregroundStyle(.secondary)
                            }
                            if let targets = monitor.ping?.targets.filter({ $0.group == "CN" }), !targets.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(targets) { t in
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 3) {
                                                Circle().fill(t.lineColor).frame(width: 5, height: 5)
                                                Text(t.shortName).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            Text(t.last_ms.map { String(format: "%.0fms", $0) } ?? "Timeout")
                                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                                .foregroundStyle(t.latencyColor)
                                            Text((t.last_loss ?? 0) == 0 ? "0% loss" : String(format: "%.0f%% loss", t.last_loss ?? 0))
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundStyle(t.lossColor)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            } else {
                                Text(
                                    monitor.channel == .wireguard
                                        ? "Connected via WG Rescue · enable Tailscale Serve HTTPS to stream live ping"
                                        : "Loading return-route latency telemetry..."
                                )
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                // Bento 4: 2x2 Dynamic Proxy Device Control Grid
                let pairs = stride(from: 0, to: s.clients.count, by: 2).map { i in
                    Array(s.clients[i..<min(i + 2, s.clients.count)])
                }
                VStack(spacing: 7) {
                    ForEach(Array(pairs.enumerated()), id: \.offset) { _, rowDevices in
                        HStack(spacing: 7) {
                            ForEach(rowDevices) { device in
                                deviceTile(device, verified: s.verified)
                            }
                            if rowDevices.count == 1 { Spacer().frame(maxWidth: .infinity) }
                        }
                    }
                }
            } else if !monitor.failed {
                unavailable
            }
        }
    }

    private var tcpMiniChip: some View {
        HStack(spacing: 4) {
            indicator(monitor.testing || monitor.primaryPaused ? nil : monitor.nodeOK)
            Button(monitor.testing ? "Probing" : (monitor.nodeOK == true ? "TCP OK" : "Test TCP")) {
                Task { await monitor.probe() }
            }
            .buttonStyle(.link)
            .font(.system(size: 10))
            .disabled(monitor.testing || monitor.primaryPaused)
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

    private func deviceTile(_ device: Device, verified: Bool) -> some View {
        let isOnline = device.online == true && !device.paused
        let borderColor: Color = device.paused ? .orange.opacity(0.45) : (isOnline ? .green.opacity(0.4) : .secondary.opacity(0.18))
        let bgColor: Color = device.paused ? .orange.opacity(0.08) : .clear
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Circle()
                    .fill(device.paused ? Color.orange : (isOnline ? Color.green : Color.secondary.opacity(0.5)))
                    .frame(width: 6, height: 6)
                Image(systemName: iconName(for: device.id))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(device.displayName(using: monitor.profile.deviceLabels))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button(device.action) { monitor.pending = device }
                    .controlSize(.mini)
                    .tint(device.paused ? .green : .orange)
                    .disabled(!verified || monitor.busy)
            }
            HStack(spacing: 4) {
                Text("↓" + (device.download.map(compactBytes) ?? "—") + " ↑" + (device.upload.map(compactBytes) ?? "—"))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(device.paused ? "Paused" : (isOnline ? "Online" : "Idle"))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(device.paused ? .orange : (isOnline ? .green : .secondary))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.38), in: RoundedRectangle(cornerRadius: 9))
        .background(bgColor, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(borderColor, lineWidth: 0.8))
    }

    // MARK: - Tab 1: Routes (Ping, Loss & Tailnet)
    private var network: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let ping = monitor.ping, !ping.targets.isEmpty {
                HStack {
                    Text("Route Latency & Loss").font(.subheadline).fontWeight(.semibold)
                    Spacer()
                    Picker("Routes", selection: $ui.pingFilterCN) {
                        Text("CN Routes").tag(true)
                        Text("All").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 140)
                    .controlSize(.small)
                    .onChange(of: ui.pingFilterCN) { _, _ in ui.selectedPingID = nil }
                }

                let cnTargets = ping.targets.filter { $0.group == "CN" }
                let globalTargets = ping.targets.filter { $0.group != "CN" }
                let cnPairs = stride(from: 0, to: cnTargets.count, by: 2).map { i in
                    Array(cnTargets[i..<min(i + 2, cnTargets.count)])
                }
                VStack(spacing: 6) {
                    ForEach(Array(cnPairs.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 6) {
                            ForEach(row) { t in pingTile(t, wide: false) }
                        }
                    }
                    ForEach(globalTargets) { t in pingTile(t, wide: true) }
                }

                let visibleTargets: [PingTarget] = {
                    if let sel = ui.selectedPingID {
                        return ping.targets.filter { $0.id == sel }
                    }
                    return ui.pingFilterCN ? cnTargets : ping.targets
                }()

                bentoCard {
                    PingChart(
                        targets: visibleTargets,
                        autoScaleCN: ui.pingFilterCN || (visibleTargets.count == 1 && visibleTargets.first?.group == "CN")
                    )
                }
            } else {
                bentoCard {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("No ping data yet", systemImage: "waveform.path.ecg")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text("Configure dashboardURL in profile.json and connect to your private Tailnet to stream live return-route telemetry.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let ts = monitor.tailscale {
                bentoCard {
                    HStack {
                        Text("Tailnet Topology").font(.caption).fontWeight(.semibold)
                        Spacer()
                        pill(
                            ts.ssh_enabled == false ? "SSH Off · 443 Only" : "SSH Enabled",
                            color: ts.ssh_enabled == false ? .green : .orange
                        )
                        if ts.auto_update == true { pill("Auto-Update", color: .blue) }
                    }
                    HStack {
                        indicator(ts.online)
                        Text(ts.hostname ?? "vps-node").font(.caption).fontWeight(.semibold)
                        Text(ts.ips?.first ?? "100.64.0.1")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("VPS").font(.caption2).foregroundStyle(.secondary)
                    }
                    ForEach(ts.peers) { peer in
                        HStack(spacing: 6) {
                            indicator(peer.online)
                            Text(peer.hostname).font(.caption)
                            Text(peer.ips.first ?? "")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer()
                            let cTxt = peer.conn_type == "direct" ? "P2P" : (peer.conn_type == "relay" ? "DERP" : "Idle")
                            pill(cTxt, color: peer.conn_type == "direct" ? .green : (peer.conn_type == "relay" ? .orange : .secondary))
                        }
                    }
                }
            }
        }
    }

    private func pingTile(_ t: PingTarget, wide: Bool) -> some View {
        let isSelected = ui.selectedPingID == t.id
        let isDimmed = ui.selectedPingID != nil && !isSelected
        return Button {
            ui.selectedPingID = isSelected ? nil : t.id
        } label: {
            Group {
                if wide {
                    HStack(spacing: 8) {
                        Circle().fill(t.lineColor).frame(width: 7, height: 7)
                        Text(t.name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                        Text(t.ip).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        Spacer()
                        Text(t.last_ms.map { String(format: "%.1fms", $0) } ?? "Timeout")
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(t.latencyColor)
                        pill((t.last_loss ?? 0) == 0 ? "0%" : String(format: "%.0f%%", t.last_loss ?? 0), color: t.lossColor)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Circle().fill(t.lineColor).frame(width: 6, height: 6)
                            Text(t.shortName).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            Spacer()
                            pill((t.last_loss ?? 0) == 0 ? "0%" : String(format: "%.0f%%", t.last_loss ?? 0), color: t.lossColor)
                        }
                        HStack(alignment: .firstTextBaseline) {
                            Text(t.last_ms.map { String(format: "%.1fms", $0) } ?? "Timeout")
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundStyle(t.latencyColor)
                            Spacer()
                            Text("±" + (t.last_jitter.map { String(format: "%.1f", $0) } ?? "-") + " / avg " + (t.avg_ms.map { String(format: "%.0f", $0) } ?? "-"))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.15), lineWidth: 0.8))
            .opacity(isDimmed ? 0.45 : 1.0)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Confirmation Banner (pinned outside ScrollView)
    @ViewBuilder private func confirmation(_ d: Device) -> some View {
        let name = d.displayName(using: monitor.profile.deviceLabels)
        VStack(alignment: .leading, spacing: 6) {
            Text("\(d.action) proxy for \(name)?").font(.subheadline).bold()
            Text(
                d.paused
                    ? "Restores TCP proxy access for this device. Reloading the proxy may briefly interrupt other active sessions."
                    : "Pauses TCP proxy access for this device. Reloading the proxy may briefly interrupt other active sessions."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { monitor.pending = nil }.controlSize(.small)
                Button("Confirm " + d.action) {
                    monitor.pending = nil
                    Task { await monitor.refresh(d) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(d.paused ? .blue : .red)
                .disabled(monitor.busy)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Tab 2: Traffic & Quota Calibration
    private var traffic: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let s = monitor.snapshot, monitor.fresh, let meter = monitor.usage {
                bentoCard {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Estimated Cycle").font(.subheadline).fontWeight(.semibold)
                        Spacer()
                        Text(bytes(meter.used)).font(.system(size: 14, weight: .bold, design: .monospaced))
                        Text("/ " + bytes(meter.quota)).font(.caption).foregroundStyle(.secondary)
                    }
                    QuotaBar(rx: meter.rx, tx: meter.tx, fraction: meter.fraction)
                    HStack {
                        Text("Remaining ~" + bytes(max(0, meter.remaining)))
                        Spacer()
                        Text(String(format: "%.1f%%", meter.fraction * 100)).monospacedDigit()
                    }.font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text("↓ RX " + bytes(meter.rx)).foregroundStyle(.cyan)
                        Spacer()
                        Text("↑ TX " + bytes(meter.tx)).foregroundStyle(.indigo)
                    }.font(.caption).monospacedDigit()
                    Text("Raw NIC bytes since UTC \(meter.since) · updated \(stamp(meter.saved))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(monitor.calibratedAt.map { "Calibrated on " + date($0) } ?? "Not calibrated against provider portal")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let h = s.history {
                    bentoCard {
                        TrafficChart(days: h.days)
                        Text("Last 7 UTC days · tracked since \(h.since) · verify billing in provider portal")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                unavailable
            }

            bentoCard {
                Text("Provider Quota Calibration").font(.caption).fontWeight(.semibold)
                HStack(spacing: 6) {
                    TextField("Official GB", text: $ui.officialGB)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    Button("Apply") {
                        ui.calibrationNotice = monitor.calibrate(ui.officialGB) ? "Calibrated" : "Invalid value or stale snapshot"
                        if ui.calibrationNotice == "Calibrated" { ui.officialGB = "" }
                    }
                    .controlSize(.small)
                    .disabled(!monitor.fresh)
                    Button("Clear") { monitor.clearCalibration(); ui.calibrationNotice = "Calibration cleared" }
                        .controlSize(.small)
                        .disabled(monitor.calibratedAt == nil)
                }
                if !ui.calibrationNotice.isEmpty {
                    Text(ui.calibrationNotice).font(.caption2).foregroundStyle(.secondary)
                }
                Stepper("Billing reset day (UTC): \(monitor.resetDay)", value: $monitor.resetDay, in: 1...31)
                    .font(.caption)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Tab 3: Security & Notifications
    private var security: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let s = monitor.snapshot, monitor.fresh, let audit = s.audit {
                let auditFresh = audit.saved > 0 && s.now >= audit.saved && s.now - audit.saved <= 180
                let required = ["exposure", "ssh", "peers", "config", "updates", "backup", "microcode", "kernel"]
                bentoCard {
                    HStack {
                        Text("Security Baseline").font(.subheadline).fontWeight(.semibold)
                        Button("Check") { Task { await monitor.refresh(forceFresh: true) } }
                            .controlSize(.mini)
                            .disabled(monitor.busy)
                        Spacer()
                        pill(
                            !auditFresh ? "Stale" : (required.allSatisfy { audit.checks[$0] == "ok" } ? "All Passing" : "Review Needed"),
                            color: !auditFresh ? .orange : (s.verified ? .green : .orange)
                        )
                    }
                    let items: [(String, String, String)] = [
                        ("Firewall", "exposure", "Locked"),
                        ("SSH Policy", "ssh", "OK"),
                        ("Identities", "peers", "\(s.peers) WG · \(s.clients.count) VLESS"),
                        ("Config", "config", "Intact"),
                        ("Updates", "updates", "Current"),
                        ("Kernel", "kernel", "Current"),
                        ("Microcode", "microcode", "OK"),
                        ("Backup", "backup", audit.backup.map { stamp($0) } ?? "Unset"),
                    ]
                    let pairs = stride(from: 0, to: items.count, by: 2).map { i in Array(items[i..<min(i + 2, items.count)]) }
                    VStack(spacing: 5) {
                        ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                            HStack(spacing: 6) {
                                ForEach(pair, id: \.1) { item in
                                    auditChip(item.0, key: item.1, audit: audit, fresh: auditFresh, ok: item.2)
                                }
                            }
                        }
                    }
                    HStack {
                        indicator(s.services["svp-watch.timer"])
                        Text("Watchdog Timer").font(.caption)
                        Spacer()
                        Text("Checked \(stamp(audit.saved))").font(.caption2).foregroundStyle(.secondary)
                    }
                }

                bentoCard {
                    Text(s.now - audit.since < 86400 ? "Last 24h (since start)" : "Last 24 Hours")
                        .font(.caption)
                        .fontWeight(.semibold)
                    HStack(spacing: 6) {
                        countPill("Auth Fail", audit.counts["login"])
                        countPill("Unknown WG", audit.counts["unknown"])
                        countPill("Config", audit.counts["config"])
                        countPill("Traffic", audit.counts["traffic"])
                    }
                    Button(ui.showEvents ? "Hide Event Log" : "Show Event Log (\(audit.events.count))") { ui.showEvents.toggle() }
                        .buttonStyle(.link)
                        .font(.caption)
                    if ui.showEvents {
                        if audit.events.isEmpty {
                            Text("No events recorded").font(.caption2).foregroundStyle(.secondary)
                        } else {
                            ForEach(audit.events.prefix(20)) { event in
                                HStack(alignment: .top) {
                                    Text(event.title + (event.count > 1 ? " ×\(event.count)" : ""))
                                    Spacer()
                                    Text(stamp(event.at)).foregroundStyle(.secondary)
                                }.font(.caption2)
                            }
                        }
                    }
                }
            } else {
                unavailable
            }

            if !monitor.warnings.isEmpty {
                ForEach(monitor.warnings, id: \.self) { warning in
                    Text(warning).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }

            bentoCard {
                Toggle("Poll in background when closed (5m)", isOn: $monitor.backgroundEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
                HStack {
                    Text("Notifications").font(.caption)
                    Spacer()
                    Text(monitor.notificationStatus).font(.caption).foregroundStyle(.secondary)
                    Button(monitor.notificationStatus == "Enabled" ? "Allowed" : "Enable") { Task { await monitor.requestNotifications() } }
                        .disabled(monitor.notificationStatus == "Enabled")
                        .controlSize(.mini)
                }
            }
        }
    }

    // MARK: - Helpers
    private func bentoCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.38), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.14), lineWidth: 0.7))
    }

    private func resourceColumn(title: String, pct: Double, sub: String) -> some View {
        let clamped = min(100, max(0, pct))
        let color: Color = clamped >= 85 ? .red : (clamped >= 65 ? .orange : .green)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 10.5)).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.0f%%", clamped)).font(.system(size: 11.5, weight: .bold, design: .monospaced))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.18))
                    Capsule().fill(color).frame(width: max(3, geo.size.width * CGFloat(clamped / 100)))
                }
            }.frame(height: 4)
            Text(sub).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
        }.frame(maxWidth: .infinity)
    }

    private func auditChip(_ title: String, key: String, audit: Audit, fresh: Bool, ok: String) -> some View {
        let status = fresh
            ? (key == "backup" && audit.backup == nil && audit.checks[key] == "ok"
                ? "unknown" : (audit.checks[key] ?? "unknown"))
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
        let state: Bool? = status == "ok" ? true : (status == "unknown" ? nil : false)
        return HStack(spacing: 5) {
            indicator(state)
            Text(title).font(.system(size: 11))
            Spacer(minLength: 2)
            Text(statusText).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 7))
    }

    private func countPill(_ title: String, _ count: Int?) -> some View {
        let val = count.map { $0 < 0 ? "?" : "\($0)" } ?? "?"
        let warn = (count ?? 0) > 0
        return VStack(spacing: 1) {
            Text(val).font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(warn ? .orange : .primary)
            Text(title).font(.system(size: 9.5)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 7))
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func compactBytes(_ n: Int64) -> String {
        let absN = Double(abs(n))
        if absN >= 1e9 { return String(format: "%.1fG", absN / 1e9) }
        if absN >= 1e6 { return String(format: "%.0fM", absN / 1e6) }
        if absN >= 1e3 { return String(format: "%.0fK", absN / 1e3) }
        return "\(n)B"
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

    private func indicator(_ ok: Bool?) -> some View {
        Circle().fill(ok.map { $0 ? Color.green : Color.orange } ?? Color.secondary).frame(width: 6.5, height: 6.5)
    }
}

private struct QuotaBar: View {
    let rx: Int64
    let tx: Int64
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let totalFrac = min(1.0, max(0.0, fraction))
            let visualW = totalFrac > 0 ? max(6, w * CGFloat(totalFrac)) : 0
            let sum = Double(max(1, rx + tx))
            let rxW = visualW * CGFloat(Double(max(0, rx)) / sum)
            let txW = max(0, visualW - rxW)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                HStack(spacing: 0) {
                    Rectangle().fill(Color.cyan).frame(width: rxW)
                    Rectangle().fill(Color.indigo).frame(width: txW)
                }
                .clipShape(Capsule())
                HStack {
                    Spacer()
                    Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 0.7)
                    Spacer()
                    Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 0.7)
                    Spacer()
                    Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 0.7)
                    Spacer()
                }
            }
        }
        .frame(height: 7)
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
