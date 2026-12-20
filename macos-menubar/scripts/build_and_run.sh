#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app="$PWD/dist/VPSMonitor.app"
id="local.ghostbox.VPSMonitor"

swift build
mkdir -p "$app/Contents/MacOS"
cp "$(swift build --show-bin-path)/VPSMonitor" "$app/Contents/MacOS/VPSMonitor"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string>
<key>LSUIElement</key><true/>
<key>CFBundleIconFile</key><string>VPSMonitor</string>
<key>CFBundleName</key><string>VPSMonitor</string>
<key>CFBundleExecutable</key><string>VPSMonitor</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
</dict></plist>
PLIST

./scripts/icons.sh "$app/Contents/Resources"
codesign --force -s - "$app"
codesign --verify --strict "$app"

mode="${1:-run}"
case "$mode" in
  --build-only)
    echo "Built and verified $app"
    exit 0
    ;;
  --install)
    dest="$HOME/Applications/VPSMonitor.app"
    mkdir -p "$HOME/Applications"
    stage="$(mktemp -d "$HOME/Applications/.VPSMonitor.XXXXXX")"
    ditto "$app" "$stage/VPSMonitor.app"
    codesign --verify --strict "$stage/VPSMonitor.app"
    pkill -x VPSMonitor 2>/dev/null || true
    if [ -d "$dest" ]; then mv "$dest" "$stage/previous"; fi
    if ! mv "$stage/VPSMonitor.app" "$dest" || ! /usr/bin/open "$dest"; then
      if [ -d "$stage/previous" ]; then
        if [ -d "$dest" ]; then mv "$dest" "$stage/failed"; fi
        mv "$stage/previous" "$dest"
        /usr/bin/open "$dest"
      fi
      exit 1
    fi
    sleep 2
    pgrep -x VPSMonitor >/dev/null
    if [ -d "$stage/previous" ]; then
      mkdir -p .build/previous
      mv "$stage/previous" ".build/previous/$(basename "$stage")"
    fi
    rmdir "$stage"
    echo "Installed and launched $dest"
    exit 0
    ;;
  --debug)
    pkill -x VPSMonitor 2>/dev/null || true
    lldb -- "$app/Contents/MacOS/VPSMonitor"
    ;;
  run|--verify|--logs|--telemetry)
    pkill -x VPSMonitor 2>/dev/null || true
    /usr/bin/open -n "$app"
    case "$mode" in
      --verify) sleep 1; pgrep -x VPSMonitor >/dev/null ;;
      --logs) /usr/bin/log stream --predicate 'process == "VPSMonitor"' ;;
      --telemetry) /usr/bin/log stream --predicate "subsystem == \"$id\"" ;;
    esac
    ;;
  *)
    echo "Usage: $0 [run|--build-only|--install|--verify|--debug|--logs|--telemetry]" >&2
    exit 2
    ;;
esac
