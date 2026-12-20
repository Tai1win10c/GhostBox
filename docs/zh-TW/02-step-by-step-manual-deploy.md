# 02 · 純手工分步部署指南（免一鍵腳本復現）

> [English](../02-step-by-step-manual-deploy.md) | **繁體中文**

若你希望親手掌握每一行設定與每一條 Linux 指令，可完全跳過 `scripts/bootstrap.sh`，依本手冊在全新 Ubuntu（22.04 / 24.04 / 26.04）或 Debian（12 / 13）VPS 上手工建置完全相同的環境。

> **防鎖死鐵律**：在**第 8 步**從本機確認兩條 WireGuard 帶外 SSH 通道皆可正常連線前，絕對不可在 `nftables` 中封鎖初始 SSH 連接埠 `22`！

---

## 第 1 步：安裝基礎套件與 Linux 原生 `TCP BBR + FQ`

透過初始 root SSH 登入 VPS，安裝相依套件並停用系統預設 `nginx.service`（改由專用隔離單元獨立啟動）：

```bash
apt-get update
apt-get install -y nftables wireguard-tools nginx-light vnstat unattended-upgrades python3 curl ca-certificates openssl
systemctl disable --now nginx.service || true
systemctl mask nginx.service || true
```

套用原生 `TCP BBR + FQ` 與停用封包轉發設定（不附加多餘緩衝區魔改參數）：

```bash
cp server/templates/95-svp-network.conf /etc/sysctl.d/95-svp-network.conf
cp server/templates/99-svp-bbr.conf /etc/sysctl.d/99-svp-bbr.conf
printf 'tcp_bbr\n' > /etc/modules-load.d/svp-bbr.conf
modprobe tcp_bbr
sysctl --system

# 驗證實際生效
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
```

---

## 第 2 步：安裝官方 `sing-box` 並驗證 SHA-256

以 `1.14.9`、`linux-amd64` 為例（ARM 伺服器請將 `amd64` 改為 `arm64`）：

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

## 第 3 步：建立低權限帳號與封閉本機 TLS 1.3 回落服務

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

## 第 4 步：產生 `manifest.json`、REALITY 金鑰與代理服務

1. 產生 REALITY 金鑰對與計量權杖：
   ```bash
   /usr/local/libexec/svp-sing-box generate reality-keypair
   openssl rand -hex 32 > /etc/svp-meter.key
   chmod 600 /etc/svp-meter.key
   ```
2. 為每台裝置產生隨機 UUID 與 8 位元組 hex `short_id`：
   ```bash
   python3 -c 'import uuid, secrets; print(uuid.uuid4(), secrets.token_hex(8))'
   ```
3. 建立 `/etc/svp/manifest.json`（填入你的主網卡、連接埠與裝置清單）。
4. 依 `server/templates/sing-box-server.json.tpl` 寫入 `/etc/svp-reality/config.json`（權限 `0640` `root:svp-reality`），並建立空白 `/etc/svp-pause.nft`（權限 `0600`）。
5. 安裝伺服器腳本與 systemd 單元：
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

## 第 5 步：設定 WireGuard 帶外管理隧道（僅雙對端）

產生 3 組 WireGuard 金鑰（伺服器、管理員、受限面板）：
```bash
wg genkey | tee srv.key | wg pubkey > srv.pub
wg genkey | tee admin.key | wg pubkey > admin.pub
wg genkey | tee panel.key | wg pubkey > panel.pub
```
寫入 `/etc/wireguard/wg0.conf`（權限 `0600`，將 `<WG_PORT>` 換成隨機高位 UDP 埠）：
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
啟用介面：
```bash
systemctl enable --now wg-quick@wg0
```

---

## 第 6 步：設定雙 SSH 金鑰與 `sshd` 加固

1. 於本機產生兩組獨立 Ed25519 SSH 金鑰（`~/.ssh/svp-myvps/admin` 與 `~/.ssh/svp-myvps/panel/identity`）。
2. 將 `admin.pub` 追加至 `/root/.ssh/authorized_keys`（`0600`）；將 `panel/identity.pub` 寫入 `/etc/ssh/svp-panel.keys`（`0600`）。
3. 渲染 `server/templates/sshd-svp.conf.tpl`（`@WG_PANEL_HOST@` 改為 `10.88.27.8`）至 `/etc/ssh/sshd_config.d/90-svp-hardening.conf`（`0600`）。
4. 語法檢查並重載：
   ```bash
   sshd -t
   systemctl reload ssh
   ```

---

## 第 7 步：載入「過渡期防火牆」（暫保留公網 22 埠）

1. 查詢 UID 並渲染 `/etc/svp-tcp.nft`：
   ```bash
   PROXY_UID=$(id -u svp-reality)
   TLS_UID=$(id -u svp-local-tls)
   sed -e "s/@PUBLIC_IFACE@/eth0/g" -e "s/@PUBLIC_PORT@/<VLESS_PORT>/g" \
       -e "s/@LOCAL_TLS_PORT@/63967/g" -e "s/@METER_PORT@/40215/g" \
       -e "s/@PROXY_UID@/${PROXY_UID}/g" -e "s/@TLS_UID@/${TLS_UID}/g" \
       server/templates/svp-tcp.nft.tpl > /etc/svp-tcp.nft
   chmod 600 /etc/svp-tcp.nft
   ```
2. 渲染 `server/templates/nftables.conf.tpl` 至 `/etc/nftables.conf`，**此時在 `@TRANSITIONAL_SSH_RULE@` 暫時保留**：
   ```nft
   iifname "eth0" tcp dport 22 ct state new counter accept
   ```
3. 校驗並啟用：
   ```bash
   nft -c -f /etc/nftables.conf
   systemctl enable --now nftables
   nft -f /etc/nftables.conf
   ```

---

## 第 8 步：本機驗通雙帶外隧道，掛載 90 秒自動還原後封鎖公網 22 埠

1. 在本機 `~/.ssh/svp-myvps/` 備妥 `wg-dualstack-proxy.py`、`sing-box`、`endpoint.json`、`manager.json.in`、`panel/tunnel.json.in`、`config`、`panel/config` 與 `known_hosts`（詳見 `client/templates/`）。
2. 於本機**另開終端機**驗證兩條帶外通道：
   ```bash
   ssh -F ~/.ssh/svp-myvps/config -o ControlMaster=no svp 'echo ADMIN_OK'
   ssh -F ~/.ssh/svp-myvps/panel/config -o ControlMaster=no svp status
   ```
3. 雙通道均成功後，先備份過渡期規則並啟動 90 秒死手開關自動還原，再移除公網 `22` 放行規則：
   ```bash
   cp -p /etc/nftables.conf /etc/nftables.conf.transitional
   systemd-run --on-active=90s --unit=svp-lockdown-rollback \
     /bin/bash -c 'cp -f /etc/nftables.conf.transitional /etc/nftables.conf && nft -f /etc/nftables.conf'
   # 從 /etc/nftables.conf 刪除公網 22 放行行後校驗並套用：
   nft -c -f /etc/nftables.conf && nft -f /etc/nftables.conf
   ```
4. 立即從本機再次驗證兩條帶外通道（`-o ControlMaster=no`），確認無誤後解除定時還原並封存防竄改基線：
   ```bash
   systemctl stop svp-lockdown-rollback.timer svp-lockdown-rollback.service || true
   rm -f /etc/nftables.conf.transitional
   /usr/local/sbin/svp-watch --refresh-baseline
   systemctl enable --now svp-watch.timer
   systemctl start svp-watch.service
   ```
