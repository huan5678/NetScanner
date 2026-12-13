#!/bin/bash
# 僅在明確要求公證時執行。第二個參數可續查同一份提交，不會再次上傳。
set -euo pipefail
[[ $# -eq 1 || $# -eq 2 ]] || { echo "用法：$0 NetScanner.app|NetScanner.dmg [submission-id]" >&2; exit 2; }
target="$1"
profile="${NOTARY_PROFILE:-NetScanner}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
requirement='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "YR5U4S48F4"'
case "$target" in
  *.app) requirement="$requirement and identifier \"local.netscanner\"" ;;
  *.dmg) ;;
  *) echo "只接受 App 或 DMG" >&2; exit 2 ;;
esac
codesign --verify --strict --deep --all-architectures "-R=$requirement" "$target"
if [[ $# -eq 2 ]]; then
  submission="$2"
else
  upload="$target"
  if [[ "$target" == *.app ]]; then
    upload="$work/NetScanner.zip"
    ditto -c -k --keepParent --sequesterRsrc "$target" "$upload"
  fi
  xcrun notarytool submit "$upload" --keychain-profile "$profile" --output-format json > "$work/submission.json"
  submission=$(plutil -extract id raw "$work/submission.json")
  echo "Apple 公證提交 ID：$submission"
fi
xcrun notarytool wait "$submission" --timeout 20m --keychain-profile "$profile" --output-format json > "$work/result.json" || {
  echo "尚未取得結果，請用同一個提交 ID 續查：$submission" >&2
  exit 1
}
status=$(plutil -extract status raw "$work/result.json")
if [[ "$status" != Accepted ]]; then
  echo "Apple 公證結果 $status，請用 notarytool log 查詢 $submission" >&2
  exit 1
fi
xcrun stapler staple "$target"
xcrun stapler validate "$target"
codesign --verify --strict --deep --all-architectures "-R=$requirement" "$target"
if [[ "$target" == *.app ]]; then
  /usr/bin/syspolicy_check distribution "$target"
else
  spctl --assess --type open --context context:primary-signature "$target"
fi
