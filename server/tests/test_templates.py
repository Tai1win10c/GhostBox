#!/usr/bin/env python3
"""Template rendering validation and generic secret/PII leakage checks."""
import ipaddress
import json
from pathlib import Path
import re
import unittest

REPO_ROOT = Path(__file__).resolve().parents[2]
TEMPLATES_DIR = REPO_ROOT / 'server' / 'templates'

# Public DNS ping probe targets (Cloudflare, Alibaba, CT/CU/CM)
ALLOWED_IPV4 = frozenset({
    '1.1.1.1',
    '223.5.5.5',
    '202.96.209.133',
    '202.96.128.86',
    '221.12.1.227',
    '211.136.112.50',
})
ALLOWED_EMAIL_DOMAINS = frozenset({'example.com', 'users.noreply.github.com'})

SECRET_PATTERNS = (
    re.compile(r'BEGIN [A-Z0-9 ]*PRIVATE KEY'),
    re.compile(r'\b(?:gho|ghp|ghu|ghs)_[A-Za-z0-9]{20,}\b'),
    re.compile(r'\bgithub_pat_[A-Za-z0-9_]{20,}\b'),
    re.compile(r'\bAKIA[0-9A-Z]{16}\b'),
    re.compile(r'/Users/(?!\[)[A-Za-z0-9._-]+/'),
    re.compile(r'\b[A-Za-z0-9._-]+@[^\s"\']+\.local\b', re.IGNORECASE),
)
EMAIL_RE = re.compile(r'\b[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+\.[A-Za-z]{2,})\b')
IPV4_RE = re.compile(r'\b(?:\d{1,3}\.){3}\d{1,3}\b')


def is_safe_repo_ipv4(ip_str):
    if ip_str in ALLOWED_IPV4:
        return True
    try:
        addr = ipaddress.IPv4Address(ip_str)
    except ValueError:
        return True
    return (
        addr.is_private
        or addr.is_loopback
        or addr.is_link_local
        or addr.is_multicast
        or addr.is_reserved
        or addr.is_unspecified
        or addr in ipaddress.IPv4Network('100.64.0.0/10')
        or addr in ipaddress.IPv4Network('192.0.2.0/24')
        or addr in ipaddress.IPv4Network('198.18.0.0/15')
        or addr in ipaddress.IPv4Network('198.51.100.0/24')
        or addr in ipaddress.IPv4Network('203.0.113.0/24')
        or addr in ipaddress.IPv4Network('192.88.99.0/24')
        or ip_str == '255.255.255.255'
    )


class TemplateAndSanitizationTests(unittest.TestCase):
    def test_required_server_templates_exist_and_render_cleanly(self):
        replacements = {
            '@PUBLIC_IFACE@': 'ens3',
            '@WG_IFACE@': 'wg0',
            '@WG_PORT@': '52100',
            '@PUBLIC_PORT@': '52443',
            '@LOCAL_TLS_PORT@': '63967',
            '@METER_PORT@': '40215',
            '@WG_PANEL_HOST@': '10.88.27.8',
            '@WG_ADMIN_HOST@': '10.88.27.9',
            '@WG_SERVER_HOST@': '10.88.27.1',
            '@TLS_UID@': '998',
            '@PROXY_UID@': '999',
            '@TRANSITIONAL_SSH_RULE@': '',
            '@TAILSCALE_RULES@': '',
            '@INBOUNDS_JSON@': '[]',
            '@METER_SECRET@': '0' * 64,
        }
        for name in (
            'nftables.conf.tpl',
            'svp-tcp.nft.tpl',
            'nginx-local-tls.conf.tpl',
            'sing-box-server.json.tpl',
            'sshd-svp.conf.tpl',
            'svp-meter.service',
            'svp-watch.service',
        ):
            text = (TEMPLATES_DIR / name).read_text(encoding='utf-8')
            for k, v in replacements.items():
                text = text.replace(k, v)
            leftover = re.findall(r'@[A-Z0-9_]+@', text)
            self.assertEqual(leftover, [], f'Unreplaced placeholders in {name}: {leftover}')
            if name.endswith('.json.tpl'):
                parsed = json.loads(text)
                self.assertEqual(parsed['services'][0]['type'], 'api')
                self.assertEqual(parsed['services'][0]['listen'], '127.0.0.1')

        ts_rules = (
            '        iifname "tailscale0" tcp dport 443 counter accept\n'
            '        udp dport 41641 counter accept\n'
        )
        nft_ts = (TEMPLATES_DIR / 'nftables.conf.tpl').read_text(encoding='utf-8')
        for k, v in {**replacements, '@TAILSCALE_RULES@': ts_rules}.items():
            nft_ts = nft_ts.replace(k, v)
        self.assertEqual(re.findall(r'@[A-Z0-9_]+@', nft_ts), [])
        self.assertIn('iifname "tailscale0" tcp dport 443 counter accept', nft_ts)
        self.assertNotIn('iifname "tailscale0" accept', nft_ts)

    def test_zero_secrets_or_personal_ips_in_repository(self):
        skip_dirs = {'.git', '.build', 'dist', '__pycache__'}
        hits = []
        for path in REPO_ROOT.rglob('*'):
            if any(part in skip_dirs for part in path.parts) or not path.is_file():
                continue
            try:
                content = path.read_text(encoding='utf-8')
            except UnicodeDecodeError:
                continue
            rel = str(path.relative_to(REPO_ROOT))
            for rx in SECRET_PATTERNS:
                m = rx.search(content)
                if m:
                    hits.append((rel, 'secret_or_local_path', m.group(0)))
            for m in EMAIL_RE.finditer(content):
                domain = m.group(1).lower()
                if domain.endswith(('.svg', '.png', '.jpg', '.jpeg', '.webp', '.gif')):
                    continue
                if domain not in ALLOWED_EMAIL_DOMAINS:
                    hits.append((rel, 'non_example_email', m.group(0)))
            for m in IPV4_RE.finditer(content):
                if not is_safe_repo_ipv4(m.group(0)):
                    hits.append((rel, 'non_rfc_public_ipv4', m.group(0)))
        self.assertEqual(hits, [], f'Unexpected sensitive data found: {hits}')


if __name__ == '__main__':
    unittest.main()
