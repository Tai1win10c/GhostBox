# 01 · Architecture & Security Threat Model

> **English** | [繁體中文](zh-TW/01-architecture-and-security.md)

This document explains the architectural principles, security boundaries, and trade-offs behind **GhostBox**.

---

## 1. Strict Decoupling of Data Plane & Control Plane

Conventional proxy setups expose the proxy port, SSH (`22`), and web management panels on the same public network interface. Any panel auth bug, SSH brute-force hit, or proxy probe threatens the entire host.

GhostBox splits the VPS into **two strictly isolated planes**:

1. **Data Plane (Routine Proxy Traffic)**:
   - Runs a single core binary: official `sing-box` (`svp-reality.service`) listening on a random high TCP port (supporting IPv4 + IPv6 dual-stack or IPv4-only).
   - Uses **`VLESS + REALITY + Vision`**: every client device gets its own `UUID` and 8-byte `short_id`, enabling instant per-device pause/resume or revocation without rotating other devices.
   - **Kernel UID Egress Isolation (`nftables`)**: `svp-reality` runs under an unprivileged system account. `table inet svp_tcp` (`chain proxy`) drops any outbound traffic from that UID targeting:
     - Loopback and private RFC1918/link-local/cloud metadata ranges (`127.0.0.0/8`, `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16`);
     - Tailscale CGNAT space (`100.64.0.0/10`) — **proxy clients can never pivot into your Tailnet or reach `127.0.0.1:8787`**;
     - Spam & lateral abuse ports (TCP `25`, `53`, `135`, `139`, `445`, `853`);
     - Non-TCP traffic and IPv6 egress (keeping all proxy egress anchored on your clean VPS IPv4 address to prevent geolocation drift on sensitive accounts).

2. **Control Plane (Out-of-Band Management & Audits)**:
   - Public NIC input policy is **`drop`**: ports `22`, `80`, `443`, and `8787` drop packets silently with zero response to scanners.
   - Kernel `WireGuard` (`wg0`) listens on a separate high random UDP port with **IP forwarding disabled (`ip_forward=0`) and zero NAT**, permitting only two management peers:
     - **Admin identity (`.9`)**: root SSH via Ed25519 key for maintenance.
     - **Restricted panel identity (`.8`)**: bound via `sshd` `Match Address` + `ForceCommand /usr/local/sbin/svp-panel` to strictly accept `status`, `pause <device>`, or `resume <device>` — no TTY, no forwarding, no shell expansion.
   - Client workstations connect via `client/wg-dualstack-proxy.py` (rootless userspace `sing-box` WireGuard SSH `ProxyCommand`):
     - Passes configuration over an anonymous pipe (`/dev/fd/<n>`) so WireGuard private keys never hit disk as temporary files;
     - Automatically prefers IPv6 when a scoped route exists and seamlessly falls back to IPv4 after a 3.5-second SSH banner timeout without generating redundant preauth probe logs.
   - **Optional Tailscale Serve Hardening (`tailscale0` TCP `443` Only)**:
     - When the optional private Web Dashboard is enabled, `nftables` restricts inbound `tailscale0` traffic strictly to `iifname "tailscale0" tcp dport 443 counter accept` plus `udp dport 41641 counter accept` (for direct P2P WireGuard traversal).
     - `tailscale set --ssh=false` is enforced so SSH remains exclusively over the dedicated `wg0` WireGuard tunnel (`10.88.27.x` or custom subnet), never exposed on `tailscale0`.

---

## 2. Why a Closed Loopback `127.0.0.1` TLS 1.3 `404` Fallback?

Many REALITY guides point `handshake` fallback to popular third-party websites or shared Cloudflare CDN domains. That introduces two real-world operational risks:
1. **Passive Bandwidth Drain / Amplification**: whenever scanners or unauthorized parties hit your proxy port, the proxy relays unauthenticated TLS handshakes and requests to the external target, burning your VPS bandwidth quota.
2. **External Instability**: upstream certificate rotations, TLS policy changes, or datacenter IP blocks can break your proxy without warning.

GhostBox eliminates both risks:
- Runs a minimal `svp-local-tls.service` (unprivileged `svp-local-tls` user, bound strictly to `127.0.0.1:<LOCAL_TLS_PORT>`, TLS 1.3 + HTTP/2, self-signed ECDSA P-256 cert, immediate `return 404;` with `keepalive_timeout 0`).
- Enforces `meta skuid @TLS_UID@ oifname != "lo" drop` in `nftables` plus `IPAddressDeny=any` / `IPAddressAllow=localhost` in systemd.
- **Trade-off**: a self-signed loopback cert does not carry a public CA chain against sophisticated active TLS-chain probes, but combined with a random high port, per-IP/global SYN rate limiting, and zero external forwarding, it guarantees **zero third-party dependency, zero domain renewal burden, and 100% immunity to fallback traffic theft**.

---

## 3. Dual-Layer Tamper Baseline & Zero-Access-Log Metering

- **Layer 1 (`svp-panel` live fingerprint `/etc/svp-panel.sha256`)**:
  Recomputes SHA-256 across `nft table inet svp`, `wg0 allowed-ips`, `/root/.ssh/authorized_keys`, `/etc/ssh/svp-panel.keys`, `/etc/nftables.conf`, and `/etc/svp/manifest.json` on every invocation. Any mismatch flips `verified` to `false` and rejects all `pause`/`resume` mutations (exit code `65`).
- **Layer 2 (`svp-watch` 60-second audit `/etc/svp-watch.json`)**:
  Extends SHA-256 coverage to `svp-tcp.nft` (normalizing dynamic `# count N` rate-limit occupancy to avoid false alarms), all systemd unit files, `/usr/local/libexec/svp-sing-box`, configs, and certs, while also tracking:
  - `unattended-upgrades` health and 48-hour freshness;
  - Pending kernel reboots and CPU microcode vulnerability notices;
  - SSH authentication failure counts (counts only — never logs IPs or raw journal text);
  - 5-minute traffic surges (≥ 2 GB) and unmatched idle spikes (NIC grows ≥ 100 MB while proxy traffic stays < 1 MB).
- **Zero-Access-Log Metering (`svp-meter`)**:
  Consumes `sing-box`'s local loopback API (`127.0.0.1`) authenticated via systemd `LoadCredential`, persisting only aggregate per-device upload/download byte counters and live `online` booleans — never target domains, IPs, or connection logs.
