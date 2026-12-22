import Foundation
import SwiftUI

enum ChannelKind: String {
    case tailscale = "Tailscale"
    case wireguard = "WG Rescue"
}

struct PingPoint: Decodable {
    let ts: Int64
    let ms: Double?
    let jitter: Double?
    let loss: Double
}

struct PingTarget: Decodable, Identifiable {
    let id: String
    let name: String
    var short: String? = nil
    let group: String
    let ip: String
    let color: String
    let last_ms: Double?
    let last_jitter: Double?
    let last_loss: Double?
    let avg_ms: Double?
    let max_ms: Double?
    let loss_1h: Double?
    let points: [PingPoint]

    var shortName: String {
        switch id {
        case "sh_ct": return "SH Telecom"
        case "gd_ct": return "GD Telecom"
        case "zj_cu": return "East Unicom"
        case "sh_cm": return "SH Mobile"
        case "cf_global": return "Global CF"
        default: return short ?? name
        }
    }

    var lineColor: Color {
        switch id {
        case "sh_ct": return .cyan
        case "gd_ct": return .indigo
        case "zj_cu": return .orange
        case "sh_cm": return .mint
        case "cf_global": return .purple
        default: return .blue
        }
    }

    var latencyColor: Color {
        guard let ms = last_ms else { return .red }
        if group == "GLOBAL" {
            if ms < 20 { return .green }
            if ms < 60 { return .orange }
            return .red
        }
        if ms < 165 { return .green }
        if ms < 220 { return .orange }
        return .red
    }

    var lossColor: Color {
        guard let loss = last_loss else { return .secondary }
        if loss == 0 { return .green }
        if loss < 15 { return .orange }
        return .red
    }
}

struct PingSummary: Decodable {
    let interval_sec: Int?
    let window_min: Int?
    let updated_at: Int64?
    let targets: [PingTarget]
}

struct TailscalePeer: Decodable, Identifiable {
    let hostname: String
    let os: String
    let conn_type: String
    let relay: String
    let ips: [String]
    let online: Bool
    let active: Bool
    let rx: Int64
    let tx: Int64

    var id: String { hostname + "-" + (ips.first ?? "") }
}

struct TailscaleStatus: Decodable {
    let state: String
    let hostname: String?
    let ips: [String]?
    let online: Bool?
    let ssh_enabled: Bool?
    let auto_update: Bool?
    let peers: [TailscalePeer]
}

struct DashboardEnvelope: Decodable {
    let ok: Bool
    let quota_gb: Int?
    let quota_bytes: Int64?
    let panel: Snapshot
    let ping: PingSummary?
    let tailscale: TailscaleStatus?
}

struct FetchEnvelope {
    let snapshot: Snapshot
    let ping: PingSummary?
    let tailscale: TailscaleStatus?
    let channel: ChannelKind
    let rttMs: Int?
}
