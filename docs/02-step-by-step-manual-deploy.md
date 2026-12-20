# 02 · Manual Step-by-Step Deployment Guide

> **English** | [繁體中文](zh-TW/02-step-by-step-manual-deploy.md)

Prefer to understand and run every Linux command yourself instead of using `scripts/bootstrap.sh`? Follow this runbook on a fresh Ubuntu (22.04 / 24.04 / 26.04) or Debian (12 / 13) VPS.

> **Anti-Lockout Rule**: NEVER drop public SSH port `22` in `nftables` until **Step 8** confirms both out-of-band WireGuard SSH channels connect cleanly from your workstation.

---

## Step 1: Base Packages & Native Linux `TCP BBR + FQ`

Log in via initial root SSH, install required packages, and mask the default `nginx.service` (our isolated loopback unit runs independently):

```bash
apt-get update
apt-get install -y nftables wireguard-tools nginx-light vnstat unattended-upgrades python3 curl ca-certificates openssl
systemctl disable --now nginx.service || true
systemctl mask nginx.service || true
```

Apply native `TCP BBR + FQ` and disable IP forwarding (no bloated buffer overrides):

```bash
cp server/templates/95-svp-network.conf /etc/sysctl.d/95-svp-network.conf
cp server/templates/99-svp-bbr.conf /etc/sysctl.d/99-svp-bbr.conf
printf 'tcp_bbr\n' > /etc/modules-load.d/svp-bbr.conf
modprobe tcp_bbr
sysctl --system

# Verify runtime values
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
```

---

## Step 2: Install Official `sing-box` with SHA-256 Verification

Example for `1.14.9` on `linux-amd64` (replace `amd64` with `arm64` for ARM servers):

```bash
VER="1.14.9"
ARCH="amd64"
TAR="sing-box-${VER}-linux-${ARCH}.tar.gz"
mkdir -p /tmp/sb && cd /tmp/sb
curl -fsSLO "https://github.com/SagerNet/sing-box/releases/download/v${VER}/${TAR}"
curl -fsSLO "https://github.com/SagerNet/sing-box/releases/download/v${VER}/checksums.txt"
grep " ${TAR}\$" checksums.txt | sha256sum -c -
tar -xzf "${TAR}"
install -d -m 755 /usr/local/libexec
install -m 755 "sing-box-${VER}-linux-${ARCH}/sing-box" /usr/local/libexec/svp-sing-box
/usr/local/libexec/svp-sing-box version
rm -rf /tmp/sb
```

---

## Step 3: Unprivileged Accounts & Closed Loopback TLS 1.3 Responder

```bash
useradd --system --no-create-home --shell /usr/sbin/nologin svp-reality
useradd --system --no-create-home --shell /usr/sbin/nologin svp-local-tls

install -d -m 750 -o root -g svp-local-tls /etc/svp-local-tls
sed 's/@LOCAL_TLS_PORT@/63967/g' server/templates/nginx-local-tls.conf.tpl > /etc/svp-local-tls/nginx.conf
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 825 \
  -subj "/CN=internal.invalid.arpa" -addext "subjectAltName=DNS:internal.invalid.arpa" \
  -keyout /etc/svp-local-tls/server.key -out /etc/svp-local-tls/server.pem
chown root:svp-local-tls /etc/svp-local-tls/server.key /etc/svp-local-tls/server.pem
chmod 640 /etc/svp-local-tls/server.key
chmod 644 /etc/svp-local-tls/server.pem

install -m 644 server/templates/svp-local-tls.service /etc/systemd/system/svp-local-tls.service
systemctl daemon-reload
systemctl enable --now svp-local-tls.service
```

---

## Step 4: Manifest, REALITY Credentials & Proxy Services

1. Generate REALITY keypair and meter bearer secret:
   ```bash
   /usr/local/libexec/svp-sing-box generate reality-keypair
   openssl rand -hex 32 > /etc/svp-meter.key
   chmod 600 /etc/svp-meter.key
   ```
2. Generate one UUID and 8-byte hex `short_id` per device:
   ```bash
   python3 -c 'import uuid, secrets; print(uuid.uuid4(), secrets.token_hex(8))'
   ```
3. Create `/etc/svp/manifest.json` (with your `public_iface`, `public_port`, `wg_iface`, and `devices` list).
4. Render `server/templates/sing-box-server.json.tpl` to `/etc/svp-reality/config.json` (`0640` `root:svp-reality`) and create an empty `/etc/svp-pause.nft` (`0600`).
5. Install scripts and systemd units:
   ```bash
   install -m 700 server/svp-users /usr/local/libexec/svp-users
   install -m 700 server/svp-meter /usr/local/libexec/svp-meter
   install -m 700 server/svp-panel /usr/local/sbin/svp-panel
   install -m 700 server/svp-watch /usr/local/sbin/svp-watch
   install -d -m 700 /var/lib/svp-watch

   install -m 644 server/templates/svp-reality.service /etc/systemd/system/
   sed 's/@METER_PORT@/40215/g' server/templates/svp-meter.service > /etc/systemd/system/svp-meter.service
   sed 's/@WG_IFACE@/wg0/g' server/templates/svp-watch.service > /etc/systemd/system/svp-watch.service
   install -m 644 server/templates/svp-watch.timer /etc/systemd/system/

   systemctl daemon-reload
   systemctl enable --now svp-reality.service svp-meter.service
   ```

