# 03 · 用戶端接入與防洩漏指南（Loon & sing-box）

> [English](../03-client-setup-loon-singbox.md) | **繁體中文**

部署完成後，`client/generate-delivery.py` 會將各裝置的獨立節點憑證寫入本機受限目錄：
`~/.ssh/svp-<PROFILE_NAME>/delivery/`（目錄權限 `0700`，檔案權限 `0600`）。

> **安全提醒**：每台裝置都有獨立 UUID 與 `short_id`，請僅透過離線方式（AirDrop 或本機拷貝）傳給本人裝置。**嚴禁**將節點連結或設定檔上傳至任何線上訂閱轉換、測速或線上 QR Code 網站。

---

## 1. iOS / macOS（Loon 用戶端）

開啟 `~/.ssh/svp-<PROFILE_NAME>/delivery/<device_id>/loon-snippet.conf`，將 `[Proxy]`、`[Proxy Group]`、`[Remote Rule]` 與 `[Rule]` 合併進你的 Loon 設定檔：

1. **雙棧入口選擇**：
   - IPv4 與 IPv6 入口共用同一組裝置 UUID（由伺服器統一計量與暫停/恢復）。
   - 預設建議使用 **IPv4 入口**；當寬頻或行動網路具備良好 IPv6 路由時，可手動切換至 **IPv6 入口**。
2. **選配固定出口分流規則集**：
   - 若希望將 AI 服務（OpenAI / Anthropic / Google AI 等）與 Meta 流量嚴格固定在自建 GhostBox 出口，可訂閱公開規則集 [`Tai1win10c/loon-ai-rules`](https://github.com/Tai1win10c/loon-ai-rules)，並置於寬泛 Google / Apple / 通用代理規則之前：
     - `https://raw.githubusercontent.com/Tai1win10c/loon-ai-rules/main/AI-Suite.list`
     - `https://raw.githubusercontent.com/Tai1win10c/loon-ai-rules/main/Meta-Suite.list`
   - 將策略組直接綁定至 `GhostBox` 手選組，避免混入其他自動切換節點造成出口 IP 漂移。
3. **DNS 與 WebRTC 防洩漏設定**：
   - 保持 `skip-cert-verify=false` 與 `udp=false`（VLESS-TCP-Vision 僅代理 TCP）。
   - 於 Loon「DNS 設定」啟用經代理轉發的 DoH/DoT，並**關閉「查詢回落（DNS Fallback）」**，避免海外網域短暫抖動時回退至本地電信商 DNS。
   - 保留 `AND,((PROTOCOL,UDP),(DEST-PORT,3478)),REJECT` 與 `19302` 規則以封鎖常見 STUN / WebRTC 真實 IP 探測（若需使用特定語音通話或 P2P 遊戲，再針對對應 App 放行）。

---

## 2. Android / Windows / Linux（官方 `sing-box` 用戶端）

1. 從 [SagerNet/sing-box 官方 Release](https://github.com/SagerNet/sing-box/releases)、Google Play 或 F-Droid 安裝官方用戶端。
2. 匯入 `~/.ssh/svp-<PROFILE_NAME>/delivery/<device_id>/sing-box-client.json`，或直接掃描 `~/.ssh/svp-<PROFILE_NAME>/delivery/index.html` 中本機離線產生的 QR Code。
3. 產生的 `sing-box-client.json` 已內建：
   - `flow: "xtls-rprx-vision"` + `utls: chrome`；
   - `strategy: "ipv4_only"` 與經代理轉發的 DoH（`detour: "proxy"`）；
   - 自動封鎖 UDP `443`（強制平滑降級為 TCP Vision）與 `3478`、`19302`（STUN 防洩漏）。

---

## 3. 首次連線驗收清單

建議在 Wi-Fi 與行動網路下分別核對：
1. **出口 IP 一致性**：確認對外出口 IPv4 與你的 VPS 公網 IPv4 一致（即便經 IPv6 入口連線亦然）。
2. **DNS 與 WebRTC 檢測**：確認無本地電信商 DNS 解析紀錄，且瀏覽器 WebRTC 候選位址未暴露真實寬頻 IP。
3. **伺服器計量核對**：於管理機執行 `./scripts/check-health.sh --profile <PROFILE_NAME>`，確認該裝置顯示 `online=True` 且上下行位元組正常遞增。
