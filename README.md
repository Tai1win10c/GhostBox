# GhostBox

<p align="center">
  <strong>Zero-Exposure Dual-Stack VPS Proxy &amp; Out-of-Band Operations Suite</strong>
</p>

<p align="center">
  <strong>English</strong> | <a href="README.zh-TW.md">繁體中文</a>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Core-sing--box%201.14+-10b981.svg" alt="sing-box 1.14+">
  <img src="https://img.shields.io/badge/OS-Ubuntu%20%7C%20Debian-orange.svg" alt="Ubuntu / Debian">
  <a href="https://x.com/tai1win10c"><img src="https://img.shields.io/badge/X-@tai1win10c-000000.svg?logo=x&logoColor=white" alt="Follow on X"></a>
</p>

**GhostBox** is a hardened, zero-public-panel, anti-bandwidth-theft VPS proxy and out-of-band management suite built purely on native Linux primitives (`nftables`, `systemd` sandboxing, kernel `WireGuard`, native `TCP BBR + FQ`, `unattended-upgrades`) and the official `sing-box` binary — **zero opaque third-party one-click scripts**.

It includes a **two-phase anti-lockout automated installer**, a **complete manual step-by-step runbook**, an **AI-native operations playbook (`AGENTS.md`)**, and two optional private management consoles (**Tailscale-only Web Dashboard** and a **macOS MenuBar App**).

---

## Architecture Overview

```mermaid
flowchart LR
    subgraph Client["Client Devices (macOS / iOS / Android / Linux / Windows)"]
        ProxyApp["Proxy Clients\n(Loon / sing-box)"]
        AdminSSH["Admin & Panel CLI\n(wg-dualstack-proxy.py\nRootless Memory-Pipe Tunnel)"]
        MenuBar["Optional: macOS MenuBar\nVPSMonitor.app"]
        Browser["Optional: Mobile / Desktop Web\n(Private Tailnet Only)"]
    end

    subgraph Public["Public NIC (Default DROP — Ports 22 / 80 / 443 / 8787 Invisible)"]
        P1["High Random TCP Port\nSYN Guard: 15/s per IP · 50/s global"]
        P2["High Random UDP Port\nSilent Drop Without Valid Key"]
    end

    subgraph VPS["Target VPS (Ubuntu 22.04–26.04 / Debian 12–13)"]
        SB["svp-reality (sing-box)\nVLESS + REALITY + Vision\nUnprivileged Sandbox · UID Egress Filter"]
        Nginx["svp-local-tls (Nginx)\n127.0.0.1 TLS 1.3 404\nAll Off-Loopback Egress Dropped"]
        Meter["svp-meter\n127.0.0.1 Zero-Access-Log Byte Counter"]
        WG["wg0 (WireGuard)\nManagement Only · No Forward / No NAT"]
        SSHD["sshd (Tunnel-Only)\nadmin Key / panel Restricted ForceCommand"]
        Watch["svp-watch (Every 60s)\nDual-Layer SHA-256 Tamper Watchdog"]
        Dash["Optional: svp-dashboard\n127.0.0.1:8787 · 30s Ping Monitor\nTailscale Serve TCP 443 Only"]
    end

    ProxyApp -->|"VLESS + REALITY + Vision\n(IPv4 / IPv6 Dual-Stack)"| P1 --> SB
    SB -->|"Unauthenticated / Probe Fallback"| Nginx
    SB -.->|"Aggregate Per-Device Bytes Only"| Meter
    AdminSSH -->|"IPv6-First / 3.5s IPv4 Fallback"| P2 --> WG --> SSHD
    MenuBar -->|"Primary: Tailscale HTTPS\nFailover: WG + SSH"| Dash
    MenuBar -.->|"WG Rescue Fallback"| AdminSSH
    SSHD -->|"svp-panel (status / pause / resume)"| Watch
    Browser -->|"Tailscale Serve HTTPS\n(tailscale0 443 Only · Funnel Off)"| Dash --> SSHD
```

---

## Why GhostBox? (Comparison with Typical One-Click Scripts)

