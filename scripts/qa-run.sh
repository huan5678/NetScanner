#!/bin/bash
# 自動跑過所有情景並截圖，給審查頁用。
# 用 -DQA 另外編一份「NetScanner QA.app」（bundle id local.netscanner.qa），
# 設定與最愛跟正式版分開，不會動到你平常用的資料。
#
# 用法：scripts/qa-run.sh            → 截圖放在 build/qa/shots/
# 結果：每個情景一張 PNG，加上 manifest.json（情景標題與預期結果）
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="$PWD/build/qa/shots"
APP="build/qa/NetScanner QA.app"

swift build -c release --arch arm64 --build-path .build-qa -Xswiftc -DQA
BIN="$(swift build -c release --arch arm64 --build-path .build-qa --show-bin-path)/NetScanner"

rm -rf "$APP" "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OUT"
cp "$BIN" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
plutil -replace CFBundleIdentifier -string local.netscanner.qa "$APP/Contents/Info.plist"
plutil -replace CFBundleName -string "NetScanner QA" "$APP/Contents/Info.plist"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
[ -f Resources/oui.txt ] && cp Resources/oui.txt "$APP/Contents/Resources/"
codesign --force --sign - "$APP"

# 每次都從乾淨的設定開始
defaults delete local.netscanner.qa >/dev/null 2>&1 || true
rm -rf "$HOME/Library/Application Support/local.netscanner.qa/MIBs"
# 模擬舊版留下的欄寬（側邊欄 250＋內容 776，當時設定欄在內容區裡），驗證新版本不會被它擠壓左側邊欄
defaults write local.netscanner.qa "NSSplitView Subview Frames SwiftUI.WindowGroup<NetScanner.ContentView>-1-AppWindow-1, SidebarNavigationSplitView" -array "0.000000, 0.000000, 250.000000, 688.000000, NO, NO" "251.000000, 0.000000, 776.000000, 688.000000, NO, NO"
defaults write local.netscanner.qa "NSWindow Frame SwiftUI.WindowGroup<NetScanner.ContentView>-1-AppWindow-1" "114 135 1027 688 0 0 2048 1121 "

# 本機測試用 SNMP agent（macOS 內建 snmpd），給「SNMP Walk 大量結果」情景用
SNMP_DIR=$(mktemp -d)
printf 'rocommunity public 127.0.0.1\n' > "$SNMP_DIR/snmpd.conf"
/usr/sbin/snmpd -f -C -Lf /dev/null -c "$SNMP_DIR/snmpd.conf" udp:127.0.0.1:16161 &
SNMPD_PID=$!
trap 'kill $SNMPD_PID 2>/dev/null; rm -rf "$SNMP_DIR"' EXIT
export NETSCAN_QA_SNMP_PORT=16161

# 本機測試用 Modbus 伺服器（數值會變），給「Modbus 輪詢」情景用
python3 -I "$(dirname "$0")/qa-modbus.py" 15020 &
MODBUS_PID=$!
trap 'kill $SNMPD_PID $MODBUS_PID 2>/dev/null; rm -rf "$SNMP_DIR"' EXIT
export NETSCAN_QA_MODBUS_PORT=15020

run() {   # run <語言> <檔名前綴> [只跑這些情景]
  pkill -f "NetScanner QA.app/Contents/MacOS/NetScanner" 2>/dev/null || true
  NETSCAN_QA_DIR="$OUT" NETSCAN_QA_PREFIX="$2" NETSCAN_QA_ONLY="${3:-}" \
    "$APP/Contents/MacOS/NetScanner" -AppleLanguages "($1)" >"$OUT/${2}log.txt" 2>&1 &
  local pid=$!
  # 最多等 3 分鐘
  for _ in $(seq 1 180); do kill -0 $pid 2>/dev/null || break; sleep 1; done
  kill $pid 2>/dev/null || true
}

run zh-Hant "" "${QA_ONLY:-}"
# 英文介面另外跑：QA_EN=1 scripts/qa-run.sh
if [ -n "${QA_EN:-}" ]; then
  defaults delete local.netscanner.qa >/dev/null 2>&1 || true
  run en "en-" "03b-cidr-host-bits,04-scanning,05-results,05b-new-devices,06-host-ports,10-snmp-sheet-v3,11-modbus,13b-snmp-large,13c-mib,13d-connect-sheet,13e-manual-host,14-favorites,15-local,16-routes,16b-route-profiles,16c-route-profile-confirm,16d-route-auto,18-wake,19a-quality-empty,19b-quality,19c-quality-narrow,20a-modbus-poll,20b-modbus-trend,21a-modbus-labels,21b-modbus-labels-read,22a-trace-live,22b-trace-demo,23a-traffic-live,23b-traffic-demo,24a-device-list,24b-device-editor,24c-device-narrow,24d-device-host,24e-device-host-editor,25a-decode,25b-decode-wide,25c-decode-narrow,25d-decode-end,27a-snapshots,27b-history,27c-snapshots-narrow,27d-snapshot-partial,27e-snapshot-save,28a-panel,28b-calibrate,28c-panel-narrow,28d-attention,28e-unmapped,29a-templates,29b-templates-narrow,30a-path,30b-unknown,30c-dns,31a-history,31b-events,31c-menu,31d-narrow,31e-settings,32a-report,32b-report-narrow,32c-redaction,34a-window,34b-window-narrow,33a-readonly,33b-temporary,33c-offline,35a-trends,35b-stale,35c-review,36a-project,36b-missing,36c-project-narrow,37a-revisions,37b-photos,37c-revision-narrow,38a-replay,38b-manifest,38c-replay-narrow,39a-groups,39b-windows,39c-groups-narrow,39d-menu,40a-assets,40b-design,40c-identity-narrow,41a-ipam,41b-addresses,41c-ipam-narrow,42a-metrics,42b-poe,42c-metrics-narrow,43a-map,43b-changes,43c-map-narrow,43d-large,44a-dual,44b-history,44c-narrow,44d-redacted,45a-overview,45b-empty,45c-narrow,45d-pinned,46a-labels,46b-lookup,46c-narrow,47a-simulation,47b-gap,47c-narrow,48a-time,48b-unsynced,48c-narrow,49a-tls,49b-mismatch,49c-narrow,50a-http,50b-dns,50c-narrow,51a-alerts,51b-snooze,51c-narrow,51d-rules,52a-wifi,52b-unavailable,52c-narrow,52d-no-adapter,53a-review,53b-case,53c-narrow,53d-pdf,54a-routines,54b-template,54c-narrow,54d-compare,55a-rack,55b-trace,55c-narrow,55d-changes,56a-delivery,56b-masks,56c-narrow,56d-rack,56e-photos,56f-cover,26a-sites,26b-sites-switched,26c-sites-restored"
fi

# 審查頁用的縮小版（寬 1600 的 JPEG）與 manifest
WEB="$PWD/build/qa/web/shots"
rm -rf "$WEB" && mkdir -p "$WEB"
for f in "$OUT"/*.png; do sips -s format jpeg -s formatOptions 80 -Z 1600 "$f" --out "$WEB/$(basename "${f%.png}").jpg" >/dev/null; done
cp "$OUT"/*manifest.json "$WEB/"

ls "$OUT"
echo "完成：$OUT（審查頁用的檔案在 $WEB）"
