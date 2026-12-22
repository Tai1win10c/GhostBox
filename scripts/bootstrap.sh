#!/usr/bin/env bash
# Two-phase anti-lockout bootstrap installer for GhostBox.
# Bash 3.2 compatible (macOS & Linux). Supports --dry-run for local offline verification.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_FILE="$REPO_ROOT/config/deploy.env"
DRY_RUN=0
FORCE_NEW=0

usage() {
  cat <<'EOF'
Usage: ./scripts/bootstrap.sh [OPTIONS]

Options:
  --config <path>       Path to deploy.env (default: config/deploy.env)
  --dry-run             Render and validate all templates offline in a temp directory
  --force-new-profile   Allow overwriting an existing ~/.ssh/svp-<profile> directory
  -h, --help            Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --config)
      CONFIG_FILE="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --force-new-profile)
      FORCE_NEW=1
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

if [ "$DRY_RUN" -eq 1 ] && [ ! -f "$CONFIG_FILE" ]; then
  CONFIG_FILE="$REPO_ROOT/config/deploy.env.example"
fi

if [ ! -f "$CONFIG_FILE" ]; then
  echo "Config file not found: $CONFIG_FILE" >&2
  echo "Copy config/deploy.env.example to config/deploy.env and fill in your VPS details first." >&2
  exit 1
fi

# shellcheck disable=SC1090
source "$CONFIG_FILE"

PROFILE_NAME="${PROFILE_NAME:-us-west}"
NODE_TITLE="${NODE_TITLE:-GhostBox}"
NODE_SUBTITLE="${NODE_SUBTITLE:-VLESS · REALITY}"
VPS_IPV4="${VPS_IPV4:-}"
VPS_IPV6="${VPS_IPV6:-}"
INITIAL_SSH_HOST="${INITIAL_SSH_HOST:-$VPS_IPV4}"
INITIAL_SSH_PORT="${INITIAL_SSH_PORT:-22}"
INITIAL_SSH_USER="${INITIAL_SSH_USER:-root}"
INITIAL_SSH_KEY="${INITIAL_SSH_KEY:-}"
PUBLIC_IFACE="${PUBLIC_IFACE:-}"
VLESS_PORT="${VLESS_PORT:-}"
WG_PORT="${WG_PORT:-}"
LOCAL_TLS_PORT="${LOCAL_TLS_PORT:-63967}"
METER_PORT="${METER_PORT:-40215}"
WG_IFACE="${WG_IFACE:-wg0}"
WG_SUBNET_PREFIX="${WG_SUBNET_PREFIX:-10.88.27}"
REALITY_SNI="${REALITY_SNI:-internal.invalid.arpa}"
DEVICES="${DEVICES:-mac:Primary Mac,iphone:iPhone,work:Work Laptop,android:Android Phone}"
MONTHLY_QUOTA_GB="${MONTHLY_QUOTA_GB:-1000}"
BILLING_RESET_DAY="${BILLING_RESET_DAY:-1}"
CONSOLE_URL="${CONSOLE_URL:-}"
SING_BOX_VERSION="${SING_BOX_VERSION:-1.14.9}"

umask 077

