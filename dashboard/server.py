#!/usr/bin/env python3
"""Lightweight loopback-only ops & proxy dashboard (exposed solely via Tailscale Serve)."""
from collections import deque
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, parse_qs
import json
import os
import re
import shutil
import subprocess
import threading
import time

HOST = "127.0.0.1"
PORT = int(os.environ.get("SVP_DASHBOARD_PORT") or os.environ.get("LAX_DASHBOARD_PORT") or "8787")
BASE_DIR = Path(__file__).resolve().parent
INDEX_HTML = BASE_DIR / "index.html"
MANIFEST_PATH = Path(os.environ.get("SVP_MANIFEST", "/etc/svp/manifest.json"))
PANEL_BIN = os.environ.get("SVP_PANEL_BIN", "/usr/local/sbin/svp-panel")
PING_BIN = shutil.which("ping") or "/usr/bin/ping"
VALID_ACTIONS = ("pause", "resume")
DEVICE_ID_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,23}$")

PING_INTERVAL_SEC = 30
PING_MAX_POINTS = 120  # 60 minutes @ 30s
PING_STATE_FILE = Path(os.environ.get("SVP_PING_STATE_FILE", "/tmp/svp-ping-history.json"))
DEFAULT_PING_TARGETS = (
    {
        "id": "sh_ct",
        "name": "Shanghai Telecom",
        "name_zh": "上海電信",
        "short": "SH-CT",
        "short_zh": "滬電信",
        "group": "CN",
        "ip": "202.96.209.133",
        "color": "#38bdf8",
    },
    {
        "id": "gd_ct",
        "name": "Guangdong Telecom",
        "name_zh": "廣東電信",
        "short": "GD-CT",
        "short_zh": "粵電信",
        "group": "CN",
        "ip": "202.96.128.86",
        "color": "#818cf8",
    },
    {
        "id": "zj_cu",
        "name": "East China Unicom",
        "name_zh": "華東聯通",
        "short": "EC-CU",
        "short_zh": "華東聯通",
        "group": "CN",
        "ip": "221.12.1.227",
        "color": "#f59e0b",
    },
    {
        "id": "sh_cm",
        "name": "Shanghai Mobile",
        "name_zh": "上海移動",
        "short": "SH-CM",
        "short_zh": "滬移動",
        "group": "CN",
        "ip": "211.136.112.50",
        "color": "#10b981",
    },
    {
        "id": "cf_global",
        "name": "Global Cloudflare",
        "name_zh": "國際出口 CF",
        "short": "CF-Global",
        "short_zh": "國際 CF",
        "group": "GLOBAL",
        "ip": "1.1.1.1",
        "color": "#c084fc",
    },
)

_LOSS_RE = re.compile(r"(\d+)\s+packets transmitted,\s+(\d+)\s+received.*?([0-9.]+)%\s+packet loss")
_RTT_RE = re.compile(r"rtt min/avg/max/mdev = ([0-9.]+)/([0-9.]+)/([0-9.]+)/([0-9.]+)")

_cache_lock = threading.Lock()
_action_lock = threading.Lock()
_cache_data = None
_cache_ts = 0.0
CACHE_TTL = 2.5

_prefs_lock = threading.Lock()
_prefs_cache = {"ssh_enabled": None, "auto_update": None}
_prefs_ts = 0.0
PREFS_TTL = 30.0


def _parse_csv_set(raw):
    return frozenset(x.strip().lower() for x in (raw or "").split(",") if x.strip())


def _resolve_ping_targets(manifest_targets=None):
    raw_env = os.environ.get("SVP_PING_TARGETS_JSON", "").strip()
    candidates = None
    if raw_env:
        try:
            parsed = json.loads(raw_env)
            if isinstance(parsed, list) and parsed:
                candidates = parsed
        except Exception:
            pass
    if candidates is None and isinstance(manifest_targets, list) and manifest_targets:
        candidates = manifest_targets
    if not candidates:
        return DEFAULT_PING_TARGETS
    cleaned = []
    for item in candidates:
        if not isinstance(item, dict):
            continue
        tid = str(item.get("id") or "").strip()
        ip = str(item.get("ip") or "").strip()
        if not tid or not ip:
            continue
        name = str(item.get("name") or tid)
        cleaned.append({
            "id": tid,
            "name": name,
            "name_zh": str(item.get("name_zh") or name),
            "short": str(item.get("short") or name),
            "short_zh": str(item.get("short_zh") or item.get("name_zh") or name),
            "group": str(item.get("group") or "GLOBAL").upper(),
            "ip": ip,
            "color": str(item.get("color") or "#38bdf8"),
        })
    return tuple(cleaned) if cleaned else DEFAULT_PING_TARGETS


