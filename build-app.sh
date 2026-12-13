#!/bin/bash
# 編譯並包成 build/NetScanner.app（未啟用 App Sandbox，才能執行 arp 與 ICMP socket）
#
# 用法：./build-app.sh [universal|arm64|x86_64] [--zip] [--dmg] [--bridge | --developer-id | --notarize]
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
  *) echo "用法：./build-app.sh [universal|arm64|x86_64] [--zip] [--dmg] [--bridge | --developer-id | --notarize]" >&2; exit 1 ;;
esac

# 先驗證模式與憑證，避免發行包在簽章失敗後退回臨時簽章。
MODE=local
for opt in "${@:2}"; do
  case "$opt" in
    --zip|--dmg) ;;
    --bridge|--developer-id|--notarize)
      [ "$MODE" = local ] || { echo "只能選一種簽章模式" >&2; exit 1; }
      MODE="$opt" ;;
    *) echo "不認得的選項 $opt" >&2; exit 1 ;;
  esac
done
VERSION=$(plutil -extract CFBundleShortVersionString raw Info.plist)
IDENTITY="${SIGN_IDENTITY:-}"
TEAM=YR5U4S48F4
PROFILE="${NOTARY_PROFILE:-NetScanner}"
if [ "$MODE" = local ] && [ -z "$IDENTITY" ]; then
  for prefix in "Developer ID Application" "Apple Development" "NetScanner Local Signing"; do
    # 用指紋而不是名稱：鑰匙圈裡有同名的舊憑證時，codesign 用名稱會分不清（ambiguous）
    IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' -v p="$prefix" 'index($2, p) == 1 { split($1, a, " "); print a[2]; exit }')
    [ -n "$IDENTITY" ] && break
  done
fi
if [ "$MODE" = --bridge ]; then
  [ "$VERSION" = 0.13 ] || { echo "過渡版僅能從 0.13 建置" >&2; exit 1; }
  VERSION=0.13.1
  IDENTITY=D3C7560917590DC55F12149C0CCA9E42A4F4754B
  security find-identity -v -p codesigning | grep -Fi "$IDENTITY" >/dev/null || { echo "缺少舊版憑證" >&2; exit 1; }
elif [ "$MODE" = --developer-id ] || [ "$MODE" = --notarize ]; then
  IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' -v team="($TEAM)" '
    $2 ~ /^Developer ID Application:/ && index($2, team) { split($1, fields, " "); print fields[2]; exit }')
  [ "${#IDENTITY}" = 40 ] || { echo "找不到指定團隊的 Developer ID Application" >&2; exit 1; }
  if [ "$MODE" = --notarize ]; then
    xcrun notarytool history --keychain-profile "$PROFILE" --output-format json >/dev/null
  fi
fi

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
if [ "$MODE" = --bridge ]; then
  plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "15.1" "$APP/Contents/Info.plist"
fi
if [ "$MODE" = --developer-id ] || [ "$MODE" = --notarize ]; then
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
  codesign --verify --deep --strict --all-architectures -R="identifier \"local.netscanner\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$TEAM\"" "$APP"
else
  codesign --force --sign "${IDENTITY:--}" "$APP"
  codesign --verify --deep --strict --all-architectures "$APP"
fi
echo "完成：${APP}（$(lipo -archs "$APP/Contents/MacOS/NetScanner")）"
if [ "$MODE" = --notarize ]; then
  scripts/notarize.sh "$APP"
fi

for opt in "${@:2}"; do
  case "$opt" in
    --bridge|--developer-id|--notarize) continue ;;
    --zip)
      ZIP="build/NetScanner-v$VERSION-$LABEL.zip"
      rm -f "$ZIP"
      ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
      echo "壓縮檔：$ZIP"
      ;;
    --dmg)
      DMG="build/NetScanner-v$VERSION-$LABEL.dmg"
      VOL="NetScanner $VERSION"
      [ ! -e "/Volumes/$VOL" ] || { echo "請先退出已掛載的 $VOL" >&2; exit 1; }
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
      if [ "$MODE" = --developer-id ] || [ "$MODE" = --notarize ]; then
        codesign --force --timestamp --sign "$IDENTITY" "$DMG"
        codesign --verify --strict "$DMG"
        if [ "$MODE" = --notarize ]; then scripts/notarize.sh "$DMG"; fi
      fi
      echo "磁碟映像：$DMG"
      ;;
    *) echo "不認得的選項：$opt" >&2; exit 1 ;;
  esac
done