| Security Dimension | Typical One-Click Scripts / Panels | GhostBox |
|---|---|---|
| **Anti-Bandwidth-Theft REALITY Fallback** | Points REALITY fallback to external websites or shared Cloudflare CDNs, risking unauthorized traffic drain when probed | **Closed Loopback Fallback**: unauthenticated probes terminate at a loopback-only `127.0.0.1` Nginx TLS 1.3 responder returning `404` immediately, with `nftables` UID rules dropping all off-loopback egress — **100% immune to fallback traffic theft** |
| **Public Attack Surface & SSH Stealth** | Leaves ports `22`, `80`, `443`, or web panels open to constant internet scanning and brute-force attacks | **Default-DROP Public NIC**: `22`, `80`, `443`, and `8787` are silently dropped on the public interface; administration runs strictly over an isolated `WireGuard` management tunnel (`ip_forward=0`, no NAT, silent to scanners) |
| **Privilege Separation** | Routine status checks or device toggles require full `root` credentials | **Dual Management Identities**: `admin` Ed25519 key for maintenance vs. `panel` Ed25519 key locked via `sshd Match Address + ForceCommand` to strictly allow `status`, `pause <device>`, and `resume <device>` |
| **Tamper Detection & Anomaly Alerts** | Firewall edits, injected SSH keys, or silent traffic spikes go unnoticed | **Dual-Layer SHA-256 Integrity Baseline**: `svp-watch` audits `nftables`, WireGuard peers, SSH configs, manifests, and `sing-box` binaries every minute; any mismatch locks panel mutations and alerts on 5-min surges or unmatched idle traffic |
| **Strict Zero-Access-Log Privacy** | Proxy logs or panels retain browsing domains, IPs, and connection histories | **Zero Destination Logging**: `sing-box` and fallback Nginx disable access logging; `svp-meter` tracks only aggregate per-device upload/download bytes and online status over `127.0.0.1` |
| **Congestion Control** | Bloated sysctl scripts inject aggressive TCP/UDP buffers causing memory pressure or instability | **Native Linux `TCP BBR + FQ`**: persists only `default_qdisc = fq` and `tcp_congestion_control = bbr` |
| **Anti-Lockout Deployment** | Closing port 22 prematurely locks you out of your VPS | **Two-Phase Bootstrap + 90s Dead-Man's-Switch**: Phase 1 keeps port 22 open and verifies both WireGuard SSH channels end-to-end; Phase 2 arms an automatic 90-second `systemd-run` firewall rollback before closing port 22 |

---

## Modular Components

1. **Core Layer (Required)** — `server/` + `client/` + `scripts/bootstrap.sh`
   - Supports **IPv4 + IPv6 dual-stack** or **IPv4-only** VPSs, auto-detects primary NIC (`eth0`, `ens3`, `enp1s0`, etc.), and runs on Ubuntu 22.04/24.04/26.04 and Debian 12/13 (`amd64` / `arm64`).
   - Supports 1–16 custom devices, each with an isolated `UUID` and `short_id` for instant per-device pause/resume or credential rotation.
   - Cross-platform (macOS + Linux) rootless `client/wg-dualstack-proxy.py` SSH `ProxyCommand` passing WireGuard keys strictly via anonymous pipe (`/dev/fd/<n>` — zero temp key files on disk), preferring IPv6 with 3.5s SSH banner fallback to IPv4.
2. **Optional Module 1: Tailscale-Only Web Dashboard (Bento v2)** — `dashboard/` + `scripts/enable-tailscale-dashboard.sh`
   - Binds strictly to `127.0.0.1:8787` (`MemoryMax=64M`), served privately via `tailscale serve` HTTPS with `nftables` restricting `tailscale0` strictly to **TCP `443` only** (`tailscale set --ssh=false`, Funnel OFF).
   - Built-in 30-second multi-carrier ICMP Ping & packet-loss monitor (60-minute ring buffer, interactive SVG chart & loss bars, configurable via `SVP_PING_TARGETS_JSON`), live RTT badge, dual-color RX/TX quota bar, and collapsible Ops/Tailnet/Security drawer.
   - Enforces `Tailscale-User-Login` email allowlist (via `manifest.json` or `SVP_ALLOWED_TS_LOGINS` / `SVP_ALLOWED_TS_HOST` env overrides), `X-Svp-Action: 1` CSRF header, same-origin validation, zero external CDN/JS dependencies, dark/light themes, and a built-in **`EN / 繁中`** UI toggle.
3. **Optional Module 2: macOS Native MenuBar App (`VPSMonitor` v2)** — `macos-menubar/`
   - Native SwiftUI `MenuBarExtra` app (macOS 14+) with a 4-tab compact Bento UI (`Overview`, `Routes`, `Traffic`, `Security`), SwiftUI `Charts` return-route latency & packet-loss graphs, Tailnet topology badges (`443 Only`, `Auto-Update`), monthly quota calibration, integrity alerts, and one-click per-device pause/resume.
   - Supports **dual-channel automatic failover**: prefers low-latency private Tailscale Serve HTTPS (when `dashboardURL` is configured in `profile.json` or `SVP_DASHBOARD_URL`) and automatically falls back to the out-of-band `WireGuard + SSH` rescue channel.
4. **AI Agent Playbook** — `AGENTS.md` ([繁體中文](AGENTS.zh-TW.md))
   - Drop this repository into Antigravity, Claude Code, Gemini CLI, or Codex for guided deployment, routine Check A/B audits, controlled monthly updates, and troubleshooting within strict security guardrails.

---

## 5-Minute Quick Start

