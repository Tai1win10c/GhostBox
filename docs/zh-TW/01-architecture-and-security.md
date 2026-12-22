# 01 · 架構設計與安全威脅模型

> [English](../01-architecture-and-security.md) | **繁體中文**

本文說明 **GhostBox** 各層元件的設計依據、安全邊界與實務取捨。

---

## 1. 資料面與控制面徹底解耦

傳統代理腳本常把「代理服務、SSH 登入、Web 面板」全部暴露在同一張公網網卡上，一旦面板出現鑑權漏洞、SSH 遭暴力破解或代理埠遭掃描探測，整台伺服器都會面臨風險。

GhostBox 將 VPS 劃分為**嚴格隔離的兩條平面**：

1. **資料面（日常代理流量）**：
   - 僅執行單一代理核心：官方 `sing-box`（`svp-reality.service`），監聽高位隨機 TCP 連接埠（支援 IPv4 + IPv6 雙棧或純 IPv4）。
   - 採用 **`VLESS + REALITY + Vision`**：每台裝置擁有獨立的 `UUID` 與 8 位元組 `short_id`，可在不影響其他裝置憑證的情況下單獨暫停或撤銷。
   - **核心態 UID 出站隔離（`nftables`）**：`svp-reality` 以低權限系統帳號執行，`table inet svp_tcp` 的 `chain proxy` 在核心層直接攔截該 UID 發往以下目標的所有連線：
     - 本機回環、私有網段與雲端中繼資料位址（`127.0.0.0/8`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、`169.254.0.0/16`）；
     - Tailscale 內網段（`100.64.0.0/10`）——**連上代理節點的裝置絕無可能橫向存取你的 Tailnet 或本機 Web 控制台**；
     - 垃圾郵件與常見濫用連接埠（TCP `25`、`53`、`135`、`139`、`445`、`853`）；
     - 非 TCP 封包與 IPv6 出站（讓所有代理流量出口固定落在乾淨的 VPS IPv4 上，避免敏感帳號因 IPv6 歸屬地漂移觸發風控）。

2. **控制面（帶外管理與安全巡檢）**：
   - 公網網卡預設規則為 **`policy drop`**：`22`、`80`、`443`、`8787` 對外部掃描器呈現完全靜默黑洞。
   - 核心模組 `WireGuard`（`wg0`）監聽獨立高位隨機 UDP 連接埠，**停用 IP 轉發（`ip_forward=0`）與 NAT**，僅保留兩個管理身分：
     - **管理員身分（`.9`）**：透過 Ed25519 金鑰登入 `root` 執行維運。
     - **受限面板身分（`.8`）**：經 `sshd` 的 `Match Address` + `ForceCommand /usr/local/sbin/svp-panel` 強制鎖定，僅允許 `status`、`pause <device>`、`resume <device>`，禁用 TTY、連接埠轉發與任何 Shell 指令。
   - 本機透過 `client/wg-dualstack-proxy.py` 啟動免 Root 使用者態 `sing-box` WireGuard 隧道作為 SSH `ProxyCommand`：
     - 設定檔經匿名記憶體管道 `/dev/fd/<n>` 傳入，不在磁碟遺留任何含私鑰的暫存檔；
     - 具備 IPv6 路由時自動優先走 IPv6，若 3.5 秒內未收到遠端 SSH Banner 則無縫回退 IPv4（複用同一 TCP 連線，不產生多餘失敗登入紀錄）。
   - **選配 Tailscale Serve 嚴格收口（`tailscale0` 僅放行 TCP `443`）**：
     - 啟用選配內網 Web 控制台時，`nftables` 將 `tailscale0` 入站規則收斂為 `iifname "tailscale0" tcp dport 443 counter accept` 與 `udp dport 41641 counter accept`（供 P2P 直連穿透）。
     - 強制執行 `tailscale set --ssh=false`，確保 SSH 管理永遠僅限於獨立的 `wg0` WireGuard 隧道，不從 `tailscale0` 暴露。

---

## 2. 為什麼採用「127.0.0.1 封閉 TLS 1.3 404」回落？

常見教學多將 REALITY `handshake` 指向外部大站或 Cloudflare 共享 CDN 網域，這在實務上伴隨兩項風險：
1. **被動流量盜刷與放大**：當連接埠被掃描器命中或遭陌生人探測時，代理核心會將未認證握手與請求轉發至外部目標，持續消耗你的 VPS 流量配額。
2. **外部目標不可控**：外部網站調整憑證、變更 TLS 策略或封鎖機房 IP，皆可能無預警導致節點異常。

GhostBox 的解法：
- 在 VPS 本機執行極簡 `svp-local-tls.service`（獨立低權限 `svp-local-tls` 帳號，僅綁定 `127.0.0.1:<LOCAL_TLS_PORT>`，TLS 1.3 + HTTP/2，自簽 ECDSA P-256 憑證，所有請求直接 `return 404;` 並立即斷開 `keepalive_timeout 0`）。
- 搭配 `nftables` 硬規則 `meta skuid @TLS_UID@ oifname != "lo" drop` 與 systemd `IPAddressDeny=any` / `IPAddressAllow=localhost`。
- **取捨說明**：自簽本機憑證面對嚴格檢驗公開 CA 信任鏈的深度主動探測時隱蔽性略遜於持證自有網域，但結合高位隨機連接埠、SYN 速率限制與零外站轉發，可達成**零網域維護成本、零第三方依賴、100% 免疫回落流量盜刷**。

---

## 3. 雙層防竄改基線與零存取明細計量

- **第一層（`svp-panel` 即時指紋 `/etc/svp-panel.sha256`）**：
  每次執行 `status`、`pause` 或 `resume` 時即時計算 `nft table inet svp`、`wg0 allowed-ips`、`/root/.ssh/authorized_keys`、`/etc/ssh/svp-panel.keys`、`/etc/nftables.conf` 與 `/etc/svp/manifest.json` 的 SHA-256；一旦失配，`verified` 立刻變為 `false` 並拒絕一切裝置狀態異動（回傳碼 `65`）。
- **第二層（`svp-watch` 每分鐘全量稽核 `/etc/svp-watch.json`）**：
  進一步涵蓋 `svp-tcp.nft`（自動過濾動態限速集合 `# count N` 避免誤報）、所有 systemd 單元、`/usr/local/libexec/svp-sing-box` 二進位檔、設定與憑證，同時監控：
  - `unattended-upgrades` 執行健康度與 48 小時新鮮度；
  - 新核心是否等待重開機與 CPU 微碼修補狀態；
  - SSH 認證失敗次數（僅計數，絕不留存 IP 或日誌原文）；
  - 5 分鐘流量激增（≥ 2 GB）與「裝置幾乎無代理流量但公網網卡暴增 ≥ 100 MB」的異常偷跑告警。
- **零存取明細計量（`svp-meter`）**：
  經 `127.0.0.1` + systemd `LoadCredential` 憑證訂閱 `sing-box` 本機 API，僅依裝置 ID 累計上傳/下載位元組與在線狀態，絕不記錄造訪網域、目標 IP 或連線明細。
