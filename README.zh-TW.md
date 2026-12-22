# GhostBox

<p align="center">
  <strong>幽靈級隱身 · 零公網管理面 · 防流量盜刷的雙棧 VPS 代理與帶外維運套件</strong>
</p>

<p align="center">
  <a href="README.md">English</a> | <strong>繁體中文</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Core-sing--box%201.14+-10b981.svg" alt="sing-box 1.14+">
  <img src="https://img.shields.io/badge/OS-Ubuntu%20%7C%20Debian-orange.svg" alt="Ubuntu / Debian">
  <a href="https://x.com/tai1win10c"><img src="https://img.shields.io/badge/X-@tai1win10c-000000.svg?logo=x&logoColor=white" alt="Follow on X"></a>
</p>

**GhostBox** 是一套面向個人與小團隊的**高安全、零公網管理面暴露、防流量盜刷、可長期穩定維護**的 VPS 雙棧代理與帶外維運方案。

本方案完全不使用黑盒第三方一鍵腳本，全部基於 Linux 原生機制（`nftables`、`systemd` 沙箱、`WireGuard` 核心模組、原生 `TCP BBR + FQ`、`unattended-upgrades`）與官方 `sing-box` 二進位檔建置；同時提供**兩階段防鎖死一鍵引導腳本**、**純手工分步部署手冊**與 **`AGENTS.zh-TW.md` AI 託管守則**。

---

## 核心架構總覽

```mermaid
flowchart LR
    subgraph Client["用戶端裝置（macOS / iOS / Android / Linux / Windows）"]
        ProxyApp["代理用戶端\n(Loon / sing-box)"]
        AdminSSH["管理員 / 巡檢終端\n(wg-dualstack-proxy.py\n免 Root 記憶體管道傳參)"]
        MenuBar["選配：macOS 選單列\nVPSMonitor.app"]
        Browser["選配：手機 / 電腦瀏覽器\n(僅限私有 Tailnet)"]
    end

    subgraph Public["公網入口（預設 DROP，22 / 80 / 443 / 8787 完全隱身）"]
        P1["TCP 高位隨機連接埠\nSYN 限速：單IP 15/s · 全域 50/s"]
        P2["UDP 高位隨機連接埠\n無有效金鑰完全靜音丟棄"]
    end

    subgraph VPS["目標 VPS（Ubuntu 22.04–26.04 / Debian 12–13）"]
        SB["svp-reality (sing-box)\nVLESS + REALITY + Vision\n低權限沙箱 · UID 出站隔離"]
        Nginx["svp-local-tls (Nginx)\n127.0.0.1 TLS 1.3 404\n禁止任何對外出站連線"]
        Meter["svp-meter\n127.0.0.1 零明細位元組計量"]
        WG["wg0 (WireGuard)\n僅供帶外管理 · 禁轉發 / 禁 NAT"]
        SSHD["sshd (僅隧道內可達)\nadmin 全權金鑰 / panel 受限 ForceCommand"]
        Watch["svp-watch (每 60 秒)\n雙層 SHA-256 防竄改基線"]
        Dash["選配：svp-dashboard\n127.0.0.1:8787 · 30s Ping 監控\nTailscale Serve 僅放行 TCP 443"]
    end

    ProxyApp -->|"VLESS + REALITY + Vision\n(IPv4 / IPv6 雙棧)"| P1 --> SB
    SB -->|"未認證 / 主動探測回落"| Nginx
    SB -.->|"僅統計各裝置累計位元組"| Meter
    AdminSSH -->|"IPv6 優先 / 3.5s 回退 IPv4"| P2 --> WG --> SSHD
    MenuBar -->|"主通道：Tailscale HTTPS\n自動備援：WG + SSH"| Dash
    MenuBar -.->|"WG 救援備援通道"| AdminSSH
    SSHD -->|"svp-panel (status / pause / resume)"| Watch
    Browser -->|"Tailscale Serve HTTPS\n(tailscale0 僅 443 · 停用 Funnel)"| Dash --> SSHD
```

