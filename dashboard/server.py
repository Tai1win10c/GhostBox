#!/usr/bin/env python3
"""Lightweight loopback-only ops & proxy dashboard (exposed solely via Tailscale Serve)."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, parse_qs
import json
import os
import re
import subprocess
import threading
import time

HOST = "127.0.0.1"
PORT = int(os.environ.get("SVP_DASHBOARD_PORT", "8787"))
BASE_DIR = Path(__file__).resolve().parent
INDEX_HTML = BASE_DIR / "index.html"
MANIFEST_PATH = Path(os.environ.get("SVP_MANIFEST", "/etc/svp/manifest.json"))
PANEL_BIN = os.environ.get("SVP_PANEL_BIN", "/usr/local/sbin/svp-panel")
VALID_ACTIONS = ("pause", "resume")
DEVICE_ID_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,23}$")

_cache_lock = threading.Lock()
_action_lock = threading.Lock()
_cache_data = None
_cache_ts = 0.0
CACHE_TTL = 2.5


def load_manifest():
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
    logins = frozenset(
        str(x).strip().lower() for x in (dash.get("allowed_ts_logins") or []) if str(x).strip()
    )
    return {
        "node_name": str(data.get("node_name") or "GhostBox"),
        "public_iface": str(data.get("public_iface") or "eth0"),
        "devices": devices,
        "device_ids": tuple(d["id"] for d in devices),
        "allowed_ts_host": str(dash.get("allowed_ts_host") or "").strip().lower(),
        "allowed_ts_logins": logins,
    }


def run_cmd(cmd, timeout=6, extra_env=None):
    env = os.environ.copy()
    env["PATH"] = "/usr/sbin:/usr/bin:/sbin:/bin"
    env["LC_ALL"] = "C"
    if extra_env:
        env.update(extra_env)
    return subprocess.check_output(cmd, env=env, text=True, timeout=timeout, stderr=subprocess.DEVNULL)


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


def read_tailscale(fallback_host="vps-node"):
    try:
        raw = json.loads(run_cmd(["tailscale", "status", "--json"], timeout=4))
        self_node = raw.get("Self") or {}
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
            return _cache_data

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
        "panel": panel_raw,
        "system": read_system_meta(m["node_name"]),
        "vnstat": read_vnstat(m["public_iface"]),
        "tailscale": read_tailscale(m["node_name"]),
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
            "panel": panel_raw,
            "system": read_system_meta(m["node_name"]),
            "vnstat": read_vnstat(m["public_iface"]),
            "tailscale": read_tailscale(m["node_name"]),
        }
        with _cache_lock:
            _cache_data = payload
            _cache_ts = time.monotonic()
        return payload


class DashboardHandler(BaseHTTPRequestHandler):
    server_version = "SVPDashboard/1.0"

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
        server.server_close()


if __name__ == "__main__":
    main()