def load_manifest():
    data = {}
    if MANIFEST_PATH.is_file():
        data = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    devices = []
    for item in data.get("devices") or []:
        if isinstance(item, dict):
            dev_id = str(item.get("id", ""))
            label = str(item.get("label") or dev_id)
        else:
            dev_id = str(item)
            label = dev_id
        if DEVICE_ID_RE.fullmatch(dev_id):
            devices.append({"id": dev_id, "label": label})
    dash = data.get("dashboard") or {}

    env_host = (os.environ.get("SVP_ALLOWED_TS_HOST") or os.environ.get("LAX_ALLOWED_TS_HOST") or "").strip().lower()
    allowed_host = env_host or str(dash.get("allowed_ts_host") or "").strip().lower()

    manifest_logins = frozenset(
        str(x).strip().lower() for x in (dash.get("allowed_ts_logins") or []) if str(x).strip()
    )
    env_logins = _parse_csv_set(
        os.environ.get("SVP_ALLOWED_TS_LOGINS") or os.environ.get("LAX_ALLOWED_TS_LOGINS") or ""
    )
    allowed_logins = env_logins | manifest_logins

    env_quota = os.environ.get("SVP_QUOTA_GB", "").strip()
    try:
        quota_gb = int(env_quota) if env_quota else int(data.get("quota_gb") or dash.get("quota_gb") or 1000)
    except ValueError:
        quota_gb = 1000
    quota_gb = max(1, quota_gb)

    return {
        "node_name": str(data.get("node_name") or "GhostBox"),
        "public_iface": str(data.get("public_iface") or "eth0"),
        "quota_gb": quota_gb,
        "quota_bytes": quota_gb * (1024 ** 3),
        "devices": devices,
        "device_ids": tuple(d["id"] for d in devices),
        "allowed_ts_host": allowed_host,
        "allowed_ts_logins": allowed_logins,
        "ping_targets": _resolve_ping_targets(dash.get("ping_targets")),
    }


def run_cmd(cmd, timeout=6, extra_env=None):
    env = os.environ.copy()
    env["PATH"] = "/usr/sbin:/usr/bin:/sbin:/bin"
    env["LC_ALL"] = "C"
    if extra_env:
        env.update(extra_env)
    return subprocess.check_output(cmd, env=env, text=True, timeout=timeout, stderr=subprocess.DEVNULL)


