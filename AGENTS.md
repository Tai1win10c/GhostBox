# GhostBox AI Agent Operations Playbook (`AGENTS.md`)

> **English** | [繁體中文](AGENTS.zh-TW.md)
>
> Tools supporting the `AGENTS.md` convention (Antigravity, Claude Code, Gemini CLI, Codex, etc.) load this file automatically.
> You can tell your AI assistant: **"Read `AGENTS.md` first, then help me deploy a fresh VPS / run a dual-channel health check / inspect monthly updates."**

---

## 1. Non-Negotiable Security Red Lines

1. **Never print or leak credentials**:
   - Never print private keys, WireGuard keys, VLESS UUIDs, REALITY private/public keys or `short_id`s, meter secrets, full `deployment.json`, full Loon profiles, or the user's real public VPS IPs in chat or logs.
   - Diagnostic commands must output only booleans, counts, service states, verification flags, and redacted summaries.
2. **Never weaken stealth or isolation boundaries**:
   - Never open public SSH (`22`), HTTP (`80`), HTTPS (`443`), or Web Dashboard (`8787`) on the public NIC.
   - Never enable WireGuard IP forwarding (`ip_forward=1`), NAT, or route routine proxy traffic over `wg0`.
   - Never point REALITY `handshake` fallback to external websites, shared CDNs, or reverse proxies; keep loopback `127.0.0.1` Nginx TLS 1.3 `404`.
   - Never install container runtimes that inject NAT/firewall rules (such as default Docker) or opaque third-party network tuning scripts.
   - Never enable `tailscale funnel`. If the optional Web Dashboard is enabled, keep `tailscale serve` strictly tailnet-only with `allowed_ts_logins` enforced.
3. **Never blindly overwrite tamper baselines**:
   - When `verified == false` or `svp-watch` reports `ssh`/`peers`/`exposure`/`config` drift, **investigate and explain every single diff to the human operator first**. Never run `svp-watch --refresh-baseline` to silence an unexplained alert.
4. **Never lock out SSH**:
   - Before any firewall or SSH modification, retain a working management session, back up affected files, validate syntax with `nft -c -f` and `sshd -t`, and confirm out-of-band reachability.

---

## 2. Standard Managed Workflows

### Workflow 1: Guided Deployment onto a Fresh VPS
1. Collect parameters from the user and populate local `config/deploy.env` (gitignored, never committed):
   - `PROFILE_NAME`, `VPS_IPV4` (and optional `VPS_IPV6`), `INITIAL_SSH_PORT`, and `DEVICES`.
2. Run `./scripts/bootstrap.sh --dry-run --config config/deploy.env` to validate rendering offline.
3. Confirm `sing-box` and `python3` exist locally, obtain user confirmation, and run `./scripts/bootstrap.sh --config config/deploy.env`.
4. Run `./scripts/check-health.sh --profile <PROFILE_NAME> --full` and report: **current state -> local delivery path -> pending user device verification**.

### Workflow 2: Routine Dual-Channel Health Audit (Read-Only)
1. Start with Check A (restricted panel channel, non-root):
   ```bash
   ./scripts/check-health.sh --profile <PROFILE_NAME>
   ```
2. For full systemd, firewall syntax, `sing-box` version, and `BBR + FQ` verification, append `--full` (Check B):
   ```bash
   ./scripts/check-health.sh --profile <PROFILE_NAME> --full
   ```
3. Report:
   - Connectivity of both channels, `verified`, `peers` (must be `2`), and `reboot` flag;
   - All 8 audit checks (`ssh`, `peers`, `exposure`, `config`, `updates`, `kernel`, `microcode`, `backup`) and 24h event counters;
   - Per-device paused/online state and aggregate upload/download bytes.
   - **Do not** pause devices or restart services merely to prove access.

### Workflow 3: Monthly Controlled Updates
1. OS security patches are applied daily by `unattended-upgrades`. Inspect read-only:
   - `/var/lib/apt/periodic/unattended-upgrades-stamp` freshness and `apt list --upgradable`;
   - `/run/reboot-required` (never reboot the host without explicit user approval);
   - Compare `/usr/local/libexec/svp-sing-box version` against upstream stable releases.
2. When upgrading `sing-box` with user approval, use the built-in rollback-safe script:
   ```bash
   ./scripts/update-sing-box.sh --profile <PROFILE_NAME> --version <TARGET_VERSION>
   ```

### Workflow 4: Per-Device Pause / Resume or Lost-Device Rotation
- **Temporary pause/resume** (over restricted panel channel):
  ```bash
  ssh -nT -F "$HOME/.ssh/svp-<PROFILE_NAME>/panel/config" svp "pause <device_id>"
  ssh -nT -F "$HOME/.ssh/svp-<PROFILE_NAME>/panel/config" svp "resume <device_id>"
  ```
- **Lost device / suspected credential leak** (revokes old UUID and `short_id` immediately):
  ```bash
  ./scripts/rotate-device-keys.sh --profile <PROFILE_NAME> --device <device_id>
  ```

---

## 3. When to Stop and Escalate to the Human Operator

Always stop and ask the user before proceeding when:
1. `verified == false` and the diff across `nftables`, `wg0`, `authorized_keys`, or `manifest.json` cannot be attributed to an authorized change.
2. Two consecutive out-of-band tunnel connections fail (never delete saved `known_hosts` fingerprints to bypass host key warnings).
3. A kernel reboot, public IP change, OS reinstall, or provider billing action is needed.
4. A requested change conflicts with any red line in Section 1.
