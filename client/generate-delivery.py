#!/usr/bin/env python3
"""Generate restricted local client profiles (VLESS URIs, sing-box JSON, Loon snippet, QR HTML)."""
import argparse
import html
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from urllib.parse import quote


def write_private(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)


def format_vless_uri(uuid, host, port, sni, public_key, short_id, tag):
    host_fmt = f"[{host}]" if ":" in host else host
    params = (
        f"encryption=none&flow=xtls-rprx-vision&security=reality"
        f"&sni={quote(sni, safe='')}&fp=chrome"
        f"&pbk={quote(public_key, safe='')}&sid={quote(short_id, safe='')}&type=tcp"
    )
    return f"vless://{uuid}@{host_fmt}:{port}?{params}#{quote(tag, safe='')}"


def build_sing_box_client_json(device, ipv4, ipv6, port, sni, public_key):
    outbounds = []
    selector_tags = []

    def vless_outbound(tag, server):
        return {
            "type": "vless",
            "tag": tag,
            "server": server,
            "server_port": int(port),
            "uuid": device["uuid"],
            "flow": "xtls-rprx-vision",
            "tls": {
                "enabled": True,
                "server_name": sni,
                "utls": {"enabled": True, "fingerprint": "chrome"},
                "reality": {
                    "enabled": True,
                    "public_key": public_key,
                    "short_id": device["short_id"],
                },
            },
        }

    v4_tag = f"proxy-v4-{device['id']}"
    outbounds.append(vless_outbound(v4_tag, ipv4))
    selector_tags.append(v4_tag)

    if ipv6:
        v6_tag = f"proxy-v6-{device['id']}"
        outbounds.append(vless_outbound(v6_tag, ipv6))
        selector_tags.append(v6_tag)

    outbounds.insert(
        0,
        {
            "type": "selector",
            "tag": "proxy",
            "outbounds": selector_tags,
            "default": v4_tag,
        },
    )
    outbounds.append({"type": "direct", "tag": "direct"})
    outbounds.append({"type": "block", "tag": "block"})

    return {
        "log": {"level": "warn"},
        "dns": {
            "servers": [
                {"tag": "remote", "address": "https://1.1.1.1/dns-query", "detour": "proxy"},
                {"tag": "local", "address": "223.5.5.5", "detour": "direct"},
            ],
            "rules": [{"clash_mode": "direct", "server": "local"}],
            "strategy": "ipv4_only",
        },
        "inbounds": [
            {
                "type": "tun",
                "tag": "tun-in",
                "address": ["172.19.0.1/30"],
                "auto_route": True,
                "strict_route": True,
                "stack": "mixed",
            }
        ],
        "outbounds": outbounds,
        "route": {
            "rules": [
                {"protocol": "dns", "action": "hijack-dns"},
                {"ip_is_private": True, "outbound": "direct"},
                {"network": "udp", "port": [443, 3478, 19302], "outbound": "block"},
            ],
            "final": "proxy",
            "auto_detect_interface": True,
        },
    }


def build_loon_snippet(node_title, device, ipv4, ipv6, port, sni, public_key):
    prefix = f"{node_title}-{device['id']}".replace(",", "-").replace("=", "-")
    lines = [
        f"# Loon Proxy & Routing Snippet · Device: {device['label']} ({device['id']})",
        "# Import offline on your own device only. NEVER upload to online converters or third-party sites!",
        "",
        "[Proxy]",
        (
            f"{prefix}-IPv4 = VLESS, {ipv4}, {port}, \"{device['uuid']}\", "
            f"transport=tcp, flow=xtls-rprx-vision, over-tls=true, "
            f"sni={sni}, public-key=\"{public_key}\", short-id={device['short_id']}, "
            f"skip-cert-verify=false, udp=false"
        ),
    ]
    group_members = [f"{prefix}-IPv4"]
    if ipv6:
        lines.append(
            f"{prefix}-IPv6 = VLESS, {ipv6}, {port}, \"{device['uuid']}\", "
            f"transport=tcp, flow=xtls-rprx-vision, over-tls=true, "
            f"sni={sni}, public-key=\"{public_key}\", short-id={device['short_id']}, "
            f"skip-cert-verify=false, udp=false"
        )
        group_members.append(f"{prefix}-IPv6")

    lines.extend([
        "",
        "[Proxy Group]",
        f"GhostBox = select, {', '.join(group_members)}",
        "",
        "[Remote Rule]",
        "# Optional: curated AI & Meta fixed-egress rulesets (place above broad generic rules)",
        "https://raw.githubusercontent.com/Tai1win10c/loon-ai-rules/main/AI-Suite.list, policy=GhostBox, tag=AI-Suite, enabled=true",
        "https://raw.githubusercontent.com/Tai1win10c/loon-ai-rules/main/Meta-Suite.list, policy=GhostBox, tag=Meta-Suite, enabled=true",
        "",
        "[Rule]",
        "# Block common UDP/STUN IP leaks (VLESS-TCP-Vision proxies TCP only)",
        "AND,((PROTOCOL,UDP),(DEST-PORT,3478)),REJECT",
        "AND,((PROTOCOL,UDP),(DEST-PORT,19302)),REJECT",
        "",
        "# IMPORTANT: Disable DNS Query Fallback in Loon DNS settings and route DoH/DoT through your proxy.",
    ])
    return "\n".join(lines) + "\n"


def maybe_generate_qr(uri, out_png, qr_tool):
    if not qr_tool or not os.access(qr_tool, os.X_OK):
        return False
    if out_png.exists():
        out_png.unlink()
    try:
        res = subprocess.run(
            [str(qr_tool), str(out_png)],
            input=uri.encode("utf-8"),
            capture_output=True,
            timeout=10,
        )
        return res.returncode == 0 and out_png.is_file()
    except OSError:
        return False