class PingMonitor:
    """Background ICMP latency & packet-loss monitor with 60-minute ring buffer."""

    def __init__(self, targets=None, autostart=True):
        self._lock = threading.Lock()
        self._targets = tuple(targets) if targets else _resolve_ping_targets()
        self._history = {t["id"]: deque(maxlen=PING_MAX_POINTS) for t in self._targets}
        self._updated_at = 0
        self._rounds = 0
        self._stop = threading.Event()
        self._load_state()
        self._thread = None
        if autostart:
            self.start()

    def start(self):
        if self._thread is not None and self._thread.is_alive():
            return
        self._thread = threading.Thread(target=self._loop, name="ping-monitor", daemon=True)
        self._thread.start()

    def stop(self):
        self._stop.set()

    def _load_state(self):
        try:
            if not PING_STATE_FILE.is_file():
                return
            data = json.loads(PING_STATE_FILE.read_text(encoding="utf-8"))
            cutoff = int(time.time()) - 7200
            with self._lock:
                self._updated_at = int(data.get("updated_at") or 0)
                hist = data.get("history") or {}
                for t in self._targets:
                    tid = t["id"]
                    rows = hist.get(tid) or []
                    dq = self._history[tid]
                    for pt in rows[-PING_MAX_POINTS:]:
                        if isinstance(pt, dict) and int(pt.get("ts") or 0) >= cutoff:
                            dq.append({
                                "ts": int(pt["ts"]),
                                "ms": pt.get("ms"),
                                "jitter": pt.get("jitter"),
                                "loss": float(pt.get("loss", 100.0)),
                                "sent": int(pt.get("sent", 4)),
                                "recv": int(pt.get("recv", 0)),
                            })
        except Exception:
            pass

    def _save_state(self):
        try:
            with self._lock:
                payload = {
                    "updated_at": self._updated_at,
                    "history": {tid: list(dq) for tid, dq in self._history.items()},
                }
            tmp = PING_STATE_FILE.with_suffix(".tmp")
            tmp.write_text(json.dumps(payload, separators=(",", ":")), encoding="utf-8")
            os.chmod(tmp, 0o600)
            tmp.replace(PING_STATE_FILE)
        except Exception:
            pass

    @staticmethod
    def _probe_one(target):
        ip = target["ip"]
        sent, recv, loss = 4, 0, 100.0
        ms, jitter = None, None
        try:
            res = subprocess.run(
                [PING_BIN, "-n", "-q", "-c", "4", "-i", "0.2", "-W", "1", ip],
                capture_output=True,
                text=True,
                timeout=6,
                env={"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LC_ALL": "C"},
            )
            out = res.stdout or ""
            m_loss = _LOSS_RE.search(out)
            if m_loss:
                sent = int(m_loss.group(1))
                recv = int(m_loss.group(2))
                loss = round(float(m_loss.group(3)), 1)
            m_rtt = _RTT_RE.search(out)
            if m_rtt and recv > 0:
                ms = round(float(m_rtt.group(2)), 1)
                jitter = round(float(m_rtt.group(4)), 1)
        except Exception:
            pass
        return target["id"], {"ms": ms, "jitter": jitter, "loss": loss, "sent": sent, "recv": recv}

    def _run_round(self):
        ts = int(time.time())
        results = {}
        with ThreadPoolExecutor(max_workers=max(1, len(self._targets))) as pool:
            for tid, item in pool.map(self._probe_one, self._targets):
                results[tid] = item
        with self._lock:
            for tid, item in results.items():
                if tid in self._history:
                    self._history[tid].append({"ts": ts, **item})
            self._updated_at = ts
            self._rounds += 1
            should_save = (self._rounds == 1) or (self._rounds % 3 == 0)
        if should_save:
            self._save_state()

    def _loop(self):
        while not self._stop.is_set():
            started = time.monotonic()
            try:
                self._run_round()
            except Exception:
                pass
            elapsed = time.monotonic() - started
            wait = max(1.0, PING_INTERVAL_SEC - elapsed)
            self._stop.wait(wait)

    def get_summary(self):
        with self._lock:
            updated_at = self._updated_at
            targets_out = []
            for t in self._targets:
                pts = list(self._history.get(t["id"], ()))
                last = pts[-1] if pts else None
                valid_ms = [p["ms"] for p in pts if p["ms"] is not None]
                total_sent = sum(p.get("sent", 4) for p in pts)
                total_recv = sum(p.get("recv", 0) for p in pts)
                loss_1h = round((1.0 - (total_recv / total_sent)) * 100.0, 2) if total_sent > 0 else 0.0
                avg_ms = round(sum(valid_ms) / len(valid_ms), 1) if valid_ms else None
                max_ms = round(max(valid_ms), 1) if valid_ms else None
                targets_out.append({
                    "id": t["id"],
                    "name": t["name"],
                    "name_zh": t.get("name_zh", t["name"]),
                    "short": t.get("short", t["name"]),
                    "short_zh": t.get("short_zh", t.get("name_zh", t["name"])),
                    "group": t["group"],
                    "ip": t["ip"],
                    "color": t["color"],
                    "last_ms": last["ms"] if last else None,
                    "last_jitter": last["jitter"] if last else None,
                    "last_loss": last["loss"] if last else None,
                    "avg_ms": avg_ms,
                    "max_ms": max_ms,
                    "loss_1h": loss_1h,
                    "points": [
                        {"ts": p["ts"], "ms": p["ms"], "jitter": p["jitter"], "loss": p["loss"]}
                        for p in pts
                    ],
                })
        return {
            "interval_sec": PING_INTERVAL_SEC,
            "window_min": int((PING_MAX_POINTS * PING_INTERVAL_SEC) / 60),
            "updated_at": updated_at,
            "targets": targets_out,
        }


