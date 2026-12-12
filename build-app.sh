#!/bin/bash
# 編譯並包成 build/NetScanner.app（未啟用 App Sandbox，才能執行 arp 與 ICMP socket）
#
# 用法：./build-app.sh [universal|arm64|x86_64] [--zip] [--dmg]
#   universal（預設）同時支援 Apple Silicon 與 Intel
#   arm64            只給 Apple Silicon（M 系列）
#   x86_64           只給 Intel Mac
#   --zip            另外壓成 build/NetScanner-v<版本>-<名稱>.zip（放到 GitHub Release 用）
#                    名稱：Universal / AppleSilicon-M-arm64 / Intel-x86_64，讓使用者一眼看出該下載哪個
#   --dmg            另外做成 build/NetScanner-v<版本>-<名稱>.dmg：裡面是 App 和「應用程式」資料夾捷徑，拖過去就安裝
set -euo pipefail
cd "$(dirname "$0")"

ARCH="${1:-universal}"
case "$ARCH" in
  universal) ARCHS=(--arch arm64 --arch x86_64); LABEL=Universal ;;
  arm64) ARCHS=(--arch arm64); LABEL=AppleSilicon-M-arm64 ;;
  x86_64) ARCHS=(--arch x86_64); LABEL=Intel-x86_64 ;;
  *) echo "用法：./build-app.sh [universal|arm64|x86_64] [--zip] [--dmg]" >&2; exit 1 ;;
esac

swift build -c release "${ARCHS[@]}"
APP=build/NetScanner.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release "${ARCHS[@]}" --show-bin-path)/NetScanner" "$APP/Contents/MacOS/"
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
# 簽章：有固定的簽章身分就用它（環境變數 SIGN_IDENTITY 可指定）。
# 同一個身分簽出來的版本，macOS 會當成同一個 App，區域網路權限、鑰匙圈存取不用每次重新允許；
# 沒有的話退回臨時簽章（ad-hoc），每次重新打包後可能要重新允許。scripts/make-signing-cert.sh 可建立本機用的簽章。
IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  for prefix in "Developer ID Application" "Apple Development" "NetScanner Local Signing"; do
    # 用指紋而不是名稱：鑰匙圈裡有同名的舊憑證時，codesign 用名稱會分不清（ambiguous）
    IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' -v p="$prefix" 'index($2, p) == 1 { split($1, a, " "); print a[2]; exit }')
    [ -n "$IDENTITY" ] && break
  done
fi
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" "$APP"
  echo "簽章：$IDENTITY"
else
  codesign --force --sign - "$APP"
  echo "提示：沒有固定的簽章身分，改用臨時簽章；重新打包後 macOS 可能要重新允許區域網路與鑰匙圈（執行 scripts/make-signing-cert.sh 可建立）"
fi
echo "完成：$APP（$(lipo -archs "$APP/Contents/MacOS/NetScanner")）"

VERSION=$(plutil -extract CFBundleShortVersionString raw Info.plist)
for opt in "${@:2}"; do
  case "$opt" in
    --zip)
      ZIP="build/NetScanner-v$VERSION-$LABEL.zip"
      rm -f "$ZIP"
      ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
      echo "壓縮檔：$ZIP"
      ;;
    --dmg)
      DMG="build/NetScanner-v$VERSION-$LABEL.dmg"
      VOL="NetScanner $VERSION"
      # 背景圖（1x＋2x 合成 Retina TIFF），由 scripts/dmg-background.swift 產生；版面與下面的圖示位置一致
      BG=build/dmg/background.tiff
      if [ ! -f "$BG" ] || [ scripts/dmg-background.swift -nt "$BG" ]; then
        mkdir -p build/dmg
        swift scripts/dmg-background.swift build/dmg/bg.png 1
        swift scripts/dmg-background.swift build/dmg/bg@2x.png 2
        tiffutil -cathidpicheck build/dmg/bg.png build/dmg/bg@2x.png -out "$BG" >/dev/null
      fi
      STAGE=$(mktemp -d)
      ditto "$APP" "$STAGE/NetScanner.app"
      ln -s /Applications "$STAGE/Applications"   # 打開 DMG 後把 App 拖到這個捷徑就是安裝
      mkdir "$STAGE/.background" && cp "$BG" "$STAGE/.background/background.tiff"
      # 先做可寫入的映像，掛載後請 Finder 排好版面（寫進 .DS_Store），再壓縮成唯讀 DMG
      RW=build/dmg/rw.dmg
      rm -f "$RW" "$DMG"
      [ -d "/Volumes/$VOL" ] && hdiutil detach -quiet "/Volumes/$VOL" || true
      hdiutil create -quiet -volname "$VOL" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW"
      rm -rf "$STAGE"
      DEV=$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk '/Apple_HFS/ {print $1}')
      osascript <<OSA
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 800, 528}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 96
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "NetScanner.app" of container window to {150, 170}
    set position of item "Applications" of container window to {450, 170}
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA
      sync
      hdiutil detach -quiet "$DEV"
      hdiutil convert -quiet "$RW" -format UDZO -o "$DMG"
      rm -f "$RW"
      echo "磁碟映像：$DMG"
      ;;
    *) echo "不認得的選項：$opt" >&2; exit 1 ;;
  esac
done
