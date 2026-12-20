# GhostBox AI Agent 自動化部署與維運守則（`AGENTS.zh-TW.md`）

> [English](AGENTS.md) | **繁體中文**
>
> 支援 `AGENTS.md` 慣例的 AI 開發/維運助手（Antigravity、Claude Code、Gemini CLI、Codex 等）可自動載入本守則。
> 你也可以直接對 AI 說：**「先完整閱讀 `AGENTS.zh-TW.md`，幫我部署一台新 VPS / 做一次日常雙通道巡檢 / 檢查月度更新」**。

---

## 一、不可逾越的安全紅線

1. **嚴禁輸出或外洩任何敏感憑證**：
   - 禁止在對話回覆或日誌中列印私鑰、WireGuard 金鑰、VLESS UUID、REALITY 私鑰/公鑰/`short_id`、meter 權杖、完整 `deployment.json`、完整 Loon 設定檔或使用者真實公網 IP。
   - 檢查指令僅輸出布林值、計數、服務狀態、校驗旗標與脫敏摘要。
2. **嚴禁削弱隱身與隔離邊界**：
   - 禁止在公網網卡開放 SSH（`22`）、HTTP（`80`）、HTTPS（`443`）或 Web 控制台（`8787`）。
   - 禁止開啟 WireGuard IP 轉發（`ip_forward=1`）、NAT，或將 `wg0` 恢復為日常代理出口。
   - 禁止將 REALITY `handshake` 回落地址改為外部網站、共享 CDN 或反向代理；必須維持本機 `127.0.0.1` 封閉 Nginx TLS 1.3 `404`。
   - 禁止安裝會注入防火牆/NAT 規則的容器執行環境（例如預設組態的 Docker）或第三方黑盒網路調優腳本。
   - 禁止開啟 `tailscale funnel`；若啟用選配 Web 控制台，必須保持 `tailscale serve` 僅限私有 Tailnet，並強制啟用 `allowed_ts_logins` 白名單。
3. **嚴禁盲目覆蓋防竄改基線**：
   - 當 `verified == false` 或 `svp-watch` 回報 `ssh`/`peers`/`exposure`/`config` 漂移時，**必須先逐項查明差異並向使用者回報**，嚴禁直接執行 `svp-watch --refresh-baseline` 掩蓋告警。
4. **嚴禁在未驗證帶外通道前封鎖初始 SSH**：
   - 任何防火牆或 SSH 異動前，必須保留可用管理連線、備份受影響檔案、以 `nft -c -f` 與 `sshd -t` 預檢，並確認帶外通道可正常連線。

---

## 二、標準託管維運流程

### 任務 1：引導部署一台全新 VPS
1. 向使用者確認參數並協助寫入本機 `config/deploy.env`（已列入 `.gitignore`，嚴禁提交）：
   - `PROFILE_NAME`、`VPS_IPV4`（及選填 `VPS_IPV6`）、`INITIAL_SSH_PORT`、`DEVICES` 裝置清單。
2. 先執行 `./scripts/bootstrap.sh --dry-run --config config/deploy.env` 確認離線渲染無誤。
3. 確認本機已備妥 `sing-box` 與 `python3`，經使用者確認後執行 `./scripts/bootstrap.sh --config config/deploy.env`。
4. 部署後執行 `./scripts/check-health.sh --profile <PROFILE_NAME> --full`，按「目前狀態 → 本機交付路徑 → 待使用者實機驗收項目」格式回報。

### 任務 2：日常雙通道健康巡檢（唯讀、零改動）
1. 優先執行 Check A（受限面板通道，非 root）：
   ```bash
   ./scripts/check-health.sh --profile <PROFILE_NAME>
   ```
2. 如需核對 systemd 單元、防火牆語法、`sing-box` 版本與原生 `BBR + FQ`，追加 `--full` 執行 Check B：
   ```bash
   ./scripts/check-health.sh --profile <PROFILE_NAME> --full
   ```
3. 回報項目：
   - 兩條管理通道連通狀態、`verified` 結果、`peers` 數量（應恆為 `2`）與 `reboot` 旗標；
   - 8 項安全稽核子項（`ssh`/`peers`/`exposure`/`config`/`updates`/`kernel`/`microcode`/`backup`）與近 24 小時事件計數；
   - 各裝置暫停/在線狀態與累計上傳/下載位元組。
   - **切勿**為了驗證接管而主動暫停裝置或重啟服務。

### 任務 3：月度受控更新檢查
1. 系統安全修補已由 `unattended-upgrades` 每日自動安裝；先以唯讀方式檢查：
   - `/var/lib/apt/periodic/unattended-upgrades-stamp` 更新時間與 `apt list --upgradable`；
   - `/run/reboot-required` 是否存在（**禁止未經同意擅自重開機**）；
   - 對比目前 `/usr/local/libexec/svp-sing-box version` 與上游官方穩定版 Release。
2. 若需升級 `sing-box` 並獲使用者同意，使用內建安全升級腳本（自動完成 SHA-256 校驗、離線 `check`、`svp-meter` 相容性驗證、失敗自動還原與基線同步）：
   ```bash
   ./scripts/update-sing-box.sh --profile <PROFILE_NAME> --version <TARGET_VERSION>
   ```

### 任務 4：單裝置暫停 / 恢復或遺失金鑰輪換
- **暫時暫停/恢復**（經受限面板通道）：
  ```bash
  ssh -nT -F "$HOME/.ssh/svp-<PROFILE_NAME>/panel/config" svp "pause <device_id>"
  ssh -nT -F "$HOME/.ssh/svp-<PROFILE_NAME>/panel/config" svp "resume <device_id>"
  ```
- **裝置遺失或金鑰疑似外洩**（立即作廢舊 UUID 與 `short_id`）：
  ```bash
  ./scripts/rotate-device-keys.sh --profile <PROFILE_NAME> --device <device_id>
  ```

---

## 三、需要停止並交由人類介入的情境

遇到以下任一狀況，Agent 必須立即停止操作並回報使用者：
1. `verified == false` 且無法以已授權異動解釋 `nftables`、`wg0`、`authorized_keys` 或 `manifest.json` 差異。
2. 連續兩次帶外隧道連線失敗（嚴禁刪除本機 `known_hosts` 指紋以繞過主機金鑰警告）。
3. 需執行核心重開機、更換公網 IP、重裝系統或調整服務商帳單。
4. 需求與第一章任一條安全紅線衝突。