ping_monitor = PingMonitor(autostart=os.environ.get("SVP_PING_AUTOSTART", "1") != "0")


def read_system_meta(node_name=""):
    load1 = load5 = load15 = 0.0
    try:
        parts = Path("/proc/loadavg").read_text(encoding="utf-8").split()
        load1, load5, load15 = float(parts[0]), float(parts[1]), float(parts[2])
    except Exception:
        pass

    meminfo = {}
    try:
        for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
            if ":" in line:
                k, v = line.split(":", 1)
                tok = v.strip().split()
                if tok and tok[0].isdigit():
                    meminfo[k] = int(tok[0]) * 1024
    except Exception:
        pass

    swap_total = meminfo.get("SwapTotal", 0)
    swap_free = meminfo.get("SwapFree", 0)

    os_name = "Linux"
    try:
        for line in Path("/etc/os-release").read_text(encoding="utf-8").splitlines():
            if line.startswith("PRETTY_NAME="):
                os_name = line.split("=", 1)[1].strip().strip('"')
                break
    except Exception:
        pass

    u = os.uname()
    return {
        "node_name": node_name or u.nodename,
        "hostname": u.nodename,
        "kernel": u.release,
        "arch": u.machine,
        "os": os_name,
        "load": [round(load1, 2), round(load5, 2), round(load15, 2)],
        "swap_total": swap_total,
        "swap_used": max(0, swap_total - swap_free),
        "cpu_cores": os.cpu_count() or 1,
    }


def read_vnstat(public_iface="eth0"):
    try:
        raw = json.loads(run_cmd(["vnstat", "--json"], timeout=4))
        ifaces = raw.get("interfaces") or []
        iface = next((i for i in ifaces if i.get("name") == public_iface), ifaces[0] if ifaces else None)
        if not iface:
            return {}
        t = iface.get("traffic", {})

        def fmt_rows(rows, mode, limit):
            out = []
            for r in (rows or [])[-limit:]:
                d = r.get("date", {})
                tm = r.get("time", {})
                if mode == "fiveminute":
                    label = f"{tm.get('hour', 0):02d}:{tm.get('minute', 0):02d}"
                elif mode == "hour":
                    label = f"{d.get('month', 0):02d}-{d.get('day', 0):02d} {tm.get('hour', 0):02d}:00"
                elif mode == "day":
                    label = f"{d.get('month', 0):02d}-{d.get('day', 0):02d}"
                else:
                    label = f"{d.get('year', 0)}-{d.get('month', 0):02d}"
                out.append({
                    "label": label,
                    "ts": r.get("timestamp", 0),
                    "rx": int(r.get("rx", 0)),
                    "tx": int(r.get("tx", 0)),
                })
            return out

        return {
            "interface": iface.get("name", public_iface),
            "total": t.get("total", {"rx": 0, "tx": 0}),
            "fiveminute": fmt_rows(t.get("fiveminute"), "fiveminute", 24),
            "hour": fmt_rows(t.get("hour"), "hour", 24),
            "day": fmt_rows(t.get("day"), "day", 30),
            "month": fmt_rows(t.get("month"), "month", 12),
        }
    except Exception as e:
        return {"error": str(e)}


def read_tailscale_prefs():
    global _prefs_cache, _prefs_ts
    now = time.monotonic()
    with _prefs_lock:
        if _prefs_cache["ssh_enabled"] is not None and (now - _prefs_ts) < PREFS_TTL:
            return dict(_prefs_cache)
    try:
        prefs = json.loads(run_cmd(["tailscale", "debug", "prefs"], timeout=4))
        result = {
            "ssh_enabled": bool(prefs.get("RunSSH")),
            "auto_update": bool((prefs.get("AutoUpdate") or {}).get("Apply")),
        }
        with _prefs_lock:
            _prefs_cache = result
            _prefs_ts = time.monotonic()
        return dict(result)
    except Exception:
        return dict(_prefs_cache)


