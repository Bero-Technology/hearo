#!/bin/bash
# Builds Quill.app with swiftc directly — no Xcode project, no package manager, no
# third-party dependencies. Takes ~20s cold.
#
#   ./build.sh            -> build/Quill.app
#   ./build.sh --install  -> also copy to /Applications and relaunch
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Quill"
BUNDLE_ID="com.henryzhang.quill"
VERSION="0.1.0"
MIN_MACOS="14.0"

INSTALL=0
[[ "${1:-}" == "--install" ]] && INSTALL=1

APP="build/$APP_NAME.app"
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

if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

echo "compiling…"
# shellcheck disable=SC2046
swiftc \
  -O -whole-module-optimization \
  -target "arm64-apple-macos$MIN_MACOS" \
  -framework AppKit -framework SwiftUI -framework AVFoundation \
  -framework Carbon -framework ApplicationServices \
  $(find Sources -name '*.swift' | sort) \
  -o "$APP/Contents/MacOS/$APP_NAME"

# Ad-hoc signature: enough for TCC (mic / Accessibility) to track the app at all.
codesign --force --sign - --identifier "$BUNDLE_ID" "$APP" >/dev/null 2>&1 || \
  echo "warning: codesign failed; permissions may not stick"

echo "built $APP"

if [[ $INSTALL == 1 ]]; then
  pkill -x "$APP_NAME" 2>/dev/null || true
  sleep 0.4
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/$APP_NAME.app"
  echo "installed to /Applications/$APP_NAME.app"
  open "/Applications/$APP_NAME.app"
fi
