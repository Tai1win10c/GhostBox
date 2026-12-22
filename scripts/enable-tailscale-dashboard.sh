#!/usr/bin/env bash
# Optional add-on: deploy the loopback-only Web Dashboard behind Tailscale Serve (HTTPS, tailnet-only).
# Verifies Funnel is OFF, enforces Tailscale-User-Login allowlist, refreshes baselines, and creates rollback script.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PROFILE_NAME=""
TS_HOST=""
ALLOW_EMAIL=""
DASH_PORT="8787"

usage() {
  cat <<'EOF'
Usage: ./scripts/enable-tailscale-dashboard.sh --profile <name> --ts-host <node.tailnet.ts.net> --allow-email <you@example.com> [OPTIONS]

Options:
  --profile <name>       Profile name under ~/.ssh/svp-<name>
  --ts-host <fqdn>       Tailscale MagicDNS hostname (e.g. my-vps.tailnet-xxxx.ts.net)
  --allow-email <email>  Authorized Tailscale-User-Login email (comma-separated for multiple)
  --port <port>          Loopback bind port (default: 8787)
  -h, --help             Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --profile) PROFILE_NAME="$2"; shift 2 ;;
    --ts-host) TS_HOST="$2"; shift 2 ;;
    --allow-email) ALLOW_EMAIL="$2"; shift 2 ;;
    --port) DASH_PORT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -z "$PROFILE_NAME" ] || [ -z "$TS_HOST" ] || [ -z "$ALLOW_EMAIL" ]; then
  usage >&2
  exit 2
fi

PROFILE_DIR="$HOME/.ssh/svp-${PROFILE_NAME}"
if [ ! -f "$PROFILE_DIR/config" ]; then
  echo "Admin SSH config not found: $PROFILE_DIR/config" >&2
  exit 1
fi

BACKUP_DIR="$PROFILE_DIR/backups/pre-dashboard-$(date +%Y%m%d-%H%M%S)"
mkdir -p -m 700 "$BACKUP_DIR"

echo "==> Backing up remote manifest & nftables before enabling Tailscale dashboard..."
ssh -T -F "$PROFILE_DIR/config" svp 'tar -czf - /etc/svp/manifest.json /etc/nftables.conf /etc/svp-panel.sha256 /etc/svp-watch.json 2>/dev/null' > "$BACKUP_DIR/remote-pre-dashboard.tar.gz"
chmod 600 "$BACKUP_DIR/remote-pre-dashboard.tar.gz"

echo "==> Uploading dashboard files and configuring Tailscale Serve (tailnet only)..."
tar -C "$REPO_ROOT/dashboard" -czf - server.py index.html svp-dashboard.service | \
  ssh -T -F "$PROFILE_DIR/config" svp "TS_HOST='$TS_HOST' ALLOW_EMAIL='$ALLOW_EMAIL' DASH_PORT='$DASH_PORT' bash -s" <<'REMOTE'
set -euo pipefail
umask 077

if ! command -v tailscale >/dev/null 2>&1; then
  echo "tailscale is not installed on the VPS. Install Tailscale and run 'tailscale up --ssh=false --accept-dns=false' first." >&2
  exit 1
fi
if ! tailscale status >/dev/null 2>&1; then
  echo "tailscaled is not logged in. Run 'tailscale up' on the VPS first." >&2
  exit 1
fi

install -d -m 700 /usr/local/libexec/svp-dashboard
tar -C /usr/local/libexec/svp-dashboard -xzf -
chmod 700 /usr/local/libexec/svp-dashboard/server.py
chmod 600 /usr/local/libexec/svp-dashboard/index.html
sed "s/SVP_DASHBOARD_PORT=8787/SVP_DASHBOARD_PORT=${DASH_PORT}/" \
  /usr/local/libexec/svp-dashboard/svp-dashboard.service > /etc/systemd/system/svp-dashboard.service
rm -f /usr/local/libexec/svp-dashboard/svp-dashboard.service
chmod 644 /etc/systemd/system/svp-dashboard.service