---

## 為什麼選擇 GhostBox？（與常見一鍵腳本的差異）

| 安全維度 | 常見一鍵腳本 / 面板痛點 | GhostBox 方案 |
|---|---|---|
| **REALITY 回落防盜刷** | 回落指向外部大站或 Cloudflare 共享 CDN，遭掃描探測時可能被陌生人透傳消耗大量流量 | **本機封閉回落**：未認證請求只轉往 `127.0.0.1` 的低權限 Nginx TLS 1.3 回傳 `404` 並立即斷線，`nftables` 依 UID 封死其任何對外連線，**100% 免疫回落偷跑流量** |
| **公網攻擊面與 SSH 隱身** | 公網長期暴露 `22` / `80` / `443` 或 Web 面板連接埠，終日遭掃描與暴力破解 | **公網預設 DROP**：`22`、`80`、`443`、`8787` 對公網徹底靜默；管理全面走獨立 `WireGuard` 帶外隧道（無有效金鑰完全不回封包，且**停用轉發與 NAT**） |
| **權限分離與防誤操作** | 日常查狀態或暫停裝置也拿 `root` 密碼/私鑰直連 | **雙管理身分分離**：`admin` 金鑰用於系統維護，`panel` 金鑰經 `sshd Match Address + ForceCommand` 鎖定僅可執行 `status` / `pause <dev>` / `resume <dev>`，無法執行任意 Shell 指令 |
| **防竄改基線與異常感知** | 伺服器遭偷改規則、植入公鑰或異常跑流量卻毫無察覺 | **雙層 SHA-256 防竄改基線**：`svp-watch` 每分鐘核對防火牆、WG 對端、SSH 授權、設定與二進位雜湊；基線失配自動鎖定裝置控制並針對 5 分鐘流量激增或空閒偷跑告警 |
| **嚴格零存取明細隱私** | 代理日誌或面板留存大量造訪網域與 IP 紀錄 | **零目的地日誌**：`sing-box` 與本機回落 Nginx 均關閉存取日誌；`svp-meter` 僅於 `127.0.0.1` 統計各裝置累計上傳/下載位元組與在線狀態 |
| **網路擁塞控制** | 第三方魔改腳本胡亂堆砌超大緩衝區參數，反而造成記憶體抖動或斷流 | **Linux 原生 `TCP BBR + FQ`**：僅寫入 `default_qdisc = fq` 與 `tcp_congestion_control = bbr` 兩行標準核心參數 |
| **防 SSH 鎖死部署** | 改防火牆關閉 22 埠前未驗證隧道，一步失誤直接失聯 | **兩階段部署 + 90 秒死手開關自動還原**：Phase 1 保持 22 埠開啟並實測雙帶外通道連通；Phase 2 封鎖 22 埠前先掛載 90 秒定時還原任務，二次驗通後自動解除 |

---

## 模組化元件一覽

1. **核心層（必選）** — `server/` + `client/` + `scripts/bootstrap.sh`
   - 同時支援 **IPv4 + IPv6 雙棧**與**純 IPv4** VPS，自動偵測主網卡（相容 `eth0`、`ens3`、`enp1s0` 等），支援 Ubuntu 22.04/24.04/26.04 與 Debian 12/13（`amd64` / `arm64`）。
   - 支援自訂 1–16 台裝置清單，每台裝置擁有獨立 `UUID` 與 `short_id`，可秒級單獨暫停/恢復或輪換金鑰。
   - 跨平台（macOS + Linux）免 Root 管理隧道 `client/wg-dualstack-proxy.py`：透過匿名記憶體管道 `/dev/fd/<n>` 傳遞 WireGuard 設定（不落盤暫存私鑰），自動 IPv6 優先、3.5 秒 SSH Banner 逾時無縫回退 IPv4。
