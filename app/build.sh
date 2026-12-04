#!/bin/bash
# Build "Claude Usage.app" lalu pasang ke ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Claude Usage.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/icon.iconset
swiftc -O -warnings-as-errors Core.swift main.swift -o "$APP/Contents/MacOS/ClaudeUsage"
# tes logika inti dulu; build berhenti kalau ada yang gagal
swiftc -warnings-as-errors Core.swift tests/main.swift -o build/core_tests && build/core_tests
swiftc make_icon.swift -o build/make_icon && build/make_icon build/icon1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon1024.png --out build/icon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon1024.png --out build/icon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cp Info.plist "$APP/Contents/"
codesign --force --deep -s - "$APP"
mkdir -p ~/Applications && rm -rf ~/Applications/"Claude Usage.app" && cp -R "$APP" ~/Applications/
echo "Terpasang: ~/Applications/Claude Usage.app"
