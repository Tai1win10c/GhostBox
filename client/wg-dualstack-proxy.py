#!/usr/bin/env python3
"""Rootless userspace WireGuard dual-stack (IPv6-first, IPv4-fallback) SSH ProxyCommand.

Supports macOS and Linux using local sing-box, passing WireGuard keys strictly through an
anonymous pipe (/dev/fd/<n>) without writing temporary private keys to disk.
"""
import ipaddress
import json
import os
import pathlib
import re
import select
import selectors
import shutil
import signal
import socket
import struct
import subprocess
import sys
import time

BASE = pathlib.Path(os.environ.get("SVP_BASE_DIR", str(pathlib.Path(__file__).resolve().parent)))
PRIMARY_BANNER_TIMEOUT = float(os.environ.get("SVP_PRIMARY_TIMEOUT", "3.5"))
VIRTUAL_IFACE_PREFIXES = ("lo", "tun", "tap", "utun", "wg", "tailscale", "docker", "br-", "veth")


def resolve_sing_box():
    local_bin = BASE / "sing-box"
    if local_bin.is_file() and os.access(local_bin, os.X_OK):
        return str(local_bin)
    found = shutil.which("sing-box")
    if found:
        return found
    sys.stderr.write(f"sing-box binary not found at {local_bin} or on PATH\n")
    sys.exit(1)


def load_endpoint_meta():
    meta = {"target_ip": "10.88.27.1", "target_port": 22, "ipv6_endpoint": None}
    ep_json = BASE / "endpoint.json"
    if ep_json.is_file():
        try:
            loaded = json.loads(ep_json.read_text(encoding="utf-8"))
            if loaded.get("target_ip"):
                meta["target_ip"] = str(loaded["target_ip"])
            if loaded.get("target_port"):
                meta["target_port"] = int(loaded["target_port"])
            if loaded.get("ipv6_endpoint"):
                ipaddress.IPv6Address(str(loaded["ipv6_endpoint"]).strip())
                meta["ipv6_endpoint"] = str(loaded["ipv6_endpoint"]).strip()
        except (OSError, ValueError, TypeError):
            pass
    v6_file = BASE / "ipv6.endpoint"
    if not meta["ipv6_endpoint"] and v6_file.is_file():
        val = v6_file.read_text(encoding="utf-8").strip()
        try:
            ipaddress.IPv6Address(val)
            meta["ipv6_endpoint"] = val
        except ValueError:
            pass
    return meta


def detect_nic(platform=None):
    plat = platform or sys.platform
    env_nic = os.environ.get("SVP_INTERFACE", "").strip()
    if env_nic:
        if not re.fullmatch(r"[A-Za-z0-9_.:-]{1,32}", env_nic):
            sys.stderr.write("Invalid SVP_INTERFACE value\n")
            sys.exit(1)
        return env_nic

    if plat == "darwin":
        r = subprocess.run(
            ["/usr/sbin/scutil", "--nwi"],
            capture_output=True,
            text=True,
            timeout=5,
        )
        for line in r.stdout.splitlines():
            if "Network interfaces:" in line:
                for token in line.split()[2:]:
                    if re.fullmatch(r"en[0-9]{1,3}", token):
                        return token
        r2 = subprocess.run(
            ["/sbin/route", "-n", "get", "default"],
            capture_output=True,
            text=True,
            timeout=5,
        )
        for line in r2.stdout.splitlines():
            m = re.match(r"^\s*interface:\s*(\S+)\s*$", line)
            if m and not m.group(1).startswith(VIRTUAL_IFACE_PREFIXES):
                return m.group(1)
    elif plat.startswith("linux"):
        for args in (["ip", "-4", "route", "show", "default"], ["ip", "-6", "route", "show", "default"]):
            try:
                r = subprocess.run(args, capture_output=True, text=True, timeout=5)
            except OSError:
                continue
            for line in r.stdout.splitlines():
                m = re.search(r"\bdev\s+(\S+)", line)
                if m and not m.group(1).startswith(VIRTUAL_IFACE_PREFIXES):
                    return m.group(1)

    sys.stderr.write("No active physical network interface found (override via SVP_INTERFACE)\n")
    sys.exit(1)


