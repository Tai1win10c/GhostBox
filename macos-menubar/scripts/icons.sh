#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

out_dir="$1"
dir=".build/logo"
setdir="$dir/VPSMonitor.iconset"
rm -rf "$setdir"
mkdir -p "$setdir" "$out_dir"

if ! sips -s format png Assets/server_mark.svg --out "$dir/Icon.png" >/dev/null 2>&1; then
  # Fallback rasterizer using AppKit/CoreGraphics if sips cannot decode SVG on an older macOS
  swift - "$dir/Icon.png" <<'SWIFT'
import AppKit
let out = CommandLine.arguments[1]
let size = NSSize(width: 1024, height: 1024)
let img = NSImage(size: size)
img.lockFocus()
NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 220, yRadius: 220).fill()
NSColor(calibratedRed: 0.05, green: 0.65, blue: 0.91, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 320, y: 540, width: 384, height: 100), xRadius: 28, yRadius: 28).fill()
NSColor(calibratedRed: 0.06, green: 0.72, blue: 0.50, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 320, y: 380, width: 384, height: 100), xRadius: 28, yRadius: 28).fill()
img.unlockFocus()
let tiff = img.tiffRepresentation!
let rep = NSBitmapImageRep(data: tiff)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
SWIFT
fi

for size in 16 32 128 256 512; do
  sips -Z "$size" "$dir/Icon.png" --out "$setdir/icon_${size}x${size}.png" >/dev/null
  sips -Z "$((size * 2))" "$dir/Icon.png" --out "$setdir/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$setdir" -o "$out_dir/VPSMonitor.icns"
sips -Z 64 "$dir/Icon.png" --out "$out_dir/Mark.png" >/dev/null
