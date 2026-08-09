#!/usr/bin/env bash
# Give this machine a stable code-signing identity, so macOS stops treating every rebuild as a
# brand-new app.
#
# Why this exists
# ---------------
# TCC (the database behind Accessibility / microphone permissions) does not identify an app by its
# path. It identifies it by the app's *designated requirement*. An ad-hoc signature — `codesign -s -`,
# which is what you get with no certificate — has no certificate to name, so the requirement falls
# back to the code hash. Change one line of Swift and the hash changes, macOS concludes this is a
# different program, and every permission is gone. Worse, the old entry stays behind: System Settings
# fills up with identical "Hearo" rows and toggling the wrong one does nothing at all.
#
# With any real certificate — a free self-signed one is enough, this is not about Apple's $99 — the
# requirement becomes `identifier "…" and certificate leaf H"…"`. The certificate fingerprint does
# not change when the code does, so grants survive every rebuild.
#
# Run once:  ./Tools/setup-signing.sh
# Then:      ./build.sh          (it finds the identity on its own)
set -euo pipefail

NAME="${1:-Hearo Dev}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -qF "$NAME"; then
  echo "已经有了：$NAME —— 直接 ./build.sh 就行"
  exit 0
fi

# The private key is generated here and must not outlive this script anywhere on disk. It only
# needs to reach the keychain; the files are scratch.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/openssl.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions    = v3
prompt             = no

[dn]
CN = $NAME

[v3]
basicConstraints     = critical,CA:false
keyUsage             = critical,digitalSignature
# The one extension that matters: without codeSigning, codesign will not accept the identity.
extendedKeyUsage     = critical,codeSigning
EOF

echo "生成自签名证书…"
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/openssl.cnf" 2>/dev/null

openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -name "$NAME" -out "$WORK/id.p12" -passout pass: 2>/dev/null

# -T /usr/bin/codesign and nothing else: codesign may use this key without asking every time, and
# no other program is on the list. Deliberately not `-A`, which would hand the key to anything.
echo "导入钥匙串…"
security import "$WORK/id.p12" -k "$KEYCHAIN" -P "" -T /usr/bin/codesign >/dev/null

# This is the step that asks for your login password, in Apple's own dialog. A self-signed
# certificate has nobody vouching for it, so you are the one vouching for it.
echo "把它标记为受信任的代码签名证书（会弹一次系统密码框）…"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

if security find-identity -v -p codesigning 2>/dev/null | grep -qF "$NAME"; then
  echo
  echo "好了：$NAME"
  echo "现在跑 ./build.sh —— 之后每次重建，辅助功能和麦克风权限都不会再掉。"
  echo "第一次签名时系统会问一次「codesign 想使用密钥」，选「始终允许」。"
else
  echo
  echo "证书建好了但没被认成有效的签名身份。" >&2
  echo "多半是信任那一步被取消了。重跑一次，在密码框里点允许。" >&2
  exit 1
fi