validate_and_render_bundle() {
  local work_dir="$1"
  local profile_dir="$2"
  local detected_iface="$3"
  local mode="$4"

  SVP_REPO_ROOT="$REPO_ROOT" \
  SVP_WORK_DIR="$work_dir" \
  SVP_PROFILE_DIR="$profile_dir" \
  SVP_MODE="$mode" \
  SVP_NODE_TITLE="$NODE_TITLE" \
  SVP_NODE_SUBTITLE="$NODE_SUBTITLE" \
  SVP_VPS_IPV4="$VPS_IPV4" \
  SVP_VPS_IPV6="$VPS_IPV6" \
  SVP_INITIAL_SSH_PORT="$INITIAL_SSH_PORT" \
  SVP_PUBLIC_IFACE="$detected_iface" \
  SVP_VLESS_PORT="$VLESS_PORT" \
  SVP_WG_PORT="$WG_PORT" \
  SVP_LOCAL_TLS_PORT="$LOCAL_TLS_PORT" \
  SVP_METER_PORT="$METER_PORT" \
  SVP_WG_IFACE="$WG_IFACE" \
  SVP_WG_SUBNET_PREFIX="$WG_SUBNET_PREFIX" \
  SVP_REALITY_SNI="$REALITY_SNI" \
  SVP_DEVICES="$DEVICES" \
  SVP_MONTHLY_QUOTA_GB="$MONTHLY_QUOTA_GB" \
  SVP_BILLING_RESET_DAY="$BILLING_RESET_DAY" \
  SVP_CONSOLE_URL="$CONSOLE_URL" \
  python3 - <<'PY'
import base64
import ipaddress
import json
import os
from pathlib import Path
import random
import re
import secrets
import subprocess
import uuid

repo = Path(os.environ["SVP_REPO_ROOT"])
work = Path(os.environ["SVP_WORK_DIR"])
profile_dir = Path(os.environ["SVP_PROFILE_DIR"])
mode = os.environ["SVP_MODE"]

ipv4 = os.environ["SVP_VPS_IPV4"].strip()
ipv6 = os.environ["SVP_VPS_IPV6"].strip()
ipaddress.IPv4Address(ipv4)
if ipv6:
    ipaddress.IPv6Address(ipv6)

subnet = os.environ["SVP_WG_SUBNET_PREFIX"].strip()
wg_server = f"{subnet}.1"
wg_panel = f"{subnet}.8"
wg_admin = f"{subnet}.9"
for ip in (wg_server, wg_panel, wg_admin):
    ipaddress.IPv4Address(ip)

rng = random.SystemRandom()
vless_port = int(os.environ["SVP_VLESS_PORT"] or rng.randint(41000, 61999))
wg_port = int(os.environ["SVP_WG_PORT"] or rng.randint(41000, 61999))
while wg_port == vless_port:
    wg_port = rng.randint(41000, 61999)
local_tls_port = int(os.environ["SVP_LOCAL_TLS_PORT"])
meter_port = int(os.environ["SVP_METER_PORT"])
init_ssh_port = int(os.environ["SVP_INITIAL_SSH_PORT"])

for p in (vless_port, wg_port, local_tls_port, meter_port, init_ssh_port):
    if not (1 <= p <= 65535):
        raise ValueError(f"Invalid port: {p}")

iface = os.environ["SVP_PUBLIC_IFACE"].strip() or "eth0"
wg_iface = os.environ["SVP_WG_IFACE"].strip() or "wg0"
sni = os.environ["SVP_REALITY_SNI"].strip()
if not re.fullmatch(r"[A-Za-z0-9.-]{3,128}", sni):
    raise ValueError(f"Invalid REALITY_SNI: {sni}")

dev_id_re = re.compile(r"^[a-z0-9][a-z0-9_-]{0,23}$")
reserved = {"admin", "root", "all", "eth0", "reality"}
devices = []
seen = set()
for entry in os.environ["SVP_DEVICES"].split(","):
    entry = entry.strip()
    if not entry:
        continue
    if ":" in entry:
        dev_id, label = entry.split(":", 1)
    else:
        dev_id, label = entry, entry
    dev_id = dev_id.strip()
    label = label.strip() or dev_id
    if not dev_id_re.fullmatch(dev_id) or dev_id in reserved or dev_id in seen:
        raise ValueError(f"Invalid or duplicate device id: {dev_id}")
    seen.add(dev_id)
    devices.append({
        "id": dev_id,
        "label": label,
        "uuid": str(uuid.uuid4()),
        "short_id": secrets.token_hex(8),
    })

if not (1 <= len(devices) <= 16):
    raise ValueError("DEVICES must define between 1 and 16 devices")

def dummy_keypair():
    priv = base64.b64encode(secrets.token_bytes(32)).decode("ascii")
    pub = base64.b64encode(secrets.token_bytes(32)).decode("ascii")
    return priv, pub

def real_keypair(kind):
    sb = profile_dir / "sing-box"
    sb_bin = str(sb) if sb.is_file() else "sing-box"
    out = subprocess.check_output([sb_bin, "generate", kind], text=True, timeout=10)
    priv = pub = ""
    for line in out.splitlines():
        if line.startswith("PrivateKey:"):
            priv = line.split(":", 1)[1].strip()
        elif line.startswith("PublicKey:"):
            pub = line.split(":", 1)[1].strip()
    if not priv or not pub:
        raise RuntimeError(f"Failed to parse sing-box generate {kind}")
    return priv, pub

if mode == "dry-run":
    wg_srv_priv, wg_srv_pub = dummy_keypair()
    wg_adm_priv, wg_adm_pub = dummy_keypair()
    wg_pnl_priv, wg_pnl_pub = dummy_keypair()
    reality_priv, reality_pub = dummy_keypair()
else:
    wg_srv_priv, wg_srv_pub = real_keypair("wg-keypair")
    wg_adm_priv, wg_adm_pub = real_keypair("wg-keypair")
    wg_pnl_priv, wg_pnl_pub = real_keypair("wg-keypair")
    reality_priv, reality_pub = real_keypair("reality-keypair")

meter_secret = secrets.token_hex(32)
dual_stack = bool(ipv6)

manifest = {
    "node_name": os.environ["SVP_NODE_TITLE"],
    "dual_stack": dual_stack,
    "public_iface": iface,
    "wg_iface": wg_iface,
    "wg_server_ip": wg_server,
    "wg_panel_ip": f"{wg_panel}/32",
    "wg_admin_ip": f"{wg_admin}/32",
    "public_port": vless_port,
    "local_tls_port": local_tls_port,
    "meter_port": meter_port,
    "quota_gb": int(os.environ["SVP_MONTHLY_QUOTA_GB"]),
    "devices": [{"id": d["id"], "label": d["label"]} for d in devices],
    "dashboard": {
        "enabled": False,
        "port": 8787,
        "allowed_ts_host": "",
        "allowed_ts_logins": [],
    },
}

inbounds = []
listen_addrs = [ipv4, ipv6] if dual_stack else [ipv4]
for idx, addr in enumerate(listen_addrs):
    inbounds.append({
        "type": "vless",
        "tag": "vless-in-v6" if ":" in addr else "vless-in-v4",
        "listen": addr,
        "listen_port": vless_port,
        "users": [
            {"name": d["id"], "uuid": d["uuid"], "flow": "xtls-rprx-vision"}
            for d in devices
        ],
        "tls": {
            "enabled": True,
            "server_name": sni,
            "reality": {
                "enabled": True,
                "handshake": {"server": "127.0.0.1", "server_port": local_tls_port},
                "private_key": reality_priv,
                "short_id": [d["short_id"] for d in devices],
            },
        },
    })

tpl_dir = repo / "server" / "templates"
c_tpl_dir = repo / "client" / "templates"
(work / "server").mkdir(parents=True, exist_ok=True)
(work / "client").mkdir(parents=True, exist_ok=True)

def render(src, mapping):
    txt = src.read_text(encoding="utf-8")
    for k, v in mapping.items():
        txt = txt.replace(k, str(v))
    left = re.findall(r"@[A-Z0-9_]+@", txt)
    if left:
        raise ValueError(f"Unreplaced placeholder(s) in {src.name}: {left}")
    return txt

base_map = {
    "@PUBLIC_IFACE@": iface,
    "@WG_IFACE@": wg_iface,
    "@WG_PORT@": wg_port,
    "@PUBLIC_PORT@": vless_port,
    "@LOCAL_TLS_PORT@": local_tls_port,
    "@METER_PORT@": meter_port,
    "@WG_PANEL_HOST@": wg_panel,
    "@WG_ADMIN_HOST@": wg_admin,
    "@WG_SERVER_HOST@": wg_server,
    "@INBOUNDS_JSON@": json.dumps(inbounds, indent=2),
    "@METER_SECRET@": meter_secret,
    "@TAILSCALE_RULES@": "",
}

trans_rule = f'        # Phase-1 transitional SSH (removed atomically in Phase 2)\n        iifname "{iface}" tcp dport {init_ssh_port} ct state new counter accept\n'

(work / "server" / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
(work / "server" / "meter.key").write_text(meter_secret + "\n", encoding="utf-8")
(work / "server" / "sing-box-config.json").write_text(render(tpl_dir / "sing-box-server.json.tpl", base_map), encoding="utf-8")
(work / "server" / "nginx-local-tls.conf").write_text(render(tpl_dir / "nginx-local-tls.conf.tpl", base_map), encoding="utf-8")
(work / "server" / "sshd-svp.conf").write_text(render(tpl_dir / "sshd-svp.conf.tpl", base_map), encoding="utf-8")
(work / "server" / "nftables-transitional.conf").write_text(
    render(tpl_dir / "nftables.conf.tpl", {**base_map, "@TRANSITIONAL_SSH_RULE@": trans_rule}),
    encoding="utf-8",
)
(work / "server" / "nftables-final.conf").write_text(
    render(tpl_dir / "nftables.conf.tpl", {**base_map, "@TRANSITIONAL_SSH_RULE@": ""}),
    encoding="utf-8",
)
(work / "server" / "svp-tcp.nft.tpl").write_text(
    (tpl_dir / "svp-tcp.nft.tpl").read_text(encoding="utf-8")
    .replace("@PUBLIC_IFACE@", iface)
    .replace("@PUBLIC_PORT@", str(vless_port))
    .replace("@LOCAL_TLS_PORT@", str(local_tls_port))
    .replace("@METER_PORT@", str(meter_port)),
    encoding="utf-8",
)
(work / "server" / "svp-meter.service").write_text(render(tpl_dir / "svp-meter.service", base_map), encoding="utf-8")
(work / "server" / "svp-watch.service").write_text(render(tpl_dir / "svp-watch.service", base_map), encoding="utf-8")

wg0_conf = f"""[Interface]
Address = {wg_server}/24
ListenPort = {wg_port}
PrivateKey = {wg_srv_priv}

# Restricted panel monitor identity
[Peer]
PublicKey = {wg_pnl_pub}
AllowedIPs = {wg_panel}/32

# Administrator SSH identity
[Peer]
PublicKey = {wg_adm_pub}
AllowedIPs = {wg_admin}/32
"""
(work / "server" / "wg0.conf").write_text(wg0_conf, encoding="utf-8")

# Client templates
c_common = {
    "@VPS_IPV4@": ipv4,
    "@WG_PORT@": wg_port,
    "@WG_SERVER_PUBLIC_KEY@": wg_srv_pub,
    "@WG_SERVER_IP@": wg_server,
    "@PROFILE_DIR@": str(profile_dir),
}
(work / "client" / "manager.json.in").write_text(
    render(c_tpl_dir / "wg-tunnel.json.in.tpl", {**c_common, "@WG_CLIENT_CIDR@": f"{wg_admin}/32", "@WG_CLIENT_PRIVATE_KEY@": wg_adm_priv}),
    encoding="utf-8",
)
(work / "client" / "tunnel.json.in").write_text(
    render(c_tpl_dir / "wg-tunnel.json.in.tpl", {**c_common, "@WG_CLIENT_CIDR@": f"{wg_panel}/32", "@WG_CLIENT_PRIVATE_KEY@": wg_pnl_priv}),
    encoding="utf-8",
)
(work / "client" / "ssh-admin.config").write_text(render(c_tpl_dir / "ssh-admin.config.tpl", c_common), encoding="utf-8")
(work / "client" / "ssh-panel.config").write_text(render(c_tpl_dir / "ssh-panel.config.tpl", c_common), encoding="utf-8")
(work / "client" / "endpoint.json").write_text(
    json.dumps({"target_ip": wg_server, "target_port": 22, "ipv6_endpoint": ipv6 or None}, indent=2) + "\n",
    encoding="utf-8",
)
(work / "client" / "profile.json").write_text(
    json.dumps({
        "title": os.environ["SVP_NODE_TITLE"],
        "subtitle": os.environ["SVP_NODE_SUBTITLE"],
        "sshHost": "svp",
        "quotaGB": int(os.environ["SVP_MONTHLY_QUOTA_GB"]),
        "defaultResetDay": int(os.environ["SVP_BILLING_RESET_DAY"]),
        "loonNodeName": None,
        "consoleURL": os.environ["SVP_CONSOLE_URL"] or None,
        "dashboardURL": None,
        "deviceLabels": {d["id"]: d["label"] for d in devices},
    }, indent=2, ensure_ascii=False) + "\n",
    encoding="utf-8",
)

deployment = {
    "node_title": os.environ["SVP_NODE_TITLE"],
    "vps_ipv4": ipv4,
    "vps_ipv6": ipv6,
    "vless_port": vless_port,
    "wg_port": wg_port,
    "reality_sni": sni,
    "reality_public_key": reality_pub,
    "devices": devices,
}
(work / "client" / "deployment.json").write_text(json.dumps(deployment, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

# Validate rendered JSON files
for jf in (
    work / "server" / "manifest.json",
    work / "server" / "sing-box-config.json",
    work / "client" / "endpoint.json",
    work / "client" / "profile.json",
    work / "client" / "deployment.json",
):
    json.loads(jf.read_text(encoding="utf-8"))

print(f"Rendered bundle OK (iface={iface}, dual_stack={dual_stack}, vless_port={vless_port}, wg_port={wg_port}, devices={len(devices)})")
PY
}

if [ "$DRY_RUN" -eq 1 ]; then
  TMP_WORK="$(mktemp -d)"
  trap 'rm -rf "$TMP_WORK"' EXIT
  validate_and_render_bundle "$TMP_WORK" "$TMP_WORK/profile" "${PUBLIC_IFACE:-eth0}" "dry-run"
  python3 "$REPO_ROOT/client/generate-delivery.py" \
    --deployment "$TMP_WORK/client/deployment.json" \
    --output "$TMP_WORK/delivery"
  echo "Dry-run completed cleanly (zero network or ~/.ssh modifications)."
  exit 0
fi

# Real two-phase deployment
if [ -z "$VPS_IPV4" ] || [ "$VPS_IPV4" = "203.0.113.10" ]; then
  echo "Refusing to deploy with example/empty VPS_IPV4 ($VPS_IPV4). Edit $CONFIG_FILE first." >&2
  exit 1
fi

PROFILE_DIR="$HOME/.ssh/svp-${PROFILE_NAME}"
if [ -e "$PROFILE_DIR" ] && [ "$FORCE_NEW" -ne 1 ]; then
  echo "Profile directory already exists: $PROFILE_DIR" >&2
  echo "Refusing to overwrite existing keys. Pass --force-new-profile only for a fresh VPS." >&2
  exit 1
fi

mkdir -p -m 700 "$PROFILE_DIR" "$PROFILE_DIR/panel" "$PROFILE_DIR/backups"

# Ensure local sing-box binary is available for keygen and WireGuard ProxyCommand
if [ ! -x "$PROFILE_DIR/sing-box" ]; then
  if command -v sing-box >/dev/null 2>&1; then
    cp "$(command -v sing-box)" "$PROFILE_DIR/sing-box"
    chmod 700 "$PROFILE_DIR/sing-box"
  else
    echo "Local sing-box binary not found on PATH." >&2
    echo "Install sing-box locally (e.g. 'brew install sing-box' on macOS) or place binary at $PROFILE_DIR/sing-box and re-run." >&2
    exit 1
  fi
fi

# Generate dedicated Ed25519 SSH keypairs locally (admin + restricted panel)
[ -f "$PROFILE_DIR/admin" ] || ssh-keygen -t ed25519 -N "" -C "svp-admin-${PROFILE_NAME}" -f "$PROFILE_DIR/admin" >/dev/null
[ -f "$PROFILE_DIR/panel/identity" ] || ssh-keygen -t ed25519 -N "" -C "svp-panel-${PROFILE_NAME}" -f "$PROFILE_DIR/panel/identity" >/dev/null
chmod 600 "$PROFILE_DIR/admin" "$PROFILE_DIR/panel/identity"

SSH_OPTS=(-p "$INITIAL_SSH_PORT" -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
if [ -n "$INITIAL_SSH_KEY" ]; then
  SSH_OPTS+=(-i "$INITIAL_SSH_KEY")
fi
TARGET_SSH="${INITIAL_SSH_USER}@${INITIAL_SSH_HOST}"

echo "==> [Phase 1/2] Checking initial SSH connectivity & detecting primary NIC..."
REMOTE_INFO="$(ssh "${SSH_OPTS[@]}" "$TARGET_SSH" '
  set -eu
  iface="$(ip -4 route show default | awk "/default/{print \$5; exit}")"
  arch="$(uname -m)"
  hostkey="$(cat /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null || true)"
  printf "%s\n%s\n%s\n" "$iface" "$arch" "$hostkey"
')"
DETECTED_IFACE="${PUBLIC_IFACE:-$(printf '%s\n' "$REMOTE_INFO" | sed -n '1p')}"
REMOTE_ARCH="$(printf '%s\n' "$REMOTE_INFO" | sed -n '2p')"
REMOTE_HOSTKEY="$(printf '%s\n' "$REMOTE_INFO" | sed -n '3p')"

if [ -z "$DETECTED_IFACE" ] || [ -z "$REMOTE_HOSTKEY" ]; then
  echo "Failed to detect remote NIC or Ed25519 host key." >&2
  exit 1
fi

printf '%s %s\n' "$VPS_IPV4" "$REMOTE_HOSTKEY" > "$PROFILE_DIR/known_hosts"
chmod 600 "$PROFILE_DIR/known_hosts"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
validate_and_render_bundle "$STAGE_DIR" "$PROFILE_DIR" "$DETECTED_IFACE" "live"

# Write local client management channel files
cp "$STAGE_DIR/client/manager.json.in" "$PROFILE_DIR/manager.json.in"
cp "$STAGE_DIR/client/tunnel.json.in" "$PROFILE_DIR/panel/tunnel.json.in"
cp "$STAGE_DIR/client/ssh-admin.config" "$PROFILE_DIR/config"
cp "$STAGE_DIR/client/ssh-panel.config" "$PROFILE_DIR/panel/config"
cp "$STAGE_DIR/client/endpoint.json" "$PROFILE_DIR/endpoint.json"
cp "$STAGE_DIR/client/profile.json" "$PROFILE_DIR/panel/profile.json"
cp "$STAGE_DIR/client/deployment.json" "$PROFILE_DIR/deployment.json"
cp "$REPO_ROOT/client/wg-dualstack-proxy.py" "$PROFILE_DIR/wg-dualstack-proxy.py"
chmod 600 "$PROFILE_DIR/manager.json.in" "$PROFILE_DIR/panel/tunnel.json.in" \
  "$PROFILE_DIR/config" "$PROFILE_DIR/panel/config" "$PROFILE_DIR/endpoint.json" \
  "$PROFILE_DIR/panel/profile.json" "$PROFILE_DIR/deployment.json"
chmod 700 "$PROFILE_DIR/wg-dualstack-proxy.py"

cat > "$PROFILE_DIR/connect" <<EOF
#!/bin/bash
set -eu
exec /usr/bin/python3 "$PROFILE_DIR/wg-dualstack-proxy.py" manager.json.in
EOF
cat > "$PROFILE_DIR/panel/connect" <<EOF
#!/bin/bash
set -eu
exec /usr/bin/python3 "$PROFILE_DIR/wg-dualstack-proxy.py" panel/tunnel.json.in
EOF
chmod 700 "$PROFILE_DIR/connect" "$PROFILE_DIR/panel/connect"

# Bundle remote payload tarball
mkdir -p "$STAGE_DIR/payload"
cp "$STAGE_DIR/server/"* "$STAGE_DIR/payload/"
cp "$REPO_ROOT/server/svp-users" "$REPO_ROOT/server/svp-meter" "$REPO_ROOT/server/svp-panel" "$REPO_ROOT/server/svp-watch" "$STAGE_DIR/payload/"
cp "$REPO_ROOT/server/templates/95-svp-network.conf" \
   "$REPO_ROOT/server/templates/99-svp-bbr.conf" \
   "$REPO_ROOT/server/templates/svp-reality.service" \
   "$REPO_ROOT/server/templates/svp-local-tls.service" \
   "$REPO_ROOT/server/templates/svp-watch.timer" \
   "$STAGE_DIR/payload/"
cp "$PROFILE_DIR/admin.pub" "$STAGE_DIR/payload/admin.pub"
cp "$PROFILE_DIR/panel/identity.pub" "$STAGE_DIR/payload/panel.pub"

echo "==> [Phase 1/2] Uploading and staging server components (public SSH stays OPEN)..."
tar -C "$STAGE_DIR/payload" -czf - . | ssh "${SSH_OPTS[@]}" "$TARGET_SSH" \
  "SING_BOX_VERSION='$SING_BOX_VERSION' REALITY_SNI='$REALITY_SNI' WG_IFACE='$WG_IFACE' PUBLIC_IFACE='$DETECTED_IFACE' bash -s" <<'REMOTE_PHASE1'
set -euo pipefail
umask 077
export DEBIAN_FRONTEND=noninteractive

STAGE="/root/.svp-bootstrap-stage"
rm -rf "$STAGE"
mkdir -p -m 700 "$STAGE"
tar -C "$STAGE" -xzf -

apt-get update -qq
apt-get install -y -qq nftables wireguard-tools vnstat unattended-upgrades python3 curl ca-certificates openssl >/dev/null
if ! command -v nginx >/dev/null 2>&1; then
  apt-get install -y -qq nginx-light >/dev/null 2>&1 || apt-get install -y -qq nginx >/dev/null
fi
systemctl disable --now nginx.service >/dev/null 2>&1 || true
systemctl mask nginx.service >/dev/null 2>&1 || true

# Native Linux TCP BBR + FQ + no forwarding
install -m 644 "$STAGE/95-svp-network.conf" /etc/sysctl.d/95-svp-network.conf
install -m 644 "$STAGE/99-svp-bbr.conf" /etc/sysctl.d/99-svp-bbr.conf
printf 'tcp_bbr\n' > /etc/modules-load.d/svp-bbr.conf
modprobe tcp_bbr || true
sysctl --system >/dev/null

# Install official sing-box binary with SHA-256 verification
case "$(uname -m)" in
  x86_64) SB_ARCH="amd64" ;;
  aarch64|arm64) SB_ARCH="arm64" ;;
  *) echo "Unsupported CPU architecture: $(uname -m)" >&2; exit 1 ;;
esac
SB_TAR="sing-box-${SING_BOX_VERSION}-linux-${SB_ARCH}.tar.gz"
SB_URL="https://github.com/SagerNet/sing-box/releases/download/v${SING_BOX_VERSION}/${SB_TAR}"
SUM_URL="https://github.com/SagerNet/sing-box/releases/download/v${SING_BOX_VERSION}/checksums.txt"
curl -fsSL "$SB_URL" -o "$STAGE/$SB_TAR"
curl -fsSL "$SUM_URL" -o "$STAGE/checksums.txt"
(cd "$STAGE" && grep " ${SB_TAR}\$" checksums.txt | sha256sum -c - >/dev/null)
tar -C "$STAGE" -xzf "$STAGE/$SB_TAR"
install -d -m 755 /usr/local/libexec
install -m 755 "$STAGE/sing-box-${SING_BOX_VERSION}-linux-${SB_ARCH}/sing-box" /usr/local/libexec/svp-sing-box

# Dedicated unprivileged system users
id -u svp-reality >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin svp-reality
id -u svp-local-tls >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin svp-local-tls
PROXY_UID="$(id -u svp-reality)"
TLS_UID="$(id -u svp-local-tls)"

# Install manifests, scripts, configs, certs
install -d -m 755 /etc/svp
install -m 644 "$STAGE/manifest.json" /etc/svp/manifest.json
install -d -m 750 -o root -g svp-reality /etc/svp-reality
install -m 640 -o root -g svp-reality "$STAGE/sing-box-config.json" /etc/svp-reality/config.json
install -d -m 750 -o root -g svp-local-tls /etc/svp-local-tls
install -m 644 "$STAGE/nginx-local-tls.conf" /etc/svp-local-tls/nginx.conf
if [ ! -f /etc/svp-local-tls/server.pem ]; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 825 \
    -subj "/CN=${REALITY_SNI}" -addext "subjectAltName=DNS:${REALITY_SNI}" \
    -keyout /etc/svp-local-tls/server.key -out /etc/svp-local-tls/server.pem >/dev/null 2>&1
fi
chown root:svp-local-tls /etc/svp-local-tls/server.key /etc/svp-local-tls/server.pem
chmod 640 /etc/svp-local-tls/server.key
chmod 644 /etc/svp-local-tls/server.pem

install -m 600 "$STAGE/meter.key" /etc/svp-meter.key
install -m 700 "$STAGE/svp-users" /usr/local/libexec/svp-users
install -m 700 "$STAGE/svp-meter" /usr/local/libexec/svp-meter
install -m 700 "$STAGE/svp-panel" /usr/local/sbin/svp-panel
install -m 700 "$STAGE/svp-watch" /usr/local/sbin/svp-watch
install -d -m 700 /var/lib/svp-watch
: > /etc/svp-pause.nft
chmod 600 /etc/svp-pause.nft

sed -e "s/@PROXY_UID@/${PROXY_UID}/g" -e "s/@TLS_UID@/${TLS_UID}/g" \
  "$STAGE/svp-tcp.nft.tpl" > /etc/svp-tcp.nft
chmod 600 /etc/svp-tcp.nft

install -m 600 "$STAGE/nftables-transitional.conf" /etc/nftables.conf.transitional
install -m 600 "$STAGE/nftables-final.conf" /etc/nftables.conf.final
install -m 600 /etc/nftables.conf.transitional /etc/nftables.conf

# WireGuard management tunnel
install -d -m 700 /etc/wireguard
install -m 600 "$STAGE/wg0.conf" "/etc/wireguard/${WG_IFACE}.conf"

# SSH keys & hardening (append admin key; install panel restricted key)
install -d -m 700 /root/.ssh
touch /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys
grep -qF "$(cat "$STAGE/admin.pub")" /root/.ssh/authorized_keys || cat "$STAGE/admin.pub" >> /root/.ssh/authorized_keys
install -m 600 "$STAGE/panel.pub" /etc/ssh/svp-panel.keys
install -d -m 755 /etc/ssh/sshd_config.d
install -m 600 "$STAGE/sshd-svp.conf" /etc/ssh/sshd_config.d/90-svp-hardening.conf
sshd -t

# Systemd units
install -m 644 "$STAGE/svp-local-tls.service" /etc/systemd/system/svp-local-tls.service
install -m 644 "$STAGE/svp-reality.service" /etc/systemd/system/svp-reality.service
install -m 644 "$STAGE/svp-meter.service" /etc/systemd/system/svp-meter.service
install -m 644 "$STAGE/svp-watch.service" /etc/systemd/system/svp-watch.service
install -m 644 "$STAGE/svp-watch.timer" /etc/systemd/system/svp-watch.timer

nft -c -f /etc/nftables.conf
nft -c -f /etc/nftables.conf.final

systemctl daemon-reload
systemctl enable --now "wg-quick@${WG_IFACE}" nftables vnstat svp-local-tls svp-reality svp-meter
systemctl reload ssh || systemctl reload sshd
systemctl is-active svp-local-tls svp-reality svp-meter "wg-quick@${WG_IFACE}" nftables >/dev/null
echo "PHASE1_REMOTE_OK"
REMOTE_PHASE1

echo "==> [Gate] Verifying BOTH WireGuard out-of-band SSH channels before closing port ${INITIAL_SSH_PORT}..."
ssh -nT -F "$PROFILE_DIR/config" -o ControlMaster=no -o ControlPath=none svp 'echo ADMIN_CHANNEL_OK'
ssh -nT -F "$PROFILE_DIR/panel/config" -o ControlMaster=no -o ControlPath=none svp status | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["peers"]==2 and len(d["clients"])>=1; print("PANEL_CHANNEL_OK")'

echo "==> [Phase 2/2] Arming 90s dead-man rollback & locking down public SSH port ${INITIAL_SSH_PORT}..."
ssh -T -F "$PROFILE_DIR/config" -o ControlMaster=no -o ControlPath=none svp 'bash -s' <<'REMOTE_PHASE2'
set -euo pipefail
systemctl stop svp-lockdown-rollback.timer 2>/dev/null || true
systemd-run --on-active=90s --unit=svp-lockdown-rollback \
  /bin/bash -c 'cp -f /etc/nftables.conf.transitional /etc/nftables.conf && nft -f /etc/nftables.conf' >/dev/null
install -m 600 /etc/nftables.conf.final /etc/nftables.conf
nft -f /etc/nftables.conf
echo "LOCKDOWN_APPLIED"
REMOTE_PHASE2

echo "==> [Phase 2/2] Re-verifying WireGuard channels after lockdown & disarming rollback timer..."
ssh -T -F "$PROFILE_DIR/config" -o ControlMaster=no -o ControlPath=none svp 'bash -s' <<'REMOTE_SEAL'
set -euo pipefail
systemctl stop svp-lockdown-rollback.timer svp-lockdown-rollback.service 2>/dev/null || true
rm -rf /root/.svp-bootstrap-stage /etc/nftables.conf.transitional /etc/nftables.conf.final
/usr/local/sbin/svp-watch --refresh-baseline
systemctl enable --now svp-watch.timer
systemctl start svp-watch.service
echo "BASELINE_SEALED"
REMOTE_SEAL

ssh -nT -F "$PROFILE_DIR/panel/config" -o ControlMaster=no -o ControlPath=none svp status | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["verified"] is True; print("FINAL_VERIFIED_TRUE")'

# Link ~/.ssh/svp-monitor for VPSMonitor.app if not already configured
if [ ! -e "$HOME/.ssh/svp-monitor" ]; then
  ln -s "$PROFILE_DIR" "$HOME/.ssh/svp-monitor"
fi

# Generate local offline delivery artifacts (+ QR codes if on macOS with swiftc)
QR_TOOL=""
if [ "$(uname -s)" = "Darwin" ] && command -v swiftc >/dev/null 2>&1; then
  mkdir -p "$REPO_ROOT/.build"
  if swiftc "$REPO_ROOT/macos-menubar/scripts/local-qr.swift" -o "$REPO_ROOT/.build/local-qr" 2>/dev/null; then
    QR_TOOL="$REPO_ROOT/.build/local-qr"
  fi
fi

python3 "$REPO_ROOT/client/generate-delivery.py" \
  --deployment "$PROFILE_DIR/deployment.json" \
  --output "$PROFILE_DIR/delivery" \
  ${QR_TOOL:+--qr-tool "$QR_TOOL"}

echo ""
echo "Deployment complete and baseline verified!"
echo "  Admin SSH:   ssh -F $PROFILE_DIR/config svp"
echo "  Health check: ./scripts/check-health.sh --profile $PROFILE_NAME --full"
echo "  Deliveries:  $PROFILE_DIR/delivery/index.html"
