#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build

swiftc -parse-as-library \
  Sources/VPSMonitor/Models/*.swift \
  Sources/VPSMonitor/Services/*.swift \
  Sources/VPSMonitor/Stores/*.swift \
  Tests/VPSTests/Tests.swift \
  -o .build/validate
.build/validate

swiftc -parse-as-library \
  Sources/VPSMonitor/Models/*.swift \
  Sources/VPSMonitor/Stores/*.swift \
  Sources/VPSMonitor/Views/*.swift \
  Tests/VPSTests/MenuLayout.swift \
  -o .build/menu-layout
.build/menu-layout
