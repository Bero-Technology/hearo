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

# A throwaway transport password for a file that exists for the next two lines. An *empty* one
# reads back as "MAC verification failed (wrong password?)" on macOS, which is a real trap: the
# message blames the password you did not set.
PASS="$(openssl rand -hex 16)"

P12=(-export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME"
     -out "$WORK/id.p12" -passout "pass:$PASS")
# OpenSSL 3 packs PKCS12 with AES-256 + SHA-256 by default and macOS's security(1) cannot open it —
# same "MAC verification failed" for a completely different reason. Homebrew's openssl is usually
# first on PATH, so this is the common case rather than the edge case. LibreSSL (/usr/bin/openssl)
# has no -legacy flag and already writes the old format.
if openssl pkcs12 -help 2>&1 | grep -q -- "-legacy"; then
  P12+=(-legacy)
fi
openssl pkcs12 "${P12[@]}" 2>/dev/null

# -T /usr/bin/codesign and nothing else: codesign may use this key without asking every time, and
# no other program is on the list. Deliberately not `-A`, which would hand the key to anything.
echo "导入钥匙串…"
if ! security import "$WORK/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null 2>&1; then
  # Last resort: hand the key and the certificate over separately. The keychain pairs them itself
  # by public key, so the identity still comes out whole — no container, nothing to misread.
  echo "  PKCS12 走不通，改成分别导入密钥和证书…"
  security import "$WORK/key.pem"  -k "$KEYCHAIN" -T /usr/bin/codesign >/dev/null
  security import "$WORK/cert.pem" -k "$KEYCHAIN" -T /usr/bin/codesign >/dev/null
fi

# This is the step that asks for your login password, in Apple's own dialog. A self-signed
# certificate has nobody vouching for it, so you are the one vouching for it.
echo "把它标记为受信任的代码签名证书（会弹一次系统密码框）…"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

FINGERPRINT="$(security find-identity -v -p codesigning 2>/dev/null | awk -v n="\"$NAME\"" '$0 ~ n { print $2; exit }')"
if [[ -n "$FINGERPRINT" ]]; then
  echo
  echo "好了：$NAME"
  echo "指纹：$FINGERPRINT"
  # Two identically-named certificates end up in the keychain — one from the PKCS12 import, one
  # added by add-trusted-cert — and codesign refuses an ambiguous name. Rather than deleting things
  # out of someone's keychain, build.sh signs by fingerprint, which cannot be ambiguous.
  echo "（钥匙串里会有两张同名证书，这是正常的；build.sh 按指纹签，不受影响）"
  echo "现在跑 ./build.sh —— 之后每次重建，辅助功能和麦克风权限都不会再掉。"
  echo "第一次签名时系统会问一次「codesign 想使用密钥」，选「始终允许」。"
else
  echo
  echo "证书建好了，但没被认成有效的签名身份——也就是信任那一步没生效。" >&2
  echo "先重跑一次，在密码框里点允许。还是不行的话，这台机器要求管理员域：" >&2
  echo "  sudo security add-trusted-cert -d -r trustRoot -p codeSign \\" >&2
  echo "       -k /Library/Keychains/System.keychain <证书>" >&2
  echo "（证书已经在你的登录钥匙串里，钥匙串访问里搜 \"$NAME\" 导出即可）" >&2
  exit 1
fi
