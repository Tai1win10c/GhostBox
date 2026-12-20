#!/usr/bin/env python3
"""Unit tests for svp-watch accounting, alerts, cross-distro kernel, and microcode checks."""
import copy
import datetime as dt
import runpy
import tempfile
import unittest
from pathlib import Path

WATCH_PATH = Path(__file__).resolve().parents[1] / 'svp-watch'
watch = runpy.run_path(str(WATCH_PATH))
advance = watch['advance']

DEVICES = ('mac', 'iphone', 'work', 'android')
CHECKS = {
    'ssh': 'ok',
    'peers': 'ok',
    'exposure': 'ok',
    'config': 'ok',
    'updates': 'ok',
    'kernel': 'ok',
    'backup': 'unknown',
    'microcode': 'ok',
}
COUNTERS = {'eth0': [100, 200], 'mac': [30, 50], 'iphone': [20, 25]}
START = int(dt.datetime(2026, 12, 15, 23, 59, tzinfo=dt.timezone.utc).timestamp())


def sample(old, when, counters=COUNTERS, *, boot='boot-a', checks=CHECKS, failures=0, iface='eth0'):
    return advance(
        copy.deepcopy(old),
        when,
        boot,
        copy.deepcopy(counters),
        copy.deepcopy(checks),
        failures,
        device_ids=DEVICES,
        iface_key=iface,
    )


class AccountingTests(unittest.TestCase):
    def test_accumulates_deltas_and_survives_reboot(self):
        initial = sample({}, START)
        second = sample(
            initial,
            START + 30,
            {'eth0': [200, 400], 'mac': [70, 110], 'iphone': [30, 45]},
        )
        for device, expected in {
            'eth0': [100, 200],
            'mac': [40, 60],
            'iphone': [10, 20],
        }.items():
            for direction in range(2):
                self.assertEqual(
                    second['totals'][device][direction] - initial['totals'][device][direction],
                    expected[direction],
                )

        after_reboot = sample(
            second,
            START + 90,
            {'eth0': [10, 20], 'mac': [3, 5], 'iphone': [2, 4]},
            boot='boot-b',
        )
        for device, expected in {
            'eth0': [10, 20],
            'mac': [3, 5],
            'iphone': [2, 4],
        }.items():
            for direction in range(2):
                self.assertEqual(
                    after_reboot['totals'][device][direction] - second['totals'][device][direction],
                    expected[direction],
                )

    def test_independent_counter_reset_does_not_subtract_usage(self):
        first = sample({}, START)
        before = sample(
            first,
            START + 20,
            {'eth0': [300, 500], 'mac': [100, 200], 'iphone': [50, 60]},
        )
        after = sample(
            before,
            START + 40,
            {'eth0': [400, 650], 'mac': [4, 6], 'iphone': [60, 70]},
        )
        self.assertEqual([after['totals']['mac'][i] - before['totals']['mac'][i] for i in range(2)], [4, 6])
        self.assertEqual([after['totals']['eth0'][i] - before['totals']['eth0'][i] for i in range(2)], [100, 150])

    def test_non_eth0_interface_supported(self):
        first = sample({}, START, {'ens3': [500, 600], 'reality': [100, 200]}, iface='ens3')
        second = sample(first, START + 60, {'ens3': [900, 1000], 'reality': [300, 400]}, iface='ens3')
        self.assertEqual(second['days']['2026-12-16'], [400, 400])
        self.assertEqual(second['counts']['traffic'], 0)

    def test_utc_date_rollover(self):
        before = sample({}, START)
        later = sample(
            before,
            START + 120,
            {'eth0': [150, 275], 'mac': [35, 55], 'iphone': [22, 29]},
        )
        self.assertEqual(later['days']['2026-12-16'], [50, 75])


class AlertAndHardwareTests(unittest.TestCase):
    def test_rate_limit_occupancy_does_not_change_acl(self):
        normalize = watch['static_tcp_rules']
        empty = 'set limit_v4 {\n\tsize 4096\n}'
        busy = empty.replace('4096', '4096\t# count 101')
        self.assertEqual(normalize(busy), empty)
        self.assertNotEqual(normalize(busy.replace('4096', '128')), empty)

    def test_device_traffic_explains_interface_growth(self):
        old = sample({}, START)
        counters = {**COUNTERS, 'eth0': [110_000_100, 200], 'work': [0, 110_000_000]}
        later = sample(old, START + 60, counters)
        self.assertEqual(later['counts']['traffic'], 0)
        self.assertEqual(later['totals']['work'], counters['work'])

    def test_new_bad_configuration_is_deduplicated_and_expires(self):
        first = sample({}, START)
        changed_checks = {**CHECKS, 'config': 'change'}
        changed = sample(first, START + 60, checks=changed_checks)
        repeated = sample(changed, START + 120, checks=changed_checks)
        self.assertEqual(changed['counts']['config'], 1)
        self.assertEqual(repeated['counts']['config'], 1)
        expired = sample(repeated, START + 86461, checks=changed_checks)
        self.assertEqual(expired['counts']['config'], 0)

    def test_ssh_failures_accumulate_and_expire(self):
        first = sample({}, START)
        failed = sample(first, START + 60, failures=3)
        later = sample(failed, START + 120, failures=2)
        self.assertEqual(later['counts']['login'], 5)
        expired = sample(later, START + 86461)
        self.assertEqual(expired['counts']['login'], 2)

    def test_high_five_minute_traffic_is_reported(self):
        first = sample({}, START)
        later = sample(
            first,
            START + 240,
            {'eth0': [1_100_000_100, 1_100_000_200], 'mac': [500_000_030, 500_000_050], 'iphone': [20, 25]},
        )
        self.assertGreaterEqual(later['counts']['traffic'], 1)

    def test_traffic_without_device_usage_is_reported(self):
        first = sample({}, START)
        later = sample(
            first,
            START + 240,
            {'eth0': [60_000_100, 60_000_200], 'mac': [100_030, 100_050], 'iphone': [100_020, 100_025]},
        )
        self.assertGreaterEqual(later['counts']['traffic'], 1)

    def test_long_sampling_gap_is_not_a_five_minute_alarm(self):
        first = sample({}, START)
        later = sample(
            first,
            START + 3600,
            {'eth0': [2_500_000_100, 2_500_000_200], 'mac': [100_030, 100_050], 'iphone': [100_020, 100_025]},
        )
        self.assertEqual(later['counts']['traffic'], 0)

    def test_microcode_cross_cpu(self):
        microcode = watch['microcode']
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            self.assertEqual(microcode(p), 'unknown')
            (p / 'spectre_v2').write_text('Mitigation: Enhanced / Automatic IBRS\n', encoding='utf-8')
            self.assertEqual(microcode(p), 'ok')
            (p / 'spec_rstack_overflow').write_text('Vulnerable: Safe RET, no microcode\n', encoding='utf-8')
            self.assertEqual(microcode(p), 'pending')


if __name__ == '__main__':
    unittest.main()
