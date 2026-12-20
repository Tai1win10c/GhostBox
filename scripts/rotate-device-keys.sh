#!/usr/bin/env bash
# Rotate a single device's VLESS UUID and REALITY short_id (e.g. lost device),
# sync server config + tamper baseline, and regenerate offline delivery files.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PROFILE_NAME=""
DEVICE_ID=""

usage() {
  cat <<'EOF'
Usage: ./scripts/rotate-device-keys.sh --profile <name> --device <device_id>

Options:
  --profile <name>     Profile name under ~/.ssh/svp-<name>
  --device <id>        Device ID to rotate (must exist in deployment.json)
  -h, --help           Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --profile) PROFILE_NAME="$2"; shift 2 ;;
    --device) DEVICE_ID="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -z "$PROFILE_NAME" ] || [ -z "$DEVICE_ID" ]; then
  usage >&2
  exit 2
fi

PROFILE_DIR="$HOME/.ssh/svp-${PROFILE_NAME}"
DEPLOY_JSON="$PROFILE_DIR/deployment.json"
if [ ! -f "$PROFILE_DIR/config" ] || [ ! -f "$DEPLOY_JSON" ]; then
  echo "Profile config or deployment.json missing under $PROFILE_DIR" >&2
  exit 1
fi

umask 077
NEW_CREDS="$(python3 - "$DEPLOY_JSON" "$DEVICE_ID" <<'PY'
import json, secrets, sys, uuid
from pathlib import Path
p = Path(sys.argv[1])
dev_id = sys.argv[2]
d = json.loads(p.read_text(encoding="utf-8"))
if not any(x["id"] == dev_id for x in d.get("devices") or []):
    raise SystemExit(f"Device '{dev_id}' not found in {p}")
print(f"{uuid.uuid4()} {secrets.token_hex(8)}")
PY
)"
NEW_UUID="${NEW_CREDS%% *}"
NEW_SID="${NEW_CREDS##* }"

echo "==> Rotating credentials for device '${DEVICE_ID}' on VPS..."
ssh -T -F "$PROFILE_DIR/config" svp "DEV_ID='$DEVICE_ID' NEW_UUID='$NEW_UUID' NEW_SID='$NEW_SID' bash -s" <<'REMOTE'
set -euo pipefail
umask 077
cp -p /etc/svp-reality/config.json "/root/svp-reality-config.pre-rotate-$(date +%Y%m%d-%H%M%S).json"

DEV_ID="$DEV_ID" NEW_UUID="$NEW_UUID" NEW_SID="$NEW_SID" python3 - <<'PY'
import json, os
from pathlib import Path
p = Path("/etc/svp-reality/config.json")
cfg = json.loads(p.read_text(encoding="utf-8"))
dev_id = os.environ["DEV_ID"]
new_uuid = os.environ["NEW_UUID"]
new_sid = os.environ["NEW_SID"]
found = False
for inbound in cfg["inbounds"]:
    users = inbound["users"]
    sids = inbound["tls"]["reality"]["short_id"]
    for idx, user in enumerate(users):
        if user["name"] == dev_id:
            user["uuid"] = new_uuid
            sids[idx] = new_sid
            found = True
if not found:
    raise SystemExit(f"Device {dev_id} not present in /etc/svp-reality/config.json")
tmp = p.with_suffix(".json.new")
tmp.write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
os.chmod(tmp, 0o640)
tmp.replace(p)
PY

chown root:svp-reality /etc/svp-reality/config.json
/usr/local/libexec/svp-sing-box check -c /etc/svp-reality/config.json
systemctl restart svp-reality.service
systemctl is-active --quiet svp-reality.service
/usr/local/sbin/svp-watch --refresh-baseline
systemctl start svp-watch.service
echo "ROTATE_REMOTE_OK"
REMOTE

echo "==> Updating local deployment.json and regenerating offline delivery..."
cp -p "$DEPLOY_JSON" "$PROFILE_DIR/backups/deployment.pre-rotate-$(date +%Y%m%d-%H%M%S).json"
python3 - "$DEPLOY_JSON" "$DEVICE_ID" "$NEW_UUID" "$NEW_SID" <<'PY'
import json, sys
from pathlib import Path
p = Path(sys.argv[1])
dev_id, new_uuid, new_sid = sys.argv[2], sys.argv[3], sys.argv[4]
d = json.loads(p.read_text(encoding="utf-8"))
for dev in d["devices"]:
    if dev["id"] == dev_id:
        dev["uuid"] = new_uuid
        dev["short_id"] = new_sid
tmp = p.with_suffix(".json.new")
tmp.write_text(json.dumps(d, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
tmp.replace(p)
PY
chmod 600 "$DEPLOY_JSON"

QR_TOOL=""
if [ -x "$REPO_ROOT/.build/local-qr" ]; then
  QR_TOOL="$REPO_ROOT/.build/local-qr"
fi
python3 "$REPO_ROOT/client/generate-delivery.py" \
  --deployment "$DEPLOY_JSON" \
  --output "$PROFILE_DIR/delivery" \
  ${QR_TOOL:+--qr-tool "$QR_TOOL"}

"$SCRIPT_DIR/check-health.sh" --profile "$PROFILE_NAME"
echo "Device '${DEVICE_ID}' rotated. Re-import updated profile from $PROFILE_DIR/delivery/${DEVICE_ID}/."
