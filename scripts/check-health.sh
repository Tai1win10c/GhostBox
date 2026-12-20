#!/usr/bin/env bash
# Dual-channel health verification (Check A: restricted panel, Check B: admin).
# Prints zero secrets, IPs, or keys.
set -euo pipefail

PROFILE_NAME="${SVP_PROFILE:-}"
RUN_FULL=0

usage() {
  cat <<'EOF'
Usage: ./scripts/check-health.sh [OPTIONS]

Options:
  --profile <name>   Profile name under ~/.ssh/svp-<name> (default: ~/.ssh/svp-monitor symlink)
  --full             Also run Check B over the administrator SSH channel
  -h, --help         Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --profile)
      PROFILE_NAME="$2"
      shift 2
      ;;
    --full)
      RUN_FULL=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [ -n "$PROFILE_NAME" ]; then
  PROFILE_DIR="$HOME/.ssh/svp-${PROFILE_NAME}"
else
  PROFILE_DIR="$HOME/.ssh/svp-monitor"
fi

if [ ! -f "$PROFILE_DIR/panel/config" ]; then
  echo "Panel SSH config not found at: $PROFILE_DIR/panel/config" >&2
  exit 1
fi

echo "=== Check A: Restricted Panel Channel ==="
SVP_PANEL_CFG="$PROFILE_DIR/panel/config" python3 - <<'PY'
import json, os, subprocess, sys

cfg = os.environ["SVP_PANEL_CFG"]
r = subprocess.run(
    ["/usr/bin/ssh", "-nT", "-F", cfg, "-o", "BatchMode=yes",
     "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=8", "svp", "status"],
    capture_output=True,
    timeout=25,
)
if r.returncode:
    sys.exit(f"Panel channel failed (SSH exit {r.returncode})")

s = json.loads(r.stdout)
a = s.get("audit") or {}
down = [k for k, v in (s.get("services") or {}).items() if not v]
print(f"verified={s.get('verified')} peers={s.get('peers')} reboot={s.get('reboot')} down_services={down}")
print("checks:", a.get("checks"))
print("24h_counts:", a.get("counts"), "alarm:", a.get("alarm") or "none")
for c in s.get("clients") or []:
    print(
        f"  device={c.get('id')} ({c.get('label', c.get('id'))}) "
        f"paused={c.get('paused')} online={c.get('online')} "
        f"up={c.get('upload')} down={c.get('download')}"
    )
PY

if [ "$RUN_FULL" -eq 1 ]; then
  echo ""
  echo "=== Check B: Administrator Channel ==="
  /usr/bin/ssh -T -F "$PROFILE_DIR/config" -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=8 svp 'bash -s' <<'REMOTE'
set -eu
date -u
/usr/local/libexec/svp-sing-box version | head -n 1
wg_unit="$(systemctl list-unit-files 'wg-quick@*.service' --no-legend | awk '$2=="enabled"{print $1; exit}')"
for u in svp-reality svp-local-tls svp-meter "${wg_unit:-wg-quick@wg0}" nftables ssh svp-watch.timer; do
  printf "%-28s active=%-10s enabled=%s\n" "$u" "$(systemctl is-active "$u" 2>/dev/null || true)" "$(systemctl is-enabled "$u" 2>/dev/null || true)"
done
systemctl show svp-watch.service -p Result
nft -c -f /etc/nftables.conf >/dev/null 2>&1 && echo "nftables=ok" || echo "nftables=failed"
for c in /etc/svp-reality/config.json /run/svp-reality/active.json; do
  /usr/local/libexec/svp-sing-box check -c "$c" >/dev/null 2>&1 && echo "$c=ok" || echo "$c=failed"
done
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
REMOTE
fi