---

## Step 5: Out-of-Band WireGuard Management Tunnel (2 Peers Only)

Generate three WireGuard keypairs (server, admin, restricted panel):
```bash
wg genkey | tee srv.key | wg pubkey > srv.pub
wg genkey | tee admin.key | wg pubkey > admin.pub
wg genkey | tee panel.key | wg pubkey > panel.pub
```
Write `/etc/wireguard/wg0.conf` (`0600`, replacing `<WG_PORT>` with a random high UDP port):
```ini
[Interface]
Address = 10.88.27.1/24
ListenPort = <WG_PORT>
PrivateKey = <SERVER_WG_PRIVATE_KEY>

[Peer]
PublicKey = <PANEL_WG_PUBLIC_KEY>
AllowedIPs = 10.88.27.8/32

[Peer]
PublicKey = <ADMIN_WG_PUBLIC_KEY>
AllowedIPs = 10.88.27.9/32
```
Enable the interface:
```bash
systemctl enable --now wg-quick@wg0
```

---

## Step 6: Dual SSH Keys & `sshd` Hardening

1. Generate two dedicated Ed25519 SSH keypairs locally (`~/.ssh/svp-myvps/admin` and `~/.ssh/svp-myvps/panel/identity`).
2. Append `admin.pub` to `/root/.ssh/authorized_keys` (`0600`) and write `panel/identity.pub` to `/etc/ssh/svp-panel.keys` (`0600`).
3. Render `server/templates/sshd-svp.conf.tpl` (`@WG_PANEL_HOST@` -> `10.88.27.8`) to `/etc/ssh/sshd_config.d/90-svp-hardening.conf` (`0600`).
4. Validate and reload:
   ```bash
   sshd -t
   systemctl reload ssh
   ```

---

## Step 7: Load Transitional `nftables` (Public Port `22` Temporarily Kept Open)

1. Render `/etc/svp-tcp.nft` using the actual UIDs of `svp-reality` and `svp-local-tls`:
   ```bash
   PROXY_UID=$(id -u svp-reality)
   TLS_UID=$(id -u svp-local-tls)
   sed -e "s/@PUBLIC_IFACE@/eth0/g" -e "s/@PUBLIC_PORT@/<VLESS_PORT>/g" \
       -e "s/@LOCAL_TLS_PORT@/63967/g" -e "s/@METER_PORT@/40215/g" \
       -e "s/@PROXY_UID@/${PROXY_UID}/g" -e "s/@TLS_UID@/${TLS_UID}/g" \
       server/templates/svp-tcp.nft.tpl > /etc/svp-tcp.nft
   chmod 600 /etc/svp-tcp.nft
   ```
2. Render `server/templates/nftables.conf.tpl` to `/etc/nftables.conf`, **keeping this temporary rule in `@TRANSITIONAL_SSH_RULE@`**:
   ```nft
   iifname "eth0" tcp dport 22 ct state new counter accept
   ```
3. Validate and enable:
   ```bash
   nft -c -f /etc/nftables.conf
   systemctl enable --now nftables
   nft -f /etc/nftables.conf
   ```

---

## Step 8: Verify Out-of-Band SSH, Then Lock Down Port `22` with 90s Rollback

1. Place `wg-dualstack-proxy.py`, `sing-box`, `endpoint.json`, `manager.json.in`, `panel/tunnel.json.in`, `config`, `panel/config`, and `known_hosts` under `~/.ssh/svp-myvps/` (see `client/templates/`).
2. From a **new local terminal**, verify BOTH channels before closing port 22:
   ```bash
   ssh -F ~/.ssh/svp-myvps/config -o ControlMaster=no svp 'echo ADMIN_OK'
   ssh -F ~/.ssh/svp-myvps/panel/config -o ControlMaster=no svp status
   ```
3. Once both succeed, back up the transitional ruleset, arm a 90-second automatic rollback timer, and remove the public port `22` rule:
   ```bash
   cp -p /etc/nftables.conf /etc/nftables.conf.transitional
   systemd-run --on-active=90s --unit=svp-lockdown-rollback \
     /bin/bash -c 'cp -f /etc/nftables.conf.transitional /etc/nftables.conf && nft -f /etc/nftables.conf'
   # Remove the public TCP 22 accept line from /etc/nftables.conf, then validate and apply:
   nft -c -f /etc/nftables.conf && nft -f /etc/nftables.conf
   ```
4. Immediately re-verify BOTH WireGuard SSH channels (`-o ControlMaster=no`) from your workstation. Once verified, disarm the timer and seal the tamper baseline:
   ```bash
   systemctl stop svp-lockdown-rollback.timer svp-lockdown-rollback.service || true
   rm -f /etc/nftables.conf.transitional
   /usr/local/sbin/svp-watch --refresh-baseline
   systemctl enable --now svp-watch.timer
   systemctl start svp-watch.service
   ```
