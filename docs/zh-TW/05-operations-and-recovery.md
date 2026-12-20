# 05 · 日常維運、受控更新與應急救援手冊

> [English](../05-operations-and-recovery.md) | **繁體中文**

---

## 1. 日常維護節奏（自動安全修補 vs. 受控核心升級）

| 層級 | 元件 | 更新機制 | 監控方式 |
|---|---|---|---|
| **系統自動安全更新** | Linux 核心、OpenSSH、WireGuard、`nftables`、Nginx/OpenSSL、Python | Ubuntu/Debian `unattended-upgrades` 每日自動套用 `-security` 安全源 | `svp-watch` 每分鐘核對 `apt-daily-upgrade`，逾 48 小時未執行即報 `stale` |
| **受控代理核心升級** | `/usr/local/libexec/svp-sing-box` | 刻意禁止背景盲目自動升級；透過 `update-sing-box.sh` 安全升級 | 二進位檔 SHA-256 納入 `/etc/svp-watch.json` 防竄改基線 |

### 例行操作指令
1. **唯讀雙通道巡檢**：
   ```bash
   ./scripts/check-health.sh --profile <PROFILE_NAME> --full
   ```
2. **出現 `reboot=True`（核心更新待重開機）**：
   於空閒時段透過服務商控制台或管理員 SSH 平滑重開機，重啟後重跑 `check-health.sh --full` 確認全部服務自啟且 `verified=True`。
3. **月度 `sing-box` 受控升級**：
   先檢視上游 [sing-box Releases](https://github.com/SagerNet/sing-box/releases) 變更日誌，再執行：
   ```bash
   ./scripts/update-sing-box.sh --profile <PROFILE_NAME> --version 1.14.10
   ```
   腳本會自動完成：**上游 SHA-256 校驗 → 離線 `check` 設定 → 備份舊檔 → 原子替換重啟 → 驗證 `svp-meter` 相容 → 刷新基線**，任一步驟失敗即自動還原。

---

## 2. 原生 `TCP BBR + FQ` 核驗與還原

GhostBox 僅於 `/etc/sysctl.d/99-svp-bbr.conf` 與 `/etc/modules-load.d/svp-bbr.conf` 以 Linux 原生方式持久啟用 `bbr` + `fq`，不改動任何 TCP/UDP 緩衝區。

### 實機核驗
```bash
ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp '
  sysctl net.ipv4.tcp_available_congestion_control net.ipv4.tcp_congestion_control net.core.default_qdisc
  tc -s qdisc show dev "$(ip -4 route show default | awk "/default/{print \$5; exit}")"
'
```

### 還原為系統預設（`cubic + fq_codel`）
```bash
rm -f /etc/sysctl.d/99-svp-bbr.conf /etc/modules-load.d/svp-bbr.conf
sysctl -w net.ipv4.tcp_congestion_control=cubic
sysctl -w net.core.default_qdisc=fq_codel
```

---

## 3. 裝置遺失、暫停與金鑰輪換

1. **暫時暫停 / 恢復**（立即生效，不更換 UUID）：
   ```bash
   ssh -nT -F ~/.ssh/svp-<PROFILE_NAME>/panel/config svp "pause <device_id>"
   ssh -nT -F ~/.ssh/svp-<PROFILE_NAME>/panel/config svp "resume <device_id>"
   ```
2. **裝置遺失或節點連結疑似外洩**（立即作廢舊 UUID 與 `short_id`）：
   ```bash
   ./scripts/rotate-device-keys.sh --profile <PROFILE_NAME> --device <device_id>
   ```
   - **若管理電腦本身遺失**：請立刻透過 VPS 服務商 Web VNC 控制台登入，移除 `/etc/wireguard/wg0.conf` 內的舊 Peer，撤銷 `/root/.ssh/authorized_keys` 與 `/etc/ssh/svp-panel.keys`，並重新簽發管理金鑰。

---

## 4. 故障排除與 VNC 應急救援

### 強制指定 IPv4 / IPv6 或實體網卡排錯
`wg-dualstack-proxy.py` 預設 `SVP_FAMILY=auto`（IPv6 優先，3.5 秒未收到 Banner 自動回退 IPv4）。排錯時可用環境變數覆寫：
```bash
SVP_FAMILY=4 ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp 'uptime'
SVP_FAMILY=6 ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp 'uptime'
SVP_INTERFACE=en0 ssh -F ~/.ssh/svp-<PROFILE_NAME>/config svp 'uptime'
```

### 兩條 WireGuard 通道皆無法連線（VNC 救援）
透過 VPS 服務商官網的 **Web VNC / 序列主控台** 登入 `root`：
1. 檢查服務與防火牆狀態：
   ```bash
   systemctl status wg-quick@wg0 nftables ssh --no-pager
   wg show
   nft list ruleset
   ```
2. 若確需暫時開放公網 `22` 埠急救（修好後務必立即執行 `nft -f /etc/nftables.conf` 還原隱身）：
   ```bash
   nft insert rule inet svp input iifname "<PUBLIC_IFACE>" tcp dport 22 ct state new accept
   ```
3. 修復並核對所有差異後，再執行 `/usr/local/sbin/svp-watch --refresh-baseline`。