### Prerequisites
- A fresh or clean Linux VPS (Ubuntu 22.04/24.04/26.04 or Debian 12/13) with initial root SSH access.
- Local workstation (macOS or Linux) with `python3` (3.9+), `ssh`, and `sing-box` (e.g., `brew install sing-box` on macOS).

### Step 1: Configure `deploy.env`
```bash
cp config/deploy.env.example config/deploy.env
# Edit config/deploy.env with your VPS_IPV4 (and optional VPS_IPV6) and device list.
# Note: config/deploy.env is gitignored — NEVER commit real IPs or credentials!
```

### Step 2: Run Local Offline Dry-Run (Zero Network / Zero System Changes)
```bash
./scripts/bootstrap.sh --dry-run
```

### Step 3: Execute Two-Phase Anti-Lockout Deployment
```bash
./scripts/bootstrap.sh
```
All generated keys, SSH configs, and client deliveries are stored exclusively in `~/.ssh/svp-<PROFILE_NAME>/` (`0700`/`0600`), keeping the repository directory completely clean:
- Admin SSH: `ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp`
- Dual-Channel Health Check: `./scripts/check-health.sh --profile <PROFILE_NAME> --full`
- Offline Client Deliveries: `~/.ssh/svp-<PROFILE_NAME>/delivery/index.html` (VLESS URIs, QR codes, Loon snippets, and `sing-box` client JSONs)

### Step 4 (Optional): Enable Visual Consoles
- **Tailscale-Only Web Dashboard** (see [docs/04-tailscale-and-menubar.md](docs/04-tailscale-and-menubar.md)):
  ```bash
  ./scripts/enable-tailscale-dashboard.sh \
    --profile <PROFILE_NAME> \
    --ts-host my-vps.tailnet-xxxx.ts.net \
    --allow-email you@example.com
  ```
- **macOS Native MenuBar App (`VPSMonitor.app`)**:
  ```bash
  cd macos-menubar && ./scripts/build_and_run.sh --install
  ```

---

## Documentation

| Guide (English) | 繁體中文文件 | Description |
|---|---|---|
| [AGENTS.md](AGENTS.md) | [AGENTS.zh-TW.md](AGENTS.zh-TW.md) | AI Agent playbook for automated deployment, audits, updates & recovery |
| [01 · Architecture & Security](docs/01-architecture-and-security.md) | [01 · 架構設計與安全威脅模型](docs/zh-TW/01-architecture-and-security.md) | Threat model, closed loopback fallback, `nftables` UID isolation & baselines |
| [02 · Manual Step-by-Step Deploy](docs/02-step-by-step-manual-deploy.md) | [02 · 純手工分步部署指南](docs/zh-TW/02-step-by-step-manual-deploy.md) | Complete command-by-command manual installation without bootstrap script |
| [03 · Client Setup (Loon & sing-box)](docs/03-client-setup-loon-singbox.md) | [03 · 用戶端接入與防洩漏指南](docs/zh-TW/03-client-setup-loon-singbox.md) | Loon & `sing-box` import, split-tunneling rules & DNS/WebRTC leak prevention |
| [04 · Tailscale Web & macOS MenuBar](docs/04-tailscale-and-menubar.md) | [04 · 選配視覺化控制台部署](docs/zh-TW/04-tailscale-and-menubar.md) | Private Tailscale Serve HTTPS dashboard (incl. Loon Tailscale node) & `VPSMonitor` |
| [05 · Operations & Recovery](docs/05-operations-and-recovery.md) | [05 · 日常維運、受控更新與應急救援](docs/zh-TW/05-operations-and-recovery.md) | Monthly controlled upgrades, native BBR+FQ check, key rotation & VNC rescue |

---

## Local Repository Verification

After modifying templates or scripts, run the full local verification suite (shell syntax checks, Python unit tests, IPv4/dual-stack offline dry-run, Swift MenuBar tests & strict codesign, and zero-leakage scanning):

```bash
./scripts/verify-repo.sh
```

## License

[MIT](LICENSE)

---

## Author & Community

If **GhostBox** helps you build a cleaner, safer VPS setup, please consider leaving a **Star ⭐**! Follow me on X (Twitter) for self-hosted networking, AI agent workflows, and indie engineering notes:

[![Follow on X](https://img.shields.io/badge/X%20(Twitter)-@tai1win10c-000000?style=for-the-badge&logo=x&logoColor=white)](https://x.com/tai1win10c)
[![GitHub](https://img.shields.io/badge/GitHub-Tai1win10c-181717?style=for-the-badge&logo=github&logoColor=white)](https://github.com/Tai1win10c)

### Companion Project
- **[loon-ai-rules](https://github.com/Tai1win10c/loon-ai-rules)** — Curated Loon remote rulesets for fixed-egress routing across AI Suite, Meta, and Apple services; pairs seamlessly with GhostBox.
