#!/bin/bash
# 編譯並包成 build/NetScanner.app（未啟用 App Sandbox，才能執行 arp 與 ICMP socket）
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/NetScanner.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/NetScanner "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
if [ -f Resources/oui.txt ]; then cp Resources/oui.txt "$APP/Contents/Resources/"; else echo "提示：沒有 Resources/oui.txt，製造商欄會是空的（執行 ./fetch-oui.sh）"; fi
codesign --force --sign - "$APP"
echo "完成：$APP"
