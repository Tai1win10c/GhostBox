# 03 · Client Setup & Leak Prevention (Loon & sing-box)

> **English** | [繁體中文](zh-TW/03-client-setup-loon-singbox.md)

After deployment, `client/generate-delivery.py` writes per-device credentials into your restricted local directory:
`~/.ssh/svp-<PROFILE_NAME>/delivery/` (directory `0700`, files `0600`).

> **Security Warning**: Each device has an isolated UUID and `short_id`. Transfer profiles strictly offline (AirDrop / local copy) to your own devices. **Never** upload node URIs or configs to online subscription converters, speed-test sites, or online QR generators.

---

## 1. iOS / macOS (Loon)

Open `~/.ssh/svp-<PROFILE_NAME>/delivery/<device_id>/loon-snippet.conf` and merge the `[Proxy]`, `[Proxy Group]`, `[Remote Rule]`, and `[Rule]` blocks into your Loon profile:

1. **Dual-Stack Selection**:
   - IPv4 and IPv6 endpoints share the same device UUID (counted and paused/resumed together server-side).
   - Default to **IPv4**; switch manually to **IPv6** when your ISP/cellular network has clean IPv6 routing.
2. **Optional Fixed-Egress Split-Tunneling Rulesets**:
   - To pin AI services (OpenAI, Anthropic, Google AI, etc.) and Meta traffic strictly to your GhostBox VPS without accidental fallback to unrelated nodes, you can subscribe to [`Tai1win10c/loon-ai-rules`](https://github.com/Tai1win10c/loon-ai-rules) and place them **above** broad Google / Apple / generic proxy rules:
     - `https://raw.githubusercontent.com/Tai1win10c/loon-ai-rules/main/AI-Suite.list`
     - `https://raw.githubusercontent.com/Tai1win10c/loon-ai-rules/main/Meta-Suite.list`
   - Bind those policies directly to your `GhostBox` manual select group rather than an auto-failover airport pool.
3. **DNS & WebRTC Anti-Leak Settings**:
   - Keep `skip-cert-verify=false` and `udp=false` (VLESS-TCP-Vision proxies TCP only).
   - Configure DoH/DoT routed through your proxy in Loon DNS settings and **disable DNS Query Fallback** so overseas lookups never leak to your local ISP resolver during brief hiccups.
   - Keep `AND,((PROTOCOL,UDP),(DEST-PORT,3478)),REJECT` and `19302` to block common STUN/WebRTC IP leaks (adjust selectively if you use specific VoIP/P2P apps).

---

## 2. Android / Windows / Linux (Official `sing-box` Clients)

1. Install the official client from [SagerNet/sing-box Releases](https://github.com/SagerNet/sing-box/releases), Google Play, or F-Droid.
2. Import `~/.ssh/svp-<PROFILE_NAME>/delivery/<device_id>/sing-box-client.json`, or scan the offline QR code rendered in `~/.ssh/svp-<PROFILE_NAME>/delivery/index.html`.
3. The generated `sing-box-client.json` pre-configures:
   - `flow: "xtls-rprx-vision"` + `utls: chrome`;
   - `strategy: "ipv4_only"` + remote DoH over proxy (`detour: "proxy"`);
   - Automatic blocking of UDP `443` (forces clean TCP Vision downgrade) and `3478`/`19302` (STUN leak guard).

---

## 3. First-Connection Verification Checklist

Test on both Wi-Fi and cellular networks:
1. **Consistent Egress IP**: verify your public egress IPv4 matches your VPS IPv4 (even when connecting via the IPv6 inbound).
2. **DNS & WebRTC Check**: confirm zero local ISP DNS leaks and no exposed residential IP in WebRTC candidates.
3. **Server Metering Confirmation**: run `./scripts/check-health.sh --profile <PROFILE_NAME>` and confirm the device shows `online=True` with incrementing `up`/`down` byte totals.
