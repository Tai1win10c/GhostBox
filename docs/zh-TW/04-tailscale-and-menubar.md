# 04 · 選配視覺化控制台部署（Tailscale Web 面板 & macOS 選單列）

> [English](../04-tailscale-and-menubar.md) | **繁體中文**

GhostBox 核心層預設**零公網面板**；若你希望於手機或電腦直覺查看 CPU/記憶體/磁碟、四維流量圖表、安全稽核事件並一鍵暫停/恢復某台裝置，可按需啟用以下任一或兩個選配模組。

---

## 模組 1：Tailscale 內網專屬 Web 控制台（跨平台 / 手機通用）

### 安全保證與進階強化
- `dashboard/server.py` 僅監聽 `127.0.0.1:8787`（`MemoryMax=64M`），公網與 VLESS 代理程序均無法連線（`nftables` 強制封鎖 `svp-reality` 存取 `127.0.0.0/8` 與 `100.64.0.0/10`）。
- **`tailscale0` 僅放行 TCP `443` 防火牆收口**：`enable-tailscale-dashboard.sh` 強制執行 `tailscale set --ssh=false`，並在 `/etc/nftables.conf` 僅放行 `iifname "tailscale0" tcp dport 443 counter accept` 與 `udp dport 41641 counter accept`（自動收緊舊版整介面放行規則），確保 SSH 永遠僅限 WireGuard 帶外隧道。
- 透過 `tailscale serve` 自動簽發內網 HTTPS 憑證，部署腳本會強制檢查並確保 **Tailscale Funnel 處於關閉狀態**。
- 後端對所有路由（除 `/api/health`）強制檢驗 `Tailscale-User-Login` 信箱白名單；寫入介面 `POST /api/device/<id>/<pause|resume>` 額外要求 `X-Svp-Action: 1` 與同源 `Origin`，且基線 `verified == false` 時回傳 `HTTP 409` 拒絕變更。
- **內建回程 Ping 與封包遺失率監控**：每 30 秒以 ICMP 探測可自訂的公開電信商/DNS 目標（保留 60 分鐘 120 點環形緩衝，並以 `0600` 原子寫入持久化），搭配緊湊 Bento v2 介面、互動式 SVG 延遲曲線與遺失長條、即時 RTT 顯示、深淺色主題與 **`EN / 繁中`** 即時切換（零外部 CDN/JS）。

### 環境變數覆寫（`svp-dashboard.service`）
所有白名單與探測參數皆由 `/etc/svp/manifest.json` 載入，並可透過 systemd `Environment=` 覆寫（切勿將真實網域或個人信箱寫死在程式碼中）：
- `SVP_DASHBOARD_PORT`：本機回環監聽埠（預設 `8787`）。
- `SVP_ALLOWED_TS_HOST`：允許的 Tailscale MagicDNS 主機名（如 `my-vps.tailnet-xxxx.ts.net`）。
- `SVP_ALLOWED_TS_LOGINS`：以逗號分隔的允許 `Tailscale-User-Login` 信箱白名單（會與 `manifest.json` 合併）。
- `SVP_QUOTA_GB`：月度流量配額 GB（預設讀取 `manifest.json` 的 `quota_gb` 或 `1000`）。
- `SVP_PING_TARGETS_JSON`：選填 JSON 陣列，用於覆寫預設 ICMP 探測目標（`id`、`name`、`short`、`group`、`ip`、`color`）。

### 部署步驟
1. 經管理員 SSH 登入 VPS 安裝 Tailscale 並加入你的私有 Tailnet（**關閉 Tailscale SSH 與 DNS 接管**，避免干擾現有 `sshd` 與解析）：
   ```bash
   ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp
   curl -fsSL https://tailscale.com/install.sh | sh
   tailscale up --ssh=false --accept-dns=false --hostname=my-vps
   ```
   於 Tailscale Admin Console 為該 VPS 啟用 **HTTPS Certificates**（MagicDNS）與 **Disable key expiry**。
2. 於本機管理電腦執行一鍵啟用腳本：
   ```bash
   ./scripts/enable-tailscale-dashboard.sh \
     --profile <PROFILE_NAME> \
     --ts-host my-vps.tailnet-xxxx.ts.net \
     --allow-email you@example.com
   ```
