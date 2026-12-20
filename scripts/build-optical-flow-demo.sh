#!/bin/bash
set -euo pipefail
script_dir=$(cd -- "$(dirname -- "$0")" && pwd)
app=${1:-"$script_dir/../.build/Optical Flow Lab 4.app"}
mkdir -p "$app/Contents/MacOS"
swiftc -O "$script_dir/optical-flow-prototype.swift" -o "$app/Contents/MacOS/OpticalFlowLab"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>OpticalFlowLab</string>
<key>CFBundleIdentifier</key><string>local.loupe.optical-flow-lab.v4</string>
<key>CFBundleName</key><string>Optical Flow Lab 4</string>
<key>CFBundleDisplayName</key><string>Optical Flow Lab 4</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.4</string>
<key>CFBundleVersion</key><string>4</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
open "$app"