# Update manifest.json with dashboard allowlist
TS_HOST="$TS_HOST" ALLOW_EMAIL="$ALLOW_EMAIL" DASH_PORT="$DASH_PORT" python3 - <<'PY'
import json, os
from pathlib import Path
p = Path("/etc/svp/manifest.json")
m = json.loads(p.read_text(encoding="utf-8"))
m["dashboard"] = {
    "enabled": True,
    "port": int(os.environ["DASH_PORT"]),
    "allowed_ts_host": os.environ["TS_HOST"].strip().lower(),
    "allowed_ts_logins": [x.strip().lower() for x in os.environ["ALLOW_EMAIL"].split(",") if x.strip()],
}
p.write_text(json.dumps(m, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
PY

# Enforce Tailscale SSH off (SSH remains strictly WireGuard-only)
tailscale set --ssh=false || true

# Ensure nftables permits strictly tailscale0 TCP 443 + UDP 41641 (upgrade legacy blanket accept if present)
if grep -q 'iifname "tailscale0" accept' /etc/nftables.conf || ! grep -q 'iifname "tailscale0"' /etc/nftables.conf; then
  cp -p /etc/nftables.conf /etc/nftables.conf.pre-dashboard
  python3 - <<'PY'
from pathlib import Path
p = Path("/etc/nftables.conf")
txt = p.read_text(encoding="utf-8")
if 'iifname "tailscale0" accept' in txt:
    txt = txt.replace(
        'iifname "tailscale0" accept',
        'iifname "tailscale0" tcp dport 443 counter accept',
    )
elif 'iifname "tailscale0"' not in txt:
    inject = (
        '        # Tailscale private mesh (strictly TCP 443 for Tailscale Serve HTTPS; SSH remains WireGuard-only)\n'
        '        iifname "tailscale0" tcp dport 443 counter accept\n'
        '        udp dport 41641 counter accept\n'
        '        counter drop'
    )
    if "        counter drop" not in txt:
        raise SystemExit("Unexpected nftables.conf format")
    txt = txt.replace("        counter drop", inject, 1)
p.write_text(txt, encoding="utf-8")
PY
  nft -c -f /etc/nftables.conf
  nft -f /etc/nftables.conf
fi

systemctl daemon-reload
systemctl enable --now svp-dashboard.service
sleep 1
curl -fsS "http://127.0.0.1:${DASH_PORT}/api/health" >/dev/null

# Bind tailscale serve (HTTPS on tailnet ONLY, never Funnel!)
tailscale serve --bg "http://127.0.0.1:${DASH_PORT}"
if tailscale funnel status 2>/dev/null | grep -qi "Funnel on"; then
  tailscale funnel reset || true
  echo "ERROR: Tailscale Funnel was active and has been reset for safety." >&2
  exit 1
fi

/usr/local/sbin/svp-watch --refresh-baseline
systemctl start svp-watch.service
echo "DASHBOARD_DEPLOYED_OK"
REMOTE

# Sync dashboardURL into local macOS MenuBar profile.json for dual-channel HTTPS -> WG failover
if [ -f "$PROFILE_DIR/panel/profile.json" ]; then
  PROFILE_JSON="$PROFILE_DIR/panel/profile.json" TS_HOST="$TS_HOST" python3 - <<'PY'
import json, os
from pathlib import Path
p = Path(os.environ["PROFILE_JSON"])
data = json.loads(p.read_text(encoding="utf-8"))
data["dashboardURL"] = f"https://{os.environ['TS_HOST'].strip().lower()}"
p.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
PY
  chmod 600 "$PROFILE_DIR/panel/profile.json"
fi

# Create local one-click rollback script
cat > "$BACKUP_DIR/rollback-dashboard.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
ssh -T -F "$PROFILE_DIR/config" svp 'bash -s' <<'END_ROLLBACK'
set -euo pipefail
tailscale serve reset || true
systemctl disable --now svp-dashboard.service || true
rm -rf /usr/local/libexec/svp-dashboard /etc/systemd/system/svp-dashboard.service
python3 - <<'PY'
import json
from pathlib import Path
p = Path("/etc/svp/manifest.json")
m = json.loads(p.read_text(encoding="utf-8"))
m["dashboard"] = {"enabled": False, "port": 8787, "allowed_ts_host": "", "allowed_ts_logins": []}
p.write_text(json.dumps(m, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
PY
systemctl daemon-reload
/usr/local/sbin/svp-watch --refresh-baseline
echo "Dashboard removed cleanly and baseline refreshed."
END_ROLLBACK
if [ -f "$PROFILE_DIR/panel/profile.json" ]; then
  PROFILE_JSON="$PROFILE_DIR/panel/profile.json" python3 - <<'PY'
import json, os
from pathlib import Path
p = Path(os.environ["PROFILE_JSON"])
data = json.loads(p.read_text(encoding="utf-8"))
data["dashboardURL"] = None
p.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
PY
fi
EOF
chmod 700 "$BACKUP_DIR/rollback-dashboard.sh"

echo ""
echo "Tailscale-only Web Dashboard enabled!"
echo "  URL:      https://${TS_HOST} (Tailnet only, tailscale0 restricted to TCP 443)"
echo "  Rollback: $BACKUP_DIR/rollback-dashboard.sh"
echo "  Loon tip: See client/templates/loon-profile-snippet.tpl for mobile Tailscale access."
