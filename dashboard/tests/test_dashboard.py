#!/usr/bin/env python3
"""Security and API integration tests for dashboard/server.py using an ephemeral localhost server."""
import http.client
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import tempfile
import threading
import unittest

DASHBOARD_DIR = Path(__file__).resolve().parents[1]
SERVER_PATH = DASHBOARD_DIR / "server.py"


class DashboardSecurityTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        tmp_path = Path(self.tmp.name)

        self.manifest_file = tmp_path / "manifest.json"
        self.manifest_file.write_text(
            json.dumps({
                "node_name": "Example-Node",
                "public_iface": "ens3",
                "devices": [
                    {"id": "mac", "label": "Primary Mac"},
                    {"id": "work", "label": "Work Laptop"},
                ],
                "dashboard": {
                    "enabled": True,
                    "port": 8787,
                    "allowed_ts_host": "my-vps.tailnet-example.ts.net",
                    "allowed_ts_logins": ["you@example.com"],
                },
            }),
            encoding="utf-8",
        )

        self.state_file = tmp_path / "mock_state.json"
        self.state_file.write_text(json.dumps({"verified": True, "paused": []}), encoding="utf-8")

        self.mock_panel = tmp_path / "mock-panel"
        self.mock_panel.write_text(
            f"""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
sf = Path({str(self.state_file)!r})
st = json.loads(sf.read_text(encoding='utf-8'))
cmd = os.environ.get('SSH_ORIGINAL_COMMAND', '')
if cmd.startswith(('pause ', 'resume ')):
    if not st['verified']:
        raise SystemExit(65)
    verb, dev = cmd.split(' ', 1)
    paused = set(st['paused'])
    (paused.add if verb == 'pause' else paused.discard)(dev)
    st['paused'] = sorted(paused)
    sf.write_text(json.dumps(st), encoding='utf-8')
print(json.dumps({{
    'now': 1700000000,
    'uptime': 3600,
    'cpu': 5.0,
    'memory': 2000000000,
    'used': 400000000,
    'space': 20000000000,
    'occupied': 3000000000,
    'rx': 1000,
    'tx': 2000,
    'verified': st['verified'],
    'services': {{'svp-reality.service': True}},
    'clients': [
        {{'id': 'mac', 'label': 'Primary Mac', 'paused': 'mac' in st['paused'], 'online': True, 'upload': 10, 'download': 20}},
        {{'id': 'work', 'label': 'Work Laptop', 'paused': 'work' in st['paused'], 'online': False, 'upload': 0, 'download': 0}},
    ],
    'audit': {{'saved': 1700000000, 'since': 1699990000, 'checks': {{'ssh': 'ok'}}, 'counts': {{'login': 0}}, 'events': []}},
}}))
""",
            encoding="utf-8",
        )
        os.chmod(self.mock_panel, 0o700)

        self.mod = runpy.run_path(str(SERVER_PATH))
        ns = self.mod["DashboardHandler"].do_GET.__globals__
        ns["MANIFEST_PATH"] = self.manifest_file
        ns["PANEL_BIN"] = str(self.mock_panel)
        ns["read_vnstat"] = lambda public_iface="eth0": {"interface": public_iface, "total": {"rx": 1, "tx": 2}}
        ns["read_tailscale"] = lambda fallback_host="vps": {"state": "Running", "hostname": "my-vps", "ips": ["100.64.0.10"], "online": True, "peers": []}
        ns["read_extra_services"] = lambda: {"tailscaled.service": True, "svp-dashboard.service": True}

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), self.mod["DashboardHandler"])
        self.port = self.httpd.server_port
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join(timeout=2)
        self.tmp.cleanup()

    def _req(self, method, path, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            conn.request(method, path, headers=headers or {})
            resp = conn.getresponse()
            body = resp.read().decode("utf-8")
            return resp.status, body
        finally:
            conn.close()

    def test_health_open_and_identity_gate(self):
        code, body = self._req("GET", "/api/health")
        self.assertEqual(code, 200)
        self.assertTrue(json.loads(body)["ok"])

        code, _ = self._req("GET", "/api/status")
        self.assertEqual(code, 403)

        code, _ = self._req("GET", "/api/status", headers={"Tailscale-User-Login": "intruder@example.com"})
        self.assertEqual(code, 403)

        code, body = self._req("GET", "/api/status?fresh=1", headers={"Tailscale-User-Login": "YOU@example.com"})
        self.assertEqual(code, 200)
        data = json.loads(body)
        self.assertEqual([c["id"] for c in data["panel"]["clients"]], ["mac", "work"])
        self.assertEqual(data["system"]["node_name"], "Example-Node")

    def test_csrf_origin_and_verified_conflict_guards(self):
        auth = {"Tailscale-User-Login": "you@example.com"}

        # Missing X-Svp-Action -> 403
        code, _ = self._req("POST", "/api/device/work/pause", headers=auth)
        self.assertEqual(code, 403)

        # Cross-site Origin -> 403
        code, _ = self._req(
            "POST",
            "/api/device/work/pause",
            headers={**auth, "X-Svp-Action": "1", "Origin": "https://evil.example"},
        )
        self.assertEqual(code, 403)

        # Unknown device -> 404
        code, _ = self._req(
            "POST",
            "/api/device/unknown/pause",
            headers={**auth, "X-Svp-Action": "1", "Origin": "https://my-vps.tailnet-example.ts.net"},
        )
        self.assertEqual(code, 404)

        # Authorized valid pause -> 200
        code, body = self._req(
            "POST",
            "/api/device/work/pause",
            headers={**auth, "X-Svp-Action": "1", "Origin": "https://my-vps.tailnet-example.ts.net"},
        )
        self.assertEqual(code, 200)
        work = next(c for c in json.loads(body)["panel"]["clients"] if c["id"] == "work")
        self.assertTrue(work["paused"])

        # Unverified baseline -> 409 Conflict
        self.state_file.write_text(json.dumps({"verified": False, "paused": ["work"]}), encoding="utf-8")
        code, _ = self._req(
            "POST",
            "/api/device/work/resume",
            headers={**auth, "X-Svp-Action": "1", "Origin": "https://my-vps.tailnet-example.ts.net"},
        )
        self.assertEqual(code, 409)


if __name__ == "__main__":
    unittest.main()