def read_tailscale(fallback_host="vps-node"):
    try:
        raw = json.loads(run_cmd(["tailscale", "status", "--json"], timeout=4))
        self_node = raw.get("Self") or {}
        prefs = read_tailscale_prefs()
        peers = []
        for p in (raw.get("Peer") or {}).values():
            cur_addr = p.get("CurAddr") or ""
            relay = p.get("Relay") or ""
            conn_type = "direct" if cur_addr else ("relay" if relay else "idle")
            peers.append({
                "hostname": p.get("HostName") or "",
                "dns_name": (p.get("DNSName") or "").rstrip("."),
                "os": p.get("OS") or "",
                "ips": p.get("TailscaleIPs") or [],
                "online": bool(p.get("Online")),
                "active": bool(p.get("Active")),
                "conn_type": conn_type,
                "relay": relay,
                "rx": int(p.get("RxBytes") or 0),
                "tx": int(p.get("TxBytes") or 0),
                "last_seen": p.get("LastSeen") or "",
                "last_handshake": p.get("LastHandshake") or "",
            })
        peers.sort(key=lambda x: (not x["online"], x["hostname"]))
        return {
            "state": raw.get("BackendState") or "Unknown",
            "hostname": self_node.get("HostName") or fallback_host,
            "dns_name": (self_node.get("DNSName") or "").rstrip("."),
            "ips": self_node.get("TailscaleIPs") or [],
            "online": bool(self_node.get("Online")),
            "key_expiry": self_node.get("KeyExpiry"),
            "ssh_enabled": prefs.get("ssh_enabled"),
            "auto_update": prefs.get("auto_update"),
            "peers": peers,
        }
    except Exception as e:
        return {"state": "Error", "error": str(e), "peers": []}


def read_extra_services():
    names = ("tailscaled.service", "svp-dashboard.service")
    out = {}
    for s in names:
        try:
            res = subprocess.run(["systemctl", "is-active", s], text=True, capture_output=True, timeout=3)
            out[s] = res.stdout.strip() == "active"
        except Exception:
            out[s] = False
    return out


def collect_snapshot(force=False, manifest=None):
    global _cache_data, _cache_ts
    m = manifest if manifest is not None else load_manifest()
    now = time.monotonic()
    with _cache_lock:
        if not force and _cache_data is not None and (now - _cache_ts) < CACHE_TTL:
            return dict(_cache_data, ping=ping_monitor.get_summary())

    panel_raw = json.loads(
        run_cmd([PANEL_BIN], timeout=8, extra_env={"SSH_ORIGINAL_COMMAND": "status"})
    )
    extra_svc = read_extra_services()
    services = dict(panel_raw.get("services") or {})
    services.update(extra_svc)
    panel_raw["services"] = services

    payload = {
        "ok": True,
        "fetched_at": int(time.time()),
        "quota_gb": m["quota_gb"],
        "quota_bytes": m["quota_bytes"],
        "panel": panel_raw,
        "system": read_system_meta(m["node_name"]),
        "vnstat": read_vnstat(m["public_iface"]),
        "tailscale": read_tailscale(m["node_name"]),
        "ping": ping_monitor.get_summary(),
    }

    with _cache_lock:
        _cache_data = payload
        _cache_ts = time.monotonic()
    return payload


def execute_device_action(device, action, manifest=None):
    global _cache_data, _cache_ts
    m = manifest if manifest is not None else load_manifest()
    if device not in m["device_ids"] or action not in VALID_ACTIONS:
        raise ValueError("invalid device or action")
    with _action_lock:
        out = run_cmd(
            [PANEL_BIN],
            timeout=15,
            extra_env={"SSH_ORIGINAL_COMMAND": f"{action} {device}"},
        )
        panel_raw = json.loads(out)
        extra_svc = read_extra_services()
        services = dict(panel_raw.get("services") or {})
        services.update(extra_svc)
        panel_raw["services"] = services
        payload = {
            "ok": True,
            "action": action,
            "device": device,
            "fetched_at": int(time.time()),
            "quota_gb": m["quota_gb"],
            "quota_bytes": m["quota_bytes"],
            "panel": panel_raw,
            "system": read_system_meta(m["node_name"]),
            "vnstat": read_vnstat(m["public_iface"]),
            "tailscale": read_tailscale(m["node_name"]),
            "ping": ping_monitor.get_summary(),
        }
        with _cache_lock:
            _cache_data = payload
            _cache_ts = time.monotonic()
        return payload


