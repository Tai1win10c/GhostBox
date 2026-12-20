#!/usr/bin/env python3
"""Unit tests for client/wg-dualstack-proxy.py and client/generate-delivery.py."""
import json
import os
from pathlib import Path
import runpy
import stat
import tempfile
import unittest

CLIENT_DIR = Path(__file__).resolve().parent
WG_PROXY = runpy.run_path(str(CLIENT_DIR / "wg-dualstack-proxy.py"))
DELIVERY = runpy.run_path(str(CLIENT_DIR / "generate-delivery.py"))


class ClientToolsTests(unittest.TestCase):
    def test_select_candidates_modes(self):
        select_candidates = WG_PROXY["select_candidates"]
        # Force IPv4
        self.assertEqual(select_candidates("203.0.113.10", "2001:db8::10", "en0", family="4"), ["203.0.113.10"])
        # Force IPv6
        self.assertEqual(select_candidates("203.0.113.10", "2001:db8::10", "en0", family="6"), ["2001:db8::10"])
        with self.assertRaises(ValueError):
            select_candidates("203.0.113.10", None, "en0", family="6")
        # Auto without IPv6 falls back to IPv4 only
        self.assertEqual(select_candidates("203.0.113.10", None, "en0", family="auto"), ["203.0.113.10"])

    def test_detect_nic_env_override(self):
        prev = os.environ.get("SVP_INTERFACE")
        try:
            os.environ["SVP_INTERFACE"] = "en9"
            self.assertEqual(WG_PROXY["detect_nic"](), "en9")
            os.environ["SVP_INTERFACE"] = "eth0"
            self.assertEqual(WG_PROXY["detect_nic"]("linux"), "eth0")
        finally:
            if prev is None:
                os.environ.pop("SVP_INTERFACE", None)
            else:
                os.environ["SVP_INTERFACE"] = prev

    def test_generate_delivery_dual_stack_and_permissions(self):
        deployment = {
            "node_title": "US-West",
            "vps_ipv4": "203.0.113.10",
            "vps_ipv6": "2001:db8::10",
            "vless_port": 51443,
            "reality_sni": "internal.invalid.arpa",
            "reality_public_key": "dummyPubKey1234567890",
            "devices": [
                {"id": "mac", "label": "Primary Mac", "uuid": "11111111-1111-4111-8111-111111111111", "short_id": "0102030405060708"},
                {"id": "android", "label": "Android Phone", "uuid": "22222222-2222-4222-8222-222222222222", "short_id": "1112131415161718"},
            ],
        }
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp) / "delivery"
            DELIVERY["generate_all"](deployment, out_dir, qr_tool=None)
            self.assertEqual(stat.S_IMODE(out_dir.stat().st_mode), 0o700)
            index_file = out_dir / "index.html"
            self.assertTrue(index_file.is_file())
            self.assertEqual(stat.S_IMODE(index_file.stat().st_mode), 0o600)

            mac_dir = out_dir / "mac"
            uris = (mac_dir / "vless-uris.txt").read_text(encoding="utf-8").splitlines()
            self.assertEqual(len(uris), 2)
            self.assertIn("@203.0.113.10:51443?", uris[0])
            self.assertIn("@[2001:db8::10]:51443?", uris[1])

            sb_json = json.loads((mac_dir / "sing-box-client.json").read_text(encoding="utf-8"))
            tags = [o["tag"] for o in sb_json["outbounds"]]
            self.assertIn("proxy-v4-mac", tags)
            self.assertIn("proxy-v6-mac", tags)

            loon = (mac_dir / "loon-snippet.conf").read_text(encoding="utf-8")
            self.assertIn("US-West-mac-IPv4 = VLESS", loon)
            self.assertIn("US-West-mac-IPv6 = VLESS", loon)
            self.assertIn("flow=xtls-rprx-vision", loon)

    def test_generate_delivery_ipv4_only(self):
        deployment = {
            "node_title": "SingleStack",
            "vps_ipv4": "203.0.113.10",
            "vps_ipv6": "",
            "vless_port": 51443,
            "reality_sni": "internal.invalid.arpa",
            "reality_public_key": "dummyPubKey1234567890",
            "devices": [
                {"id": "mac", "label": "Mac", "uuid": "11111111-1111-4111-8111-111111111111", "short_id": "0102030405060708"},
            ],
        }
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp) / "delivery"
            DELIVERY["generate_all"](deployment, out_dir, qr_tool=None)
            uris = (out_dir / "mac" / "vless-uris.txt").read_text(encoding="utf-8").splitlines()
            self.assertEqual(len(uris), 1)
            sb_json = json.loads((out_dir / "mac" / "sing-box-client.json").read_text(encoding="utf-8"))
            tags = [o["tag"] for o in sb_json["outbounds"]]
            self.assertIn("proxy-v4-mac", tags)
            self.assertNotIn("proxy-v6-mac", tags)


if __name__ == "__main__":
    unittest.main()
