#!/bin/bash
# Builds Hearo.app with swiftc directly — no Xcode project, no package manager, no
# third-party dependencies. ~20s cold for one architecture.
#
#   ./build.sh                 -> build/Hearo.app (this Mac's architecture)
#   ./build.sh --universal     -> arm64 + x86_64 in one bundle
#   ./build.sh --zip           -> also build/Hearo-<version>-macos.zip
#   ./build.sh --install       -> also copy to /Applications and relaunch
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Hearo"
BUNDLE_ID="com.henryzhang.hearo"
VERSION="0.1.0"
MIN_MACOS="14.0"

INSTALL=0
UNIVERSAL=0
MAKE_ZIP=0
for arg in "$@"; do
  case "$arg" in
    --install)   INSTALL=1 ;;
    --universal) UNIVERSAL=1 ;;
    --zip)       MAKE_ZIP=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

APP="build/$APP_NAME.app"
BIN="$APP/Contents/MacOS/$APP_NAME"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>              <string>$APP_NAME</string>
  <key>CFBundleDisplayName</key>       <string>$APP_NAME</string>
  <key>CFBundleExecutable</key>        <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>        <string>$BUNDLE_ID</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key>           <string>$VERSION</string>
  <key>CFBundlePackageType</key>       <string>APPL</string>
  <key>CFBundleIconFile</key>          <string>AppIcon</string>
  <key>LSMinimumSystemVersion</key>    <string>$MIN_MACOS</string>
  <key>LSApplicationCategoryType</key> <string>public.app-category.productivity</string>
  <!-- Menu-bar app: no dock icon, no app switcher entry. -->
  <key>LSUIElement</key>               <true/>
  <!-- A windowless accessory app looks idle to the system; without these macOS is free to
       reap it, which silently kills the global hotkey. -->
  <key>NSSupportsAutomaticTermination</key> <false/>
  <key>NSSupportsSuddenTermination</key>    <false/>
  <key>NSMicrophoneUsageDescription</key>
  <string>$APP_NAME 需要麦克风来把你说的话实时转成文字。</string>
  <key>NSHighResolutionCapable</key>   <true/>
</dict>
</plist>
PLIST

[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The Live2D page is ours and belongs in the bundle. The runtime and the characters it loads are
# downloaded per-machine by Tools/fetch-live2d.sh and deliberately are not here.
[[ -d Resources/live2d ]] && cp -R Resources/live2d "$APP/Contents/Resources/live2d"

SOURCES=$(find Sources -name '*.swift' | sort)
FRAMEWORKS=(-framework AppKit -framework SwiftUI -framework AVFoundation
            -framework Carbon -framework ApplicationServices -framework Security)

compile() { # compile <arch-triple> <output>
  # shellcheck disable=SC2086
  swiftc -O -whole-module-optimization -target "$1" "${FRAMEWORKS[@]}" $SOURCES -o "$2"
}

if [[ $UNIVERSAL == 1 ]]; then
  echo "compiling (arm64 + x86_64)…"
  compile "arm64-apple-macos$MIN_MACOS"  "build/.$APP_NAME-arm64"
  compile "x86_64-apple-macos$MIN_MACOS" "build/.$APP_NAME-x86_64"
  lipo -create "build/.$APP_NAME-arm64" "build/.$APP_NAME-x86_64" -output "$BIN"
  rm -f "build/.$APP_NAME-arm64" "build/.$APP_NAME-x86_64"
else
  echo "compiling ($(uname -m))…"
  compile "$(uname -m)-apple-macos$MIN_MACOS" "$BIN"
fi

# Ad-hoc ("-") is the default and the minimum for TCC to track the app at all, but its
# designated requirement is the code hash, so every rebuild looks like a different app and
# mic / Accessibility grants reset. Set CODESIGN_IDENTITY to any real identity — a free
# self-signed cert is enough — and those grants survive rebuilds. See README.
IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  # Pick up a stable identity if the machine has one, rather than making every developer remember
  # to export a variable. Tools/setup-signing.sh creates it; without it we fall back to ad-hoc and
  # say what that costs, because "your permissions reset again" is otherwise unexplainable.
  # By SHA-1 fingerprint, not by name. Importing a PKCS12 and then trusting the certificate leaves
  # two identically-named certificates in the keychain, and codesign refuses a name that matches
  # more than one: `Hearo Dev: ambiguous (matches "Hearo Dev" and "Hearo Dev")`. The fingerprint is
  # unambiguous by construction, so nothing has to be deleted from anyone's keychain to fix it.
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/"Hearo Dev"/ { print $2; exit }')"
fi
IDENTITY="${IDENTITY:--}"
if codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP" >/dev/null 2>&1; then
  if [[ "$IDENTITY" != "-" ]]; then
    echo "signed with: $IDENTITY"
    # Printed rather than promised: this line is what TCC actually matches on, and it must not
    # mention cdhash. If it does, grants will reset on the next rebuild and you want to know now.
    echo "  requirement: $(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')"
  else
    echo "ad-hoc signed — 权限每次重建都会掉。跑一次 ./Tools/setup-signing.sh 可以根治。"
  fi
else
  echo "warning: codesign failed with identity '$IDENTITY'; permissions may not stick"
fi

echo "built $APP  ($(lipo -archs "$BIN"))"
"$BIN" --version

if [[ $MAKE_ZIP == 1 ]]; then
  ZIP="build/$APP_NAME-$VERSION-macos.zip"
  rm -f "$ZIP"
  # ditto rather than zip: preserves the bundle's symlinks and signature.
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
  echo "packaged $ZIP"
fi

if [[ $INSTALL == 1 ]]; then
  pkill -x "$APP_NAME" 2>/dev/null || true
  sleep 0.4
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/$APP_NAME.app"
  echo "installed to /Applications/$APP_NAME.app"
  open "/Applications/$APP_NAME.app"
fi