2. **選配模組 1：Tailscale 內網專屬 Web 控制台（Bento v2）** — `dashboard/` + `scripts/enable-tailscale-dashboard.sh`
   - 僅監聽 `127.0.0.1:8787`（記憶體上限鎖死 `64M`），經由 `tailscale serve` 提供內網 HTTPS，`nftables` 嚴格收斂 `tailscale0` **僅放行 TCP `443`**（強制關閉 Tailscale SSH 與 Funnel）。
   - 內建每 30 秒回程多電信商 ICMP Ping 與封包遺失率監控（60 分鐘環形緩衝、互動式 SVG 折線圖與遺失長條，可透過 `SVP_PING_TARGETS_JSON` 自訂目標）、即時 RTT 顯示、雙色上下行配額條與可折疊系統/尾網/稽核抽屜。
   - 後端強驗證 `Tailscale-User-Login` 信箱白名單（支援 `manifest.json` 與 `SVP_ALLOWED_TS_LOGINS` / `SVP_ALLOWED_TS_HOST` 環境變數覆寫）+ `X-Svp-Action: 1` CSRF 標頭 + 同源 `Origin`，零外部 CDN，內建深淺色主題與 **`EN / 繁中`** 一鍵切換。
3. **選配模組 2：macOS 原生選單列監控 App（`VPSMonitor` v2）** — `macos-menubar/`
   - SwiftUI 原生選單列常駐工具（macOS 14+），採 4 分頁緊湊 Bento 介面（`Overview` / `Routes` / `Traffic` / `Security`），支援 SwiftUI `Charts` 回程延遲與封包遺失曲線、Tailnet 拓撲徽章（`443 Only` / `Auto-Update`）、月流量官方帳單校準、安全巡檢通知與一鍵暫停/恢復裝置。
   - 支援**雙通道自動容錯移轉**：於 `profile.json` 設定 `dashboardURL`（或 `SVP_DASHBOARD_URL`）後優先走私有 Tailscale Serve HTTPS，不可達時自動無縫退回 `WireGuard + SSH` 帶外救援通道。
4. **AI Agent 託管守則** — [AGENTS.zh-TW.md](AGENTS.zh-TW.md)（[English](AGENTS.md)）
   - 可直接交給 Antigravity、Claude Code、Gemini CLI 或 Codex，在嚴格安全邊界內完成引導部署、日常巡檢、受控升級與故障排除。

---

## 5 分鐘快速開始

### 前置需求
- 一台全新或乾淨的 Linux VPS（Ubuntu 22.04/24.04/26.04 或 Debian 12/13，具備初始 root SSH 連線）。
- 本機管理電腦（macOS 或 Linux）已安裝 `python3`（3.9+）、`ssh` 與 `sing-box`（macOS 可執行 `brew install sing-box`）。

### 步驟 1：複製並填寫部署設定檔
```bash
cp config/deploy.env.example config/deploy.env
# 編輯 config/deploy.env，填入你的 VPS_IPV4（與選填 VPS_IPV6）及裝置清單
# 注意：config/deploy.env 已列入 .gitignore，切勿提交真實 IP 或金鑰至 Git！
```

### 步驟 2：先執行本機離線預檢（不連網、不更動任何系統檔案）
```bash
./scripts/bootstrap.sh --dry-run
```

### 步驟 3：執行兩階段防鎖死部署
```bash
./scripts/bootstrap.sh
```
部署完成後，所有敏感金鑰與用戶端交付檔均以 `0700`/`0600` 權限保存在本機 `~/.ssh/svp-<PROFILE_NAME>/`（倉庫目錄保持絕對潔淨）：
- 管理員 SSH：`ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp`
- 雙通道健康巡檢：`./scripts/check-health.sh --profile <PROFILE_NAME> --full`
- 離線用戶端交付頁：`~/.ssh/svp-<PROFILE_NAME>/delivery/index.html`（內含 VLESS 連結、QR Code、Loon 片段與 `sing-box` 用戶端 JSON）

