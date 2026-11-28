#!/bin/bash
# 建立本機用的程式碼簽章身分「NetScanner Local Signing」（自簽憑證，只給這台 Mac 用）。
# 之後 build-app.sh 會自動用它簽章：每次重新打包都是同一個簽章，
# macOS 的區域網路權限、鑰匙圈存取不用重新允許。
#
# 會做的事：
#   1. 用 openssl 產生一組金鑰與自簽憑證（用途限定程式碼簽章，有效 10 年）
#   2. 匯入你的「登入」鑰匙圈，並允許 codesign 使用這把金鑰
#   3. 把這張憑證設為「程式碼簽章」可信任（只限你這個使用者；macOS 會要你輸入密碼確認）
# 不需要 Apple 開發者帳號。要移除：在「鑰匙圈存取」刪除「NetScanner Local Signing」。
set -euo pipefail

NAME="NetScanner Local Signing"
if security find-identity -v -p codesigning | grep -q "\"$NAME\""; then
  echo "已經有「$NAME」，不用再建立。"
  exit 0
fi

DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT
PASS=$(openssl rand -hex 16)   # 只用來包 .p12，匯入後就丟掉

cat > "$DIR/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$DIR/cert.cnf" \
  -keyout "$DIR/key.pem" -out "$DIR/cert.pem" 2>/dev/null
openssl pkcs12 -export -legacy -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" \
  -passout "pass:$PASS" -out "$DIR/id.p12" 2>/dev/null || \
openssl pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" \
  -passout "pass:$PASS" -out "$DIR/id.p12"

KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
security import "$DIR/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$DIR/cert.pem"

security find-identity -v -p codesigning | grep "\"$NAME\"" && echo "完成：之後執行 ./build-app.sh 會自動用「$NAME」簽章。"
