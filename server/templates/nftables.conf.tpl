#!/usr/sbin/nft -f
# GhostBox primary firewall (IPv4 + IPv6)
# Public SSH/HTTP/HTTPS/Dashboard ports are silently dropped on @PUBLIC_IFACE@.
flush ruleset

table inet svp {
    chain input {
        type filter hook input priority filter; policy drop;

        iifname "lo" accept
        ct state invalid drop
        ct state established,related accept

        # Essential DHCP & ICMP/NDP control traffic
        iifname "@PUBLIC_IFACE@" udp sport 67 udp dport 68 accept
        iifname "@PUBLIC_IFACE@" ip6 saddr fe80::/10 udp sport 547 udp dport 546 accept
        meta l4proto ipv6-icmp accept
        ip protocol icmp accept

        # WireGuard out-of-band management tunnel (silent drop for unauthenticated probes)
        iifname "@PUBLIC_IFACE@" udp dport @WG_PORT@ counter accept

        # VLESS + REALITY + Vision dual-stack public proxy entry
        iifname "@PUBLIC_IFACE@" tcp dport @PUBLIC_PORT@ ct state new counter accept

        # Management SSH strictly restricted to WireGuard management peers
        iifname "@WG_IFACE@" ip saddr @WG_PANEL_HOST@ ip daddr @WG_SERVER_HOST@ tcp dport 22 counter accept
        iifname "@WG_IFACE@" ip saddr @WG_ADMIN_HOST@ ip daddr @WG_SERVER_HOST@ tcp dport 22 counter accept

        # Optional Tailscale Serve ingress (when enabled) strictly allows:
        #   iifname "tailscale0" tcp dport 443 counter accept
        #   udp dport 41641 counter accept
        # Tailscale SSH stays disabled; SSH remains strictly WireGuard-only.
@TRANSITIONAL_SSH_RULE@@TAILSCALE_RULES@        counter drop
    }

    chain forward {
        type filter hook forward priority filter; policy drop;
    }

    chain output {
        type filter hook output priority filter; policy accept;
    }
}

include "/etc/svp-tcp.nft"
include "/etc/svp-pause.nft"
