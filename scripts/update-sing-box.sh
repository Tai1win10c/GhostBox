#!/usr/bin/env bash
# Controlled sing-box upgrade with SHA-256 verification, offline config check,
# automatic rollback on failure, and integrity baseline sync.
set -euo pipefail

PROFILE_NAME=""
VERSION=""

usage() {
  cat <<'EOF'
Usage: ./scripts/update-sing-box.sh --profile <name> --version <x.y.z>

Options:
  --profile <name>    Profile name under ~/.ssh/svp-<name>
  --version <x.y.z>   Target sing-box release version (e.g. 1.14.10)
  -h, --help          Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --profile) PROFILE_NAME="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -z "$PROFILE_NAME" ] || [ -z "$VERSION" ]; then
  usage >&2
  exit 2
fi

PROFILE_DIR="$HOME/.ssh/svp-${PROFILE_NAME}"
if [ ! -f "$PROFILE_DIR/config" ]; then
  echo "Admin SSH config not found: $PROFILE_DIR/config" >&2
  exit 1
fi

echo "==> Running pre-upgrade Check A..."
"$(dirname "$0")/check-health.sh" --profile "$PROFILE_NAME"

echo "==> Upgrading remote /usr/local/libexec/svp-sing-box to v${VERSION}..."
ssh -T -F "$PROFILE_DIR/config" svp "VERSION='$VERSION' bash -s" <<'REMOTE'
set -euo pipefail
umask 077

case "$(uname -m)" in
  x86_64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *) echo "Unsupported arch: $(uname -m)" >&2; exit 1 ;;
esac

STAGE="$(mktemp -d /root/.svp-upgrade.XXXXXX)"
BACKUP="/root/svp-sing-box.prev-$(date +%Y%m%d-%H%M%S)"
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT

TAR="sing-box-${VERSION}-linux-${ARCH}.tar.gz"
BASE_URL="https://github.com/SagerNet/sing-box/releases/download/v${VERSION}"
curl -fsSL "${BASE_URL}/${TAR}" -o "${STAGE}/${TAR}"
curl -fsSL "${BASE_URL}/checksums.txt" -o "${STAGE}/checksums.txt"
(cd "$STAGE" && grep " ${TAR}\$" checksums.txt | sha256sum -c - >/dev/null)

tar -C "$STAGE" -xzf "${STAGE}/${TAR}"
NEW_BIN="${STAGE}/sing-box-${VERSION}-linux-${ARCH}/sing-box"
chmod 755 "$NEW_BIN"

# Pre-flight compatibility check against current config before swapping
"$NEW_BIN" version | head -n 1
"$NEW_BIN" check -c /etc/svp-reality/config.json
"$NEW_BIN" check -c /run/svp-reality/active.json

cp -p /usr/local/libexec/svp-sing-box "$BACKUP"
rollback() {
  echo "Upgrade verification failed; restoring previous binary from $BACKUP" >&2
  install -m 755 "$BACKUP" /usr/local/libexec/svp-sing-box
  systemctl restart svp-reality.service svp-meter.service || true
}
trap 'rollback; cleanup' ERR

install -m 755 "$NEW_BIN" /usr/local/libexec/svp-sing-box.new
mv -f /usr/local/libexec/svp-sing-box.new /usr/local/libexec/svp-sing-box
systemctl restart svp-reality.service svp-meter.service
sleep 2
systemctl is-active --quiet svp-reality.service
systemctl is-active --quiet svp-meter.service

# Confirm svp-meter API stream stays compatible
python3 - <<'PY'
import json, time
from pathlib import Path
u = json.loads(Path("/var/lib/svp-meter/usage.json").read_text(encoding="utf-8"))
if not u.get("ready") or time.time() - u.get("saved", 0) > 15:
    raise SystemExit("svp-meter stream did not become ready with new sing-box version")
PY

/usr/local/sbin/svp-watch --refresh-baseline
systemctl start svp-watch.service
trap cleanup EXIT
echo "UPGRADE_OK (backup retained at $BACKUP)"
REMOTE

echo "==> Running post-upgrade Check A + Check B..."
"$(dirname "$0")/check-health.sh" --profile "$PROFILE_NAME" --full
