# 05 · Operations, Controlled Upgrades & Emergency Recovery

> **English** | [繁體中文](zh-TW/05-operations-and-recovery.md)

---

## 1. Maintenance Cadence (Auto Security vs. Controlled Core Updates)

| Layer | Components | Update Strategy | Monitoring |
|---|---|---|---|
| **Automated OS Security** | Kernel, OpenSSH, WireGuard, `nftables`, Nginx/OpenSSL, Python | Daily Ubuntu/Debian `unattended-upgrades` (`-security` origins) | `svp-watch` monitors `apt-daily-upgrade` every minute; flags `stale` after 48h |
| **Controlled Proxy Core** | `/usr/local/libexec/svp-sing-box` | Deliberately excluded from silent auto-upgrades; upgraded via `update-sing-box.sh` | SHA-256 hash sealed in `/etc/svp-watch.json` |

### Routine Commands
1. **Read-Only Dual-Channel Audit**:
   ```bash
   ./scripts/check-health.sh --profile <PROFILE_NAME> --full
   ```
2. **When `reboot=True` (kernel update pending)**:
   Reboot cleanly during a quiet window via your provider console or admin SSH, then re-run `check-health.sh --full` to confirm all services and `verified=True`.
3. **Monthly Controlled `sing-box` Upgrade**:
   Review upstream [sing-box Releases](https://github.com/SagerNet/sing-box/releases) first, then run:
   ```bash
   ./scripts/update-sing-box.sh --profile <PROFILE_NAME> --version 1.14.10
   ```
   The script automatically verifies upstream SHA-256, runs offline `check`, backs up the old binary, swaps & restarts atomically, validates `svp-meter` stream compatibility, refreshes baselines, and rolls back automatically on any failure.

---

## 2. Verifying & Reverting Native `TCP BBR + FQ`

GhostBox persists only native `net.core.default_qdisc = fq` and `net.ipv4.tcp_congestion_control = bbr` without touching TCP/UDP buffer sizes.

### Live Verification
```bash
ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp '
  sysctl net.ipv4.tcp_available_congestion_control net.ipv4.tcp_congestion_control net.core.default_qdisc
  tc -s qdisc show dev "$(ip -4 route show default | awk "/default/{print \$5; exit}")"
'
```

### Reverting to System Defaults (`cubic + fq_codel`)
```bash
rm -f /etc/sysctl.d/99-svp-bbr.conf /etc/modules-load.d/svp-bbr.conf
sysctl -w net.ipv4.tcp_congestion_control=cubic
sysctl -w net.core.default_qdisc=fq_codel
```

---

## 3. Pausing, Revoking & Rotating a Lost Device

1. **Temporary Pause / Resume** (immediate, keeps UUID):
   ```bash
   ssh -nT -F ~/.ssh/svp-<PROFILE_NAME>/panel/config svp "pause <device_id>"
   ssh -nT -F ~/.ssh/svp-<PROFILE_NAME>/panel/config svp "resume <device_id>"
   ```
2. **Lost Device or Leaked Node URI** (revokes old UUID & `short_id` immediately):
   ```bash
   ./scripts/rotate-device-keys.sh --profile <PROFILE_NAME> --device <device_id>
   ```
   - **If your admin workstation is lost**: log into your VPS provider's Web VNC console immediately, remove the compromised WireGuard peer from `/etc/wireguard/wg0.conf`, revoke keys in `/root/.ssh/authorized_keys` and `/etc/ssh/svp-panel.keys`, and provision fresh management keys.

---

## 4. Troubleshooting & VNC Rescue

### Force IPv4 / IPv6 or Specific NIC for Management SSH
`wg-dualstack-proxy.py` defaults to `SVP_FAMILY=auto` (IPv6-first with 3.5s banner fallback to IPv4). Override during network debugging:
```bash
SVP_FAMILY=4 ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp 'uptime'
SVP_FAMILY=6 ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp 'uptime'
SVP_INTERFACE=en0 ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp 'uptime'
```

### Both WireGuard Channels Unreachable (Emergency VNC Rescue)
Log into your VPS provider's **Web VNC / serial console** as `root`:
1. Inspect service & firewall state:
   ```bash
   systemctl status wg-quick@wg0 nftables ssh --no-pager
   wg show
   nft list ruleset
   ```
2. If temporary public SSH port `22` is strictly required for recovery (restore `nft -f /etc/nftables.conf` immediately afterward):
   ```bash
   nft insert rule inet svp input iifname "<PUBLIC_IFACE>" tcp dport 22 ct state new accept
   ```
3. After fixing the root cause, review every diff before running `/usr/local/sbin/svp-watch --refresh-baseline`.
