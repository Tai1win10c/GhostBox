{
  "log": {
    "disabled": true
  },
  "inbounds": [
    {
      "type": "socks",
      "tag": "socks-in",
      "listen": "127.0.0.1",
      "listen_port": LOCALPORT
    }
  ],
  "endpoints": [
    {
      "type": "wireguard",
      "tag": "wg-mgmt",
      "system": false,
      "mtu": 1280,
      "address": [
        "@WG_CLIENT_CIDR@"
      ],
      "private_key": "@WG_CLIENT_PRIVATE_KEY@",
      "peers": [
        {
          "address": "@VPS_IPV4@",
          "port": @WG_PORT@,
          "public_key": "@WG_SERVER_PUBLIC_KEY@",
          "allowed_ips": [
            "@WG_SERVER_IP@/32"
          ]
        }
      ],
      "detour": "direct-nic"
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct-nic",
      "bind_interface": "INTERFACE"
    }
  ],
  "route": {
    "final": "wg-mgmt"
  }
}
