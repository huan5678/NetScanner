#!/bin/bash
# 編譯並包成 build/NetScanner.app（未啟用 App Sandbox，才能執行 arp 與 ICMP socket）
set -euo pipefail
cd "$(dirname "$0")"
# Universal binary：同時支援 Apple Silicon（arm64）與 Intel（x86_64）
swift build -c release --arch arm64 --arch x86_64
APP=build/NetScanner.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/NetScanner" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
# App 圖示：由 Icon/icon-1024.png 產生 AppIcon.icns（Info.plist 的 CFBundleIconFile 指向它）
if [ -f Icon/icon-1024.png ]; then
  SET=build/AppIcon.iconset
  rm -rf "$SET" && mkdir -p "$SET"
  for s in 16 32 128 256 512; do
    sips -z $s $s Icon/icon-1024.png --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) Icon/icon-1024.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns"
fi
if [ -f Resources/oui.txt ]; then cp Resources/oui.txt "$APP/Contents/Resources/"; else echo "提示：沒有 Resources/oui.txt，製造商欄會是空的（執行 ./fetch-oui.sh）"; fi
codesign --force --sign - "$APP"
echo "完成：$APP"
