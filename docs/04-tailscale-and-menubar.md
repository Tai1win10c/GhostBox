# 04 · Optional Visual Consoles (Tailscale Web Dashboard & macOS MenuBar)

> **English** | [繁體中文](zh-TW/04-tailscale-and-menubar.md)

GhostBox keeps **zero public web panels** by default. If you want visual telemetry (CPU/RAM/disk, 4-granularity traffic charts, security audit feed, and one-click device pause/resume), enable either or both optional modules below.

---

## Module 1: Tailscale-Only Private Web Dashboard (Cross-Platform & Mobile)

### Security Guarantees & Hardening
- `dashboard/server.py` binds strictly to `127.0.0.1:8787` (`MemoryMax=64M`), unreachable from both the public internet and proxy clients (`nftables` blocks `svp-reality` from `127.0.0.0/8` and `100.64.0.0/10`).
- **Strict `tailscale0` TCP `443`-Only Firewall**: `enable-tailscale-dashboard.sh` enforces `tailscale set --ssh=false` and injects only `iifname "tailscale0" tcp dport 443 counter accept` + `udp dport 41641 counter accept` into `/etc/nftables.conf` (automatically tightening legacy blanket `iifname "tailscale0" accept` rules). SSH remains strictly WireGuard-only.
- Exposed exclusively inside your Tailnet via `tailscale serve` HTTPS; the installer verifies and ensures **Tailscale Funnel is disabled**.
- Enforces `Tailscale-User-Login` email allowlist on all routes (except `/api/health`), `X-Svp-Action: 1` CSRF header + `Origin` check on `POST /api/device/<id>/<pause|resume>`, and returns `HTTP 409` if `verified == false`.
- **Built-in Return-Route Ping & Loss Monitor**: probes configurable public carrier/DNS targets every 30 seconds via ICMP (`120`-point / 60-minute ring buffer persisted with `0600` atomic writes), rendered in a compact Bento v2 UI with interactive SVG latency curves, packet-loss bars, live RTT pill, dark/light themes, and **`EN / 繁中`** language switch (zero external CDN/JS).

### Environment Overrides (`svp-dashboard.service`)
All sensitive allowlists and probe settings can be driven via `/etc/svp/manifest.json` or overridden with systemd `Environment=` entries (never hardcode real domains or emails in source files):
- `SVP_DASHBOARD_PORT`: loopback bind port (default `8787`).
- `SVP_ALLOWED_TS_HOST`: authorized Tailscale MagicDNS hostname (e.g. `my-vps.tailnet-xxxx.ts.net`).
- `SVP_ALLOWED_TS_LOGINS`: comma-separated authorized `Tailscale-User-Login` emails (merged with `manifest.json`).
- `SVP_QUOTA_GB`: monthly traffic quota in GB (defaults to `manifest.json` `quota_gb` or `1000`).
- `SVP_PING_TARGETS_JSON`: optional JSON array overriding default ICMP probe targets (`id`, `name`, `short`, `group`, `ip`, `color`).

### Setup
1. Log into the VPS via admin SSH and join your Tailnet (**disable Tailscale SSH and DNS takeover** so `sshd` and system DNS stay untouched):
   ```bash
   ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp
   curl -fsSL https://tailscale.com/install.sh | sh
   tailscale up --ssh=false --accept-dns=false --hostname=my-vps
   ```
   In Tailscale Admin Console, enable **HTTPS Certificates** (MagicDNS) and **Disable key expiry** for the VPS node.
2. Run the add-on deployment script from your workstation:
   ```bash
   ./scripts/enable-tailscale-dashboard.sh \
     --profile <PROFILE_NAME> \
     --ts-host my-vps.tailnet-xxxx.ts.net \
     --allow-email you@example.com
   ```
3. A one-click uninstall script is automatically generated at `~/.ssh/svp-<PROFILE_NAME>/backups/pre-dashboard-.../rollback-dashboard.sh`.

### Accessing the Dashboard Inside Loon (iOS / macOS — No Extra Tailscale App Needed)
Since iOS allows only one active VPN tunnel at a time, use Loon's native `tailscale` proxy type (see `client/templates/loon-profile-snippet.tpl`):
1. Remove `100.64.0.0/10` from `[General]` `bypass-tun`;
2. Add to `[Proxy]`:
   ```ini
   Tailscale = tailscale,control-url="https://controlplane.tailscale.com",hostname=loon-iphone,exit-node=none,accept-routes=false,accept-dns=false,magic-dns=true,allow-inbound=false,advertise-exit-node=false,udp=true
   ```
3. Add at the top of `[Rule]`:
   ```ini
   DOMAIN-SUFFIX,<your-tailnet-domain>,Tailscale
   IP-CIDR,100.64.0.0/10,Tailscale,no-resolve
   ```
4. Authorize the `Tailscale` node in Loon, open `https://my-vps.tailnet-xxxx.ts.net` in Safari, and tap **Share → Add to Home Screen**.

---

## Module 2: macOS Native MenuBar App (`VPSMonitor.app` v2)

Built with SwiftUI and `Charts` for macOS 14+, featuring a compact 4-tab Bento UI (**Overview**, **Routes**, **Traffic**, **Security**) with **dual-channel automatic failover**:
- **Primary Channel (optional)**: when `dashboardURL` is set in `profile.json` (auto-populated by `enable-tailscale-dashboard.sh`) or `SVP_DASHBOARD_URL`, `VPSMonitor` queries the private Tailscale Serve HTTPS API for live RTT, 60-minute return-route latency/loss charts, and Tailnet topology (`443 Only` / `Auto-Update`).
- **Automatic Rescue Failover**: if Tailscale is offline or unreachable (or `dashboardURL` is `null`), `VPSMonitor` falls back seamlessly to the out-of-band restricted `WireGuard + SSH` panel channel. Explicit security rejections (`HTTP 409` on unverified baseline) never bypass policy via fallback.

### Profile Configuration
`bootstrap.sh` generates `~/.ssh/svp-<PROFILE_NAME>/panel/profile.json` and links `~/.ssh/svp-monitor` automatically. You can customize it anytime:
```json
{
  "title": "GhostBox",
  "subtitle": "US-West · VLESS Reality",
  "sshHost": "svp",
  "quotaGB": 1000,
  "defaultResetDay": 1,
  "loonNodeName": null,
  "consoleURL": "https://console.example.com/",
  "dashboardURL": "https://my-vps.tailnet-xxxx.ts.net",
  "deviceLabels": {
    "mac": "Primary Mac",
    "iphone": "iPhone"
  }
}
```
- `dashboardURL`: optional HTTPS Tailscale Serve URL (or `http://127.0.0.1:<port>` for local testing); leave `null` to run purely over `WireGuard + SSH`.
- `loonNodeName`: optional Loon node name if `/usr/local/bin/loon-cli` is installed locally; leave `null` to hide the probe chip.
- `consoleURL`: optional HTTPS URL to your VPS provider portal; leave `null` to hide.

### Test & Install
```bash
cd macos-menubar
./scripts/check.sh                     # Unit tests + NSPanel height/layout verification
./scripts/build_and_run.sh --install   # Build, vector icons, ad-hoc codesign & install to ~/Applications/VPSMonitor.app
```