def has_scoped_ipv6_route(nic, v6_addr, platform=None):
    plat = platform or sys.platform
    try:
        if plat == "darwin":
            r = subprocess.run(
                ["/sbin/route", "-n", "get", "-inet6", "-ifscope", nic, v6_addr],
                capture_output=True,
                text=True,
                timeout=3,
            )
            return r.returncode == 0
        if plat.startswith("linux"):
            r = subprocess.run(
                ["ip", "-6", "route", "get", v6_addr, "oif", nic],
                capture_output=True,
                text=True,
                timeout=3,
            )
            return r.returncode == 0
    except Exception:
        return False
    return False


def pick_free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def stop_proc(proc):
    if proc is None:
        return
    try:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=1.5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=1.5)
    except Exception:
        pass


def start_sing_box(sing_box_bin, template_text, nic, port, endpoint_addr):
    cfg = json.loads(
        template_text.replace("INTERFACE", nic).replace("LOCALPORT", str(port))
    )
    cfg["endpoints"][0]["peers"][0]["address"] = endpoint_addr
    payload = json.dumps(cfg).encode("utf-8")

    r_fd, w_fd = os.pipe()
    try:
        os.write(w_fd, payload)
    finally:
        os.close(w_fd)

    try:
        proc = subprocess.Popen(
            [sing_box_bin, "run", "-c", f"/dev/fd/{r_fd}"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            pass_fds=(r_fd,),
            cwd=str(BASE),
        )
    finally:
        os.close(r_fd)

    deadline = time.monotonic() + 4.0
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return None
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                return proc
        except OSError:
            time.sleep(0.05)

    stop_proc(proc)
    return None


def socks5_connect(port, dest_ip, dest_port, timeout=3.0):
    sock = socket.create_connection(("127.0.0.1", port), timeout=timeout)
    try:
        sock.settimeout(timeout)
        sock.sendall(b"\x05\x01\x00")
        resp = sock.recv(2)
        if resp != b"\x05\x00":
            raise OSError("SOCKS5 auth failed")
        req = b"\x05\x01\x00\x01" + socket.inet_aton(dest_ip) + struct.pack("!H", dest_port)
        sock.sendall(req)
        hdr = b""
        while len(hdr) < 4:
            chunk = sock.recv(4 - len(hdr))
            if not chunk:
                raise OSError("SOCKS5 EOF")
            hdr += chunk
        if hdr[0] != 5 or hdr[1] != 0:
            raise OSError(f"SOCKS5 connect failed: {hdr[1]}")
        atyp = hdr[3]
        if atyp == 1:
            need = 4 + 2
        elif atyp == 4:
            need = 16 + 2
        elif atyp == 3:
            ln = sock.recv(1)
            if not ln:
                raise OSError("SOCKS5 EOF")
            need = ln[0] + 2
        else:
            raise OSError("SOCKS5 bad atyp")
        rem = need
        while rem > 0:
            chunk = sock.recv(rem)
            if not chunk:
                raise OSError("SOCKS5 EOF")
            rem -= len(chunk)
        return sock
    except Exception:
        sock.close()
        raise


def relay(sock, initial_out):
    stdin_fd = sys.stdin.fileno()
    stdout_fd = sys.stdout.fileno()
    sock_fd = sock.fileno()

    os.set_blocking(stdin_fd, False)
    os.set_blocking(stdout_fd, False)
    sock.setblocking(False)

    to_sock = bytearray()
    to_stdout = bytearray(initial_out)
    stdin_eof = False
    sock_eof = False
    sock_shutdown_wr = False

    sel = selectors.DefaultSelector()
    try:
        while True:
            if sock_eof and not to_stdout:
                break

            for fd in (stdin_fd, stdout_fd, sock_fd):
                try:
                    sel.unregister(fd)
                except KeyError:
                    pass

            if not stdin_eof and len(to_sock) < 262144:
                sel.register(stdin_fd, selectors.EVENT_READ, "stdin")

            if to_stdout:
                sel.register(stdout_fd, selectors.EVENT_WRITE, "stdout")

            sock_events = 0
            if not sock_eof and len(to_stdout) < 262144:
                sock_events |= selectors.EVENT_READ
            if to_sock:
                sock_events |= selectors.EVENT_WRITE
            if sock_events:
                sel.register(sock_fd, sock_events, "sock")

            if not sel.get_map():
                break

            events = sel.select(timeout=1.0)
            for key, mask in events:
                tag = key.data
                if tag == "stdin" and (mask & selectors.EVENT_READ):
                    try:
                        data = os.read(stdin_fd, 65536)
                        if not data:
                            stdin_eof = True
                            if not to_sock and not sock_shutdown_wr:
                                try:
                                    sock.shutdown(socket.SHUT_WR)
                                except OSError:
                                    pass
                                sock_shutdown_wr = True
                        else:
                            to_sock.extend(data)
                    except BlockingIOError:
                        pass
                    except OSError:
                        stdin_eof = True

                elif tag == "stdout" and (mask & selectors.EVENT_WRITE):
                    try:
                        n = os.write(stdout_fd, to_stdout)
                        if n > 0:
                            del to_stdout[:n]
                    except BlockingIOError:
                        pass
                    except OSError:
                        return

                elif tag == "sock":
                    if mask & selectors.EVENT_READ:
                        try:
                            data = sock.recv(65536)
                            if not data:
                                sock_eof = True
                            else:
                                to_stdout.extend(data)
                        except BlockingIOError:
                            pass
                        except OSError:
                            sock_eof = True
                    if mask & selectors.EVENT_WRITE and to_sock:
                        try:
                            n = sock.send(to_sock)
                            if n > 0:
                                del to_sock[:n]
                            if stdin_eof and not to_sock and not sock_shutdown_wr:
                                try:
                                    sock.shutdown(socket.SHUT_WR)
                                except OSError:
                                    pass
                                sock_shutdown_wr = True
                        except BlockingIOError:
                            pass
                        except OSError:
                            return
    finally:
        sel.close()


def select_candidates(v4_addr, v6_addr, nic, family="auto", platform=None):
    fam = family.strip().lower()
    if fam == "4":
        return [v4_addr]
    if fam == "6":
        if not v6_addr:
            raise ValueError("No IPv6 endpoint configured")
        return [v6_addr]
    if v6_addr and has_scoped_ipv6_route(nic, v6_addr, platform=platform):
        return [v6_addr, v4_addr]
    return [v4_addr]


def main():
    if len(sys.argv) != 2:
        sys.stderr.write("Usage: wg-dualstack-proxy.py <template.json.in>\n")
        sys.exit(2)

    sing_box_bin = resolve_sing_box()
    meta = load_endpoint_meta()
    tpl_path = BASE / sys.argv[1]
    template_text = tpl_path.read_text(encoding="utf-8")
    tpl_obj = json.loads(
        template_text.replace("INTERFACE", "en0").replace("LOCALPORT", "30000")
    )
    v4_addr = tpl_obj["endpoints"][0]["peers"][0]["address"]
    v6_addr = meta["ipv6_endpoint"]

    nic = detect_nic()
    family = os.environ.get("SVP_FAMILY", "auto")
    try:
        candidates = select_candidates(v4_addr, v6_addr, nic, family=family)
    except ValueError as exc:
        sys.stderr.write(f"{exc}\n")
        sys.exit(1)

    active_proc = None
    active_sock = None

    def cleanup(_signum=None, _frame=None):
        if active_sock is not None:
            try:
                active_sock.close()
            except Exception:
                pass
        stop_proc(active_proc)
        if _signum is not None:
            sys.exit(128 + _signum)

    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, cleanup)

    try:
        initial_banner = b""
        for idx, addr in enumerate(candidates):
            is_last = idx == len(candidates) - 1
            port = pick_free_port()
            proc = start_sing_box(sing_box_bin, template_text, nic, port, addr)
            if proc is None:
                continue
            active_proc = proc
            try:
                sock = socks5_connect(port, meta["target_ip"], meta["target_port"], timeout=3.0)
            except Exception:
                stop_proc(proc)
                active_proc = None
                continue
            active_sock = sock

            if not is_last:
                # Wait for remote SSH banner before committing to primary candidate.
                # Reuses the exact TCP stream so zero extra preauth probes are generated.
                ready, _, _ = select.select([sock], [], [], PRIMARY_BANNER_TIMEOUT)
                if ready:
                    try:
                        chunk = sock.recv(4096)
                    except OSError:
                        chunk = b""
                    if chunk:
                        initial_banner = chunk
                        break
                try:
                    sock.close()
                except Exception:
                    pass
                active_sock = None
                stop_proc(proc)
                active_proc = None
                continue
            break

        if active_sock is None:
            sys.stderr.write("All WireGuard management endpoints failed\n")
            sys.exit(1)

        relay(active_sock, initial_banner)
    finally:
        cleanup()


if __name__ == "__main__":
    main()
