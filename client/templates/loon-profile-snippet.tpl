# Loon + Tailscale Private Console Snippet (only needed if optional Web Dashboard is enabled)
# Replace <your-tailnet-domain> with your Tailscale MagicDNS suffix (e.g. tailnet-xxxx.ts.net)
# Replace <device-hostname> with this device's Tailnet name (e.g. loon-mac / loon-iphone)

[General]
# IMPORTANT: Ensure 100.64.0.0/10 is REMOVED from bypass-tun so Loon routes Tailnet traffic
bypass-tun = 10.0.0.0/8,127.0.0.0/8,169.254.0.0/16,172.16.0.0/12,192.0.0.0/24,192.0.2.0/24,192.88.99.0/24,192.168.0.0/16,198.51.100.0/24,203.0.113.0/24,224.0.0.0/4,255.255.255.255/32

[Proxy]
Tailscale = tailscale,control-url="https://controlplane.tailscale.com",hostname=<device-hostname>,exit-node=none,accept-routes=false,accept-dns=false,magic-dns=true,allow-inbound=false,advertise-exit-node=false,udp=true

[Rule]
DOMAIN-SUFFIX,<your-tailnet-domain>,Tailscale
IP-CIDR,100.64.0.0/10,Tailscale,no-resolve
