# Rate-limiting guard + strict UID egress isolation for proxy and local TLS fallback
table inet svp_tcp {
    counter proxy_in {}
    counter proxy_out {}

    set limit_v4 {
        type ipv4_addr
        flags dynamic,timeout
        timeout 60s
        size 4096
    }

    set limit_v6 {
        type ipv6_addr
        flags dynamic,timeout
        timeout 60s
        size 4096
    }

    chain rate_guard {
        type filter hook input priority -5; policy accept;
        iifname "@PUBLIC_IFACE@" tcp dport @PUBLIC_PORT@ ct state new limit rate over 50/second burst 100 packets counter drop
        iifname "@PUBLIC_IFACE@" tcp dport @PUBLIC_PORT@ ct state new update @limit_v4 { ip saddr limit rate over 15/second burst 30 packets } counter drop
        iifname "@PUBLIC_IFACE@" tcp dport @PUBLIC_PORT@ ct state new update @limit_v6 { ip6 saddr limit rate over 15/second burst 30 packets } counter drop
    }

    chain count_in {
        type filter hook input priority 5; policy accept;
        iifname "@PUBLIC_IFACE@" tcp dport @PUBLIC_PORT@ counter name proxy_in
    }

    chain outgoing {
        type filter hook output priority filter; policy accept;
        # Local TLS fallback responder may NEVER transmit off loopback
        meta skuid @TLS_UID@ oifname != "lo" drop
        # Proxy daemon egress is strictly isolated from private/loopback/Tailnet/SMTP/DNS/SMB
        meta skuid @PROXY_UID@ jump proxy
    }

    chain proxy {
        oifname "lo" ip saddr 127.0.0.1 ip daddr 127.0.0.1 tcp sport @METER_PORT@ ct direction reply accept
        oifname "@PUBLIC_IFACE@" tcp sport @PUBLIC_PORT@ ct direction reply counter name proxy_out accept
        oifname "lo" tcp sport @PUBLIC_PORT@ ct direction reply accept
        oifname "lo" ip daddr 127.0.0.1 tcp dport @LOCAL_TLS_PORT@ accept
        oifname != "@PUBLIC_IFACE@" drop
        meta nfproto ipv6 drop
        ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.0.0.0/24, 192.168.0.0/16, 198.18.0.0/15, 224.0.0.0/3 } drop
        tcp dport { 25, 53, 135, 139, 445, 853 } drop
        meta l4proto != tcp drop
    }
}
