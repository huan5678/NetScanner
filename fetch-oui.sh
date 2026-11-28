#!/bin/bash
# 下載 IEEE 官方 MAC 廠商對照表（約 6MB）
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p Resources
curl -fL https://standards-oui.ieee.org/oui/oui.txt -o Resources/oui.txt
echo "已下載 Resources/oui.txt，重新執行 ./build-app.sh"
