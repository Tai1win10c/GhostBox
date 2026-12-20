{
  "log": {
    "disabled": true
  },
  "inbounds": @INBOUNDS_JSON@,
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "services": [
    {
      "type": "api",
      "tag": "meter-api",
      "listen": "127.0.0.1",
      "listen_port": @METER_PORT@,
      "secret": "@METER_SECRET@"
    }
  ]
}