3. 腳本會自動於 `~/.ssh/svp-<PROFILE_NAME>/backups/pre-dashboard-.../rollback-dashboard.sh` 建立**一鍵卸載還原腳本**，隨時可無痕移除並恢復基線。

### 於 iOS / macOS 的 Loon 內直接接入 Tailnet（免額外開 Tailscale App）
因 iOS 同時僅能啟用單一 VPN 通道，可直接使用 Loon 內建 `tailscale` 節點類型（詳見 `client/templates/loon-profile-snippet.tpl`）：
1. 在 `[General]` 的 `bypass-tun` 中**移除 `100.64.0.0/10`**；
2. 於 `[Proxy]` 加入：
   ```ini
   Tailscale = tailscale,control-url="https://controlplane.tailscale.com",hostname=loon-iphone,exit-node=none,accept-routes=false,accept-dns=false,magic-dns=true,allow-inbound=false,advertise-exit-node=false,udp=true
   ```
3. 於 `[Rule]` 最頂端加入：
   ```ini
   DOMAIN-SUFFIX,<your-tailnet-domain>,Tailscale
   IP-CIDR,100.64.0.0/10,Tailscale,no-resolve
   ```
4. 在 Loon 節點頁點擊 `Tailscale` 授權登入，接著在 Safari 開啟 `https://my-vps.tailnet-xxxx.ts.net`，點選分享 → **加入主畫面**即可如原生 App 般使用。

---

## 模組 2：macOS 原生選單列監控 App（`VPSMonitor.app` v2）

以 SwiftUI 與 `Charts` 為 macOS 14+ 打造，提供緊湊 4 分頁 Bento 介面（**Overview** / **Routes** / **Traffic** / **Security**）並支援**雙通道自動容錯移轉**：
- **主通道（選配）**：於 `profile.json` 設定 `dashboardURL`（執行 `enable-tailscale-dashboard.sh` 時會自動同步）或環境變數 `SVP_DASHBOARD_URL` 後，優先走私有 Tailscale Serve HTTPS API，即時呈現連線 RTT、60 分鐘回程延遲/封包遺失率曲線與 Tailnet 拓撲（`443 Only` / `Auto-Update`）。
- **自動救援備援**：若本機未連線 Tailnet、目標不可達或 `dashboardURL` 為 `null`，會自動退回受限的 `WireGuard + SSH` 帶外通道；若伺服器因安全基線失配回傳 `HTTP 409`，則立即拒絕操作且不會繞過安全策略退回 SSH。

### 設定檔說明
`bootstrap.sh` 會自動建立 `~/.ssh/svp-<PROFILE_NAME>/panel/profile.json` 與 `~/.ssh/svp-monitor` 符號連結，隨時可自行微調：
```json
{
  "title": "GhostBox",
  "subtitle": "US-West · VLESS Reality",
  "sshHost": "svp",
  "quotaGB": 1000,
  "defaultResetDay": 1,
  "loonNodeName": null,
  "consoleURL": "https://console.example.com/",
  "dashboardURL": "https://my-vps.tailnet-xxxx.ts.net",
  "deviceLabels": {
    "mac": "Primary Mac",
    "iphone": "iPhone"
  }
}
```
- `dashboardURL`：選填 Tailscale Serve 內網 HTTPS 網址（或本機測試 `http://127.0.0.1:<port>`）；留 `null` 則純走 `WireGuard + SSH`。
- `loonNodeName`：若本機裝有 `/usr/local/bin/loon-cli`，填入節點名即可顯示一鍵測速；留 `null` 則隱藏。
- `consoleURL`：選填服務商控制台 HTTPS 網址；留 `null` 則隱藏。

### 測試與安裝
```bash
cd macos-menubar
./scripts/check.sh                     # 單元測試 + NSPanel 選單高度防抖驗證
./scripts/build_and_run.sh --install   # 編譯、向量圖示、ad-hoc 簽章並安裝至 ~/Applications/VPSMonitor.app
```