class DashboardHandler(BaseHTTPRequestHandler):
    server_version = "SVPDashboard/2.0"

    def log_message(self, fmt, *args):
        # Quiet normal access logs to avoid disk churn and keep zero access history
        pass

    def _send_bytes(self, code, data, content_type):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.end_headers()
        self.wfile.write(data)

    def _send_json(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self._send_bytes(code, body, "application/json; charset=utf-8")

    def _tailscale_user(self):
        return {
            "login": self.headers.get("Tailscale-User-Login", "").strip(),
            "name": self.headers.get("Tailscale-User-Name", "").strip(),
        }

    def _is_authorized_user(self, manifest):
        allowed = manifest["allowed_ts_logins"]
        if not allowed:
            return False
        login = self.headers.get("Tailscale-User-Login", "").strip().lower()
        return login in allowed

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path == "/api/health":
            self._send_json(200, {"ok": True, "ts": int(time.time())})
            return

        try:
            manifest = load_manifest()
        except Exception as e:
            self._send_json(500, {"ok": False, "error": f"manifest load failed: {e}"})
            return

        if not self._is_authorized_user(manifest):
            self._send_json(403, {"ok": False, "error": "unauthorized tailscale identity"})
            return

        if parsed.path in ("/", "/index.html"):
            try:
                html_bytes = INDEX_HTML.read_bytes()
            except OSError as e:
                self._send_json(500, {"ok": False, "error": f"index missing: {e}"})
                return
            self._send_bytes(200, html_bytes, "text/html; charset=utf-8")
            return

        if parsed.path == "/api/status":
            qs = parse_qs(parsed.query)
            force = qs.get("fresh", ["0"])[0] == "1"
            try:
                data = collect_snapshot(force=force, manifest=manifest)
                resp = dict(data, viewer=self._tailscale_user())
                self._send_json(200, resp)
            except Exception as e:
                self._send_json(500, {"ok": False, "error": str(e)})
            return

        self._send_json(404, {"ok": False, "error": "not found"})

    def do_POST(self):
        parsed = urlparse(self.path)
        try:
            manifest = load_manifest()
        except Exception as e:
            self._send_json(500, {"ok": False, "error": f"manifest load failed: {e}"})
            return

        if not self._is_authorized_user(manifest):
            self._send_json(403, {"ok": False, "error": "unauthorized tailscale identity"})
            return

        m = re.fullmatch(r"/api/device/([a-z0-9][a-z0-9_-]{0,23})/(pause|resume)", parsed.path)
        if not m or m.group(1) not in manifest["device_ids"]:
            self._send_json(404, {"ok": False, "error": "unknown endpoint"})
            return

        # CSRF & same-origin defense
        if self.headers.get("X-Svp-Action") != "1":
            self._send_json(403, {"ok": False, "error": "missing X-Svp-Action header"})
            return

        sec_fetch = self.headers.get("Sec-Fetch-Site", "")
        if sec_fetch and sec_fetch not in ("same-origin", "none"):
            self._send_json(403, {"ok": False, "error": "cross-site request blocked"})
            return

        origin = self.headers.get("Origin", "").strip().lower()
        allowed_origins = {
            f"http://127.0.0.1:{self.server.server_port}",
            f"http://localhost:{self.server.server_port}",
        }
        if manifest["allowed_ts_host"]:
            allowed_origins.add(f"https://{manifest['allowed_ts_host']}")
        if origin and origin not in allowed_origins:
            self._send_json(403, {"ok": False, "error": "origin not allowed"})
            return

        device, action = m.group(1), m.group(2)
        try:
            data = execute_device_action(device, action, manifest=manifest)
            resp = dict(data, viewer=self._tailscale_user())
            self._send_json(200, resp)
        except subprocess.CalledProcessError as e:
            if e.returncode == 65:
                self._send_json(
                    409,
                    {"ok": False, "error": "Baseline integrity check failed (verified=false); device state change rejected"},
                )
            else:
                self._send_json(500, {"ok": False, "error": f"svp-panel exited with code {e.returncode}"})
        except Exception as e:
            self._send_json(500, {"ok": False, "error": str(e)})


def main():
    server = ThreadingHTTPServer((HOST, PORT), DashboardHandler)
    server.daemon_threads = True
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        ping_monitor.stop()
        server.server_close()


if __name__ == "__main__":
    main()
