#!/usr/bin/env bash
# End-to-end local verification suite for GhostBox repository.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

echo "=== 1/6 Shell Syntax Checks (bash -n) ==="
for f in scripts/*.sh macos-menubar/scripts/*.sh; do
  bash -n "$f"
  echo "  OK  $f"
done

echo ""
echo "=== 2/6 Python Bytecode Compilation Checks ==="
python3 -B -m py_compile \
  server/svp-users \
  server/svp-meter \
  server/svp-panel \
  server/svp-watch \
  client/wg-dualstack-proxy.py \
  client/generate-delivery.py \
  dashboard/server.py
echo "  OK  All Python scripts compiled cleanly"

echo ""
echo "=== 3/6 Python Unit Tests (server + client + dashboard) ==="
python3 -B -m unittest discover -s server/tests -v
python3 -B -m unittest client/test_client.py -v
python3 -B -m unittest dashboard/tests/test_dashboard.py -v

echo ""
echo "=== 4/6 Bootstrap Offline Dry-Run (IPv4 + Dual-Stack) ==="
./scripts/bootstrap.sh --dry-run --config config/deploy.env.example
TMP_DUAL="$(mktemp)"
trap 'rm -f "$TMP_DUAL"' EXIT
sed 's/^VPS_IPV6=""/VPS_IPV6="2001:db8::10"/' config/deploy.env.example > "$TMP_DUAL"
./scripts/bootstrap.sh --dry-run --config "$TMP_DUAL"

echo ""
echo "=== 5/6 macOS MenuBar App (VPSMonitor) Tests & Build ==="
if [ "$(uname -s)" = "Darwin" ] && command -v swift >/dev/null 2>&1; then
  ./macos-menubar/scripts/check.sh
  ./macos-menubar/scripts/build_and_run.sh --build-only
  codesign --verify --strict macos-menubar/dist/VPSMonitor.app
  echo "  OK  VPSMonitor tests, layout check, build, and strict codesign verified"
else
  echo "  SKIP macOS Swift build (non-Darwin host)"
fi

echo ""
echo "=== 6/6 Generic Secret / Non-RFC IP / Local-Path Sanitization Scan ==="
python3 - <<'PY'
import ipaddress
from pathlib import Path
import re
import sys

root = Path(".").resolve()
skip = {".git", ".build", "dist", "__pycache__"}
# Public DNS ping probe targets (Cloudflare, Alibaba, CT/CU/CM)
allowed_ipv4 = {
    "1.1.1.1",
    "223.5.5.5",
    "202.96.209.133",
    "202.96.128.86",
    "221.12.1.227",
    "211.136.112.50",
}
allowed_email_domains = {"example.com", "users.noreply.github.com"}
secret_rxs = [
    re.compile(r"BEGIN [A-Z0-9 ]*PRIVATE KEY"),
    re.compile(r"\b(?:gho|ghp|ghu|ghs)_[A-Za-z0-9]{20,}\b"),
    re.compile(r"\bgithub_pat_[A-Za-z0-9_]{20,}\b"),
    re.compile(r"\bAKIA[0-9A-Z]{16}\b"),
    re.compile(r"/Users/(?!\[)[A-Za-z0-9._-]+/"),
    re.compile(r"\b[A-Za-z0-9._-]+@[^\s\"']+\.local\b", re.IGNORECASE),
]
email_rx = re.compile(r"\b[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+\.[A-Za-z]{2,})\b")
ipv4_rx = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")

def safe_ip(s):
    if s in allowed_ipv4:
        return True
    try:
        a = ipaddress.IPv4Address(s)
    except ValueError:
        return True
    return (
        a.is_private or a.is_loopback or a.is_link_local or a.is_multicast
        or a.is_reserved or a.is_unspecified
        or a in ipaddress.IPv4Network("100.64.0.0/10")
        or a in ipaddress.IPv4Network("192.0.2.0/24")
        or a in ipaddress.IPv4Network("198.18.0.0/15")
        or a in ipaddress.IPv4Network("198.51.100.0/24")
        or a in ipaddress.IPv4Network("203.0.113.0/24")
        or a in ipaddress.IPv4Network("192.88.99.0/24")
        or s == "255.255.255.255"
    )

hits = []
for p in root.rglob("*"):
    if any(part in skip for part in p.parts) or not p.is_file():
        continue
    try:
        txt = p.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        continue
    rel = str(p.relative_to(root))
    for rx in secret_rxs:
        m = rx.search(txt)
        if m:
            hits.append((rel, m.group(0)))
    for m in email_rx.finditer(txt):
        domain = m.group(1).lower()
        if domain.endswith((".svg", ".png", ".jpg", ".jpeg", ".webp", ".gif")):
            continue
        if domain not in allowed_email_domains:
            hits.append((rel, m.group(0)))
    for m in ipv4_rx.finditer(txt):
        if not safe_ip(m.group(0)):
            hits.append((rel, m.group(0)))

if hits:
    print("FAIL: Sensitive patterns detected:", hits, file=sys.stderr)
    sys.exit(1)
print("  OK  Zero private keys, tokens, personal emails, local paths, or non-RFC public IPs found")
PY

echo ""
echo "ALL REPOSITORY VERIFICATION CHECKS PASSED."