### 步驟 4（選配）：啟用視覺化控制台
- **Tailscale 內網 Web 控制台**（詳見 [docs/zh-TW/04-tailscale-and-menubar.md](docs/zh-TW/04-tailscale-and-menubar.md)）：
  ```bash
  ./scripts/enable-tailscale-dashboard.sh \
    --profile <PROFILE_NAME> \
    --ts-host my-vps.tailnet-xxxx.ts.net \
    --allow-email you@example.com
  ```
- **macOS 原生選單列 App（`VPSMonitor.app`）**：
  ```bash
  cd macos-menubar && ./scripts/build_and_run.sh --install
  ```

---

## 完整文件導覽

| 繁體中文文件 | English Guide | 內容說明 |
|---|---|---|
| [AGENTS.zh-TW.md](AGENTS.zh-TW.md) | [AGENTS.md](AGENTS.md) | 交給 AI Agent 自動部署、日常 A/B 巡檢、月度更新與排障的操作守則 |
| [01 · 架構設計與安全威脅模型](docs/zh-TW/01-architecture-and-security.md) | [01 · Architecture & Security](docs/01-architecture-and-security.md) | 威脅模型、封閉回落機制、`nftables` UID 隔離與雙層防竄改基線詳解 |
| [02 · 純手工分步部署指南](docs/zh-TW/02-step-by-step-manual-deploy.md) | [02 · Manual Step-by-Step Deploy](docs/02-step-by-step-manual-deploy.md) | 不使用一鍵腳本時的純手工分步部署指令全流程（含防鎖死驗證） |
| [03 · 用戶端接入與防洩漏指南](docs/zh-TW/03-client-setup-loon-singbox.md) | [03 · Client Setup (Loon & sing-box)](docs/03-client-setup-loon-singbox.md) | iOS/macOS Loon、Android/Windows/Linux `sing-box` 匯入與 DNS/WebRTC 防洩漏 |
| [04 · 選配視覺化控制台部署](docs/zh-TW/04-tailscale-and-menubar.md) | [04 · Tailscale Web & macOS MenuBar](docs/04-tailscale-and-menubar.md) | Tailscale 內網 HTTPS 控制台（含 Loon 內建 Tailscale 節點）與 `VPSMonitor` 安裝 |
| [05 · 日常維運、受控更新與應急救援](docs/zh-TW/05-operations-and-recovery.md) | [05 · Operations & Recovery](docs/05-operations-and-recovery.md) | 月度受控升級、原生 BBR+FQ 核驗、單裝置暫停/金鑰輪換與 VNC 應急救援 |

---

## 倉庫全量自檢

修改模板或腳本後，隨時可在本機執行全量驗證（包含 Shell 語法檢查、Python 單元測試、離線 `--dry-run`、Swift 選單列測試與嚴格簽章驗證、以及零外洩掃描）：

```bash
./scripts/verify-repo.sh
```

## License

[MIT](LICENSE)

---

## 關於作者 & 交流回饋

如果 **GhostBox** 對你有幫助，歡迎在右上角點一顆 **Star ⭐** 支持一下！也歡迎在 X（Twitter）追蹤我，日常分享自建網路架構、AI 工作流與獨立開發實踐：

[![Follow on X](https://img.shields.io/badge/X%20(Twitter)-@tai1win10c-000000?style=for-the-badge&logo=x&logoColor=white)](https://x.com/tai1win10c)
[![GitHub](https://img.shields.io/badge/GitHub-Tai1win10c-181717?style=for-the-badge&logo=github&logoColor=white)](https://github.com/Tai1win10c)

### 配套推薦專案
- **[loon-ai-rules](https://github.com/Tai1win10c/loon-ai-rules)**：面向固定出口分流的 Loon 遠端規則集（涵蓋 AI Suite、Meta、Apple 精細代理/直連分流），搭配 GhostBox 使用體驗最佳。
