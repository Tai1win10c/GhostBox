#!/usr/bin/env python3
"""Exercise svp-panel and svp-users in isolated temp directories without touching any system state."""
from contextlib import redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
import runpy
import tempfile
import unittest

SERVER_DIR = Path(__file__).resolve().parents[1]
PANEL_PATH = SERVER_DIR / 'svp-panel'
USERS_PATH = SERVER_DIR / 'svp-users'


def make_manifest(devices, dual_stack=True):
    return {
        'node_name': 'Test Node',
        'dual_stack': dual_stack,
        'public_iface': 'eth0',
        'wg_iface': 'wg0',
        'wg_server_ip': '10.88.27.1',
        'wg_panel_ip': '10.88.27.8/32',
        'wg_admin_ip': '10.88.27.9/32',
        'public_port': 51443,
        'local_tls_port': 63967,
        'meter_port': 40215,
        'devices': [{'id': d, 'label': d.upper()} for d in devices],
        'dashboard': {'enabled': False, 'port': 8787, 'allowed_ts_host': '', 'allowed_ts_logins': []},
    }


def make_sing_box_cfg(devices, dual_stack=True):
    inbounds = []
    addrs = ['203.0.113.10', '2001:db8::10'] if dual_stack else ['203.0.113.10']
    for idx, addr in enumerate(addrs):
        inbounds.append({
            'type': 'vless',
            'tag': f'vless-{idx}',
            'listen': addr,
            'listen_port': 51443,
            'users': [{'name': d, 'uuid': f'00000000-0000-4000-8000-{idx:02d}{i:010d}', 'flow': 'xtls-rprx-vision'} for i, d in enumerate(devices)],
            'tls': {
                'enabled': True,
                'server_name': 'internal.invalid.arpa',
                'reality': {
                    'enabled': True,
                    'handshake': {'server': '127.0.0.1', 'server_port': 63967},
                    'private_key': 'dummy-private-key',
                    'short_id': [f'{i+1:016x}' for i in range(len(devices))],
                },
            },
        })
    return {'log': {'disabled': True}, 'inbounds': inbounds, 'outbounds': [{'type': 'direct', 'tag': 'direct'}]}


class PanelIsolatedTests(unittest.TestCase):
    def _run_roster_test(self, devices, dual_stack):
        p = runpy.run_path(str(PANEL_PATH))['main'].__globals__
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            manifest_file = tmp / 'manifest.json'
            manifest_file.write_text(json.dumps(make_manifest(devices, dual_stack=dual_stack)), encoding='utf-8')
            p['MANIFEST_PATH'] = manifest_file
            p['STATE_PATH'] = tmp / 'paused.nft'
            p['LOCK_PATH'] = tmp / 'panel.lock'
            p['snapshot'] = lambda blocked, manifest=None: dict(verified=True, paused=sorted(blocked))
            calls = []
            p['call'] = lambda *args, **kwargs: calls.append(args) or 'active'
            p['change'](set(), devices)
            p['active_users_match'] = lambda blocked, manifest: True

            # Exercise pause & resume across the roster
            for dev in devices:
                os.environ['SSH_ORIGINAL_COMMAND'] = f'pause {dev}'
                with redirect_stdout(StringIO()):
                    p['main']()
                self.assertIn('# ' + dev, p['STATE_PATH'].read_text(encoding='utf-8').splitlines())
                self.assertEqual(
                    calls,
                    [('systemctl', 'restart', 'svp-reality.service'), ('systemctl', 'is-active', 'svp-reality.service')],
                )
                calls.clear()

                os.environ['SSH_ORIGINAL_COMMAND'] = f'resume {dev}'
                with redirect_stdout(StringIO()):
                    p['main']()
                self.assertNotIn('# ' + dev, p['STATE_PATH'].read_text(encoding='utf-8').splitlines())
                calls.clear()

            # Reject invalid & injection commands with exit code 64
            for invalid in (
                'pause admin',
                'resume all',
                'status; id',
                'shutdown',
                f'pause {devices[0]}\n',
                'pause unknown',
                'resume root',
                'status && cat /etc/shadow',
            ):
                os.environ['SSH_ORIGINAL_COMMAND'] = invalid
                with self.assertRaises(SystemExit) as ctx:
                    p['main']()
                self.assertEqual(ctx.exception.code, 64)
            self.assertEqual(calls, [])

            # Refuse state mutation when baseline integrity is unverified (exit 65)
            p['snapshot'] = lambda blocked, manifest=None: dict(verified=False, paused=sorted(blocked))
            os.environ['SSH_ORIGINAL_COMMAND'] = f'pause {devices[0]}'
            with self.assertRaises(SystemExit) as ctx:
                p['main']()
            self.assertEqual(ctx.exception.code, 65)
            self.assertEqual(calls, [])

    def test_four_device_dual_stack_roster(self):
        self._run_roster_test(('mac', 'iphone', 'work', 'android'), dual_stack=True)

    def test_two_device_ipv4_only_roster(self):
        self._run_roster_test(('laptop', 'phone-1'), dual_stack=False)

    def test_rollback_when_active_users_mismatch(self):
        devices = ('mac', 'iphone')
        p = runpy.run_path(str(PANEL_PATH))['main'].__globals__
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            manifest_file = tmp / 'manifest.json'
            manifest_file.write_text(json.dumps(make_manifest(devices, dual_stack=False)), encoding='utf-8')
            p['MANIFEST_PATH'] = manifest_file
            p['STATE_PATH'] = tmp / 'paused.nft'
            p['LOCK_PATH'] = tmp / 'panel.lock'
            p['snapshot'] = lambda blocked, manifest=None: dict(verified=True, paused=sorted(blocked))
            calls = []
            p['call'] = lambda *args, **kwargs: calls.append(args) or 'active'
            p['change'](set(), devices)
            p['active_users_match'] = lambda blocked, manifest: False

            os.environ['SSH_ORIGINAL_COMMAND'] = 'pause mac'
            with self.assertRaises(ValueError):
                p['main']()
            # Pause file must be rolled back to empty
            self.assertEqual(p['STATE_PATH'].read_text(encoding='utf-8'), '')
            self.assertEqual(calls[-1], ('systemctl', 'restart', 'svp-reality.service'))

    def test_svp_users_filters_paused_devices_for_single_and_dual_stack(self):
        users_mod = runpy.run_path(str(USERS_PATH))
        for dual_stack, expected_inbounds in ((True, 2), (False, 1)):
            devices = ('mac', 'iphone', 'tablet')
            cfg = make_sing_box_cfg(devices, dual_stack=dual_stack)
            filtered = users_mod['build_active_config'](
                cfg, devices, blocked={'iphone'}, expected_inbounds=expected_inbounds
            )
            self.assertEqual(len(filtered['inbounds']), expected_inbounds)
            for inbound in filtered['inbounds']:
                self.assertEqual([u['name'] for u in inbound['users']], ['mac', 'tablet'])
                self.assertEqual(len(inbound['tls']['reality']['short_id']), 2)


if __name__ == '__main__':
    unittest.main()