def generate_all(deployment, output_dir, qr_tool=None):
    out_root = Path(output_dir)
    out_root.mkdir(parents=True, exist_ok=True)
    os.chmod(out_root, 0o700)

    node_title = deployment.get("node_title") or "StealthVPS"
    ipv4 = deployment["vps_ipv4"]
    ipv6 = (deployment.get("vps_ipv6") or "").strip()
    port = int(deployment["vless_port"])
    sni = deployment["reality_sni"]
    pub = deployment["reality_public_key"]

    sections = []
    for dev in deployment["devices"]:
        dev_dir = out_root / dev["id"]
        dev_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(dev_dir, 0o700)

        uri_v4 = format_vless_uri(dev["uuid"], ipv4, port, sni, pub, dev["short_id"], f"{node_title}-{dev['id']}-v4")
        uri_lines = [uri_v4]
        qr_v4_ok = maybe_generate_qr(uri_v4, dev_dir / "vless-ipv4.png", qr_tool)

        uri_v6 = None
        qr_v6_ok = False
        if ipv6:
            uri_v6 = format_vless_uri(dev["uuid"], ipv6, port, sni, pub, dev["short_id"], f"{node_title}-{dev['id']}-v6")
            uri_lines.append(uri_v6)
            qr_v6_ok = maybe_generate_qr(uri_v6, dev_dir / "vless-ipv6.png", qr_tool)

        write_private(dev_dir / "vless-uris.txt", "\n".join(uri_lines) + "\n")
        sb_cfg = build_sing_box_client_json(dev, ipv4, ipv6, port, sni, pub)
        write_private(dev_dir / "sing-box-client.json", json.dumps(sb_cfg, indent=2, ensure_ascii=False) + "\n")
        loon_txt = build_loon_snippet(node_title, dev, ipv4, ipv6, port, sni, pub)
        write_private(dev_dir / "loon-snippet.conf", loon_txt)

        cards = [
            f"<div class='entry'><h4>IPv4 Endpoint</h4>"
            + (f"<img src='{html.escape(dev['id'])}/vless-ipv4.png' alt='IPv4 QR' />" if qr_v4_ok else "")
            + f"<pre>{html.escape(uri_v4)}</pre></div>"
        ]
        if uri_v6:
            cards.append(
                f"<div class='entry'><h4>IPv6 Endpoint</h4>"
                + (f"<img src='{html.escape(dev['id'])}/vless-ipv6.png' alt='IPv6 QR' />" if qr_v6_ok else "")
                + f"<pre>{html.escape(uri_v6)}</pre></div>"
            )
        sections.append(
            f"<section class='device'><h3>{html.escape(dev['label'])} <code>({html.escape(dev['id'])})</code></h3>"
            f"<p class='files'>Offline files: <code>{html.escape(dev['id'])}/loon-snippet.conf</code> · "
            f"<code>{html.escape(dev['id'])}/sing-box-client.json</code></p>"
            f"<div class='grid'>{''.join(cards)}</div></section>"
        )

    index_html = f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>{html.escape(node_title)} · Offline Device Delivery</title>
<style>
  body {{ font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; background:#0b1020; color:#e5e7eb; margin:0; padding:24px; }}
  .wrap {{ max-width:960px; margin:0 auto; }}
  h1 {{ font-size:22px; margin:0 0 8px; }}
  .warn {{ background:#2a1919; border:1px solid #7f1d1d; color:#fecaca; padding:12px 14px; border-radius:10px; font-size:13px; margin-bottom:20px; }}
  .device {{ background:#111827; border:1px solid #1f2937; border-radius:12px; padding:16px; margin-bottom:16px; }}
  .device h3 {{ margin:0 0 6px; font-size:16px; }}
  .files {{ margin:0 0 12px; font-size:12px; color:#9ca3af; }}
  .grid {{ display:grid; grid-template-columns:repeat(auto-fit,minmax(280px,1fr)); gap:12px; }}
  .entry {{ background:#0f172a; border:1px solid #1e293b; border-radius:10px; padding:12px; }}
  .entry h4 {{ margin:0 0 8px; font-size:13px; color:#93c5fd; }}
  .entry img {{ display:block; width:196px; height:196px; background:#fff; padding:6px; border-radius:8px; margin-bottom:8px; }}
  pre {{ white-space:pre-wrap; word-break:break-all; font-size:11px; background:#020617; padding:8px; border-radius:6px; margin:0; color:#d1d5db; }}
</style>
</head>
<body>
<div class="wrap">
  <h1>{html.escape(node_title)} · Offline Client Delivery</h1>
  <div class="warn">This page contains isolated per-device VLESS UUIDs and REALITY parameters. View strictly offline and AirDrop/copy only to your own devices. NEVER upload to online QR or subscription converters or commit to Git.</div>
  {''.join(sections)}
</div>
</body>
</html>
"""
    write_private(out_root / "index.html", index_html)
    return out_root


def main():
    parser = argparse.ArgumentParser(description="Generate local offline delivery files for GhostBox.")
    parser.add_argument("--deployment", required=True, help="Path to deployment.json")
    parser.add_argument("--output", required=True, help="Output directory (chmod 0700)")
    parser.add_argument("--qr-tool", default="", help="Optional path to compiled local-qr binary")
    args = parser.parse_args()

    deployment = json.loads(Path(args.deployment).read_text(encoding="utf-8"))
    qr_tool = Path(args.qr_tool) if args.qr_tool else None
    out = generate_all(deployment, args.output, qr_tool=qr_tool)
    print(f"Delivery generated at {out} (mode 0700)")


if __name__ == "__main__":
    main()
