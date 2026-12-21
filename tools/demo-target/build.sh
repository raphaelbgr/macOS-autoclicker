#!/bin/bash
# Build the Demo Desk target app bundle.
# Usage: build.sh <output-dir>   -> <output-dir>/Demo Desk.app
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:?usage: build.sh <output-dir>}"
APP="$OUT/Demo Desk.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
swiftc -O -o "$APP/Contents/MacOS/Demo Desk" "$HERE/DemoDesk.swift"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Demo Desk</string>
<key>CFBundleDisplayName</key><string>Demo Desk</string>
<key>CFBundleExecutable</key><string>Demo Desk</string>
<key>CFBundleIdentifier</key><string>com.example.demo-desk</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PL
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "DEMO_TARGET_OK $APP"
