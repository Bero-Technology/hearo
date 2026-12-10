#!/bin/bash
# Builds Hearo.app with swiftc directly — no Xcode project, no package manager, no
# third-party dependencies. ~20s cold for one architecture.
#
#   ./build.sh                 -> build/Hearo.app (this Mac's architecture)
#   ./build.sh --universal     -> arm64 + x86_64 in one bundle
#   ./build.sh --zip           -> also build/Hearo-<version>-macos.zip
#   ./build.sh --pkg           -> also build/Hearo-<version>.pkg (double-click installer)
#   ./build.sh --dmg           -> also build/Hearo-<version>.dmg (drag to Applications)
#   HEARO_VERSION=1.2.3 ./build.sh ...   stamps that version (CI passes the release tag)
#   ./build.sh --install       -> also copy to /Applications and relaunch
#   ./build.sh --install --reset-tcc
#                              -> also clear the stale Accessibility grant (ad-hoc builds)
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Hearo"
BUNDLE_ID="com.henryzhang.hearo"
VERSION="${HEARO_VERSION:-0.1.0}"
VERSION="${VERSION#v}"
MIN_MACOS="14.0"

INSTALL=0
UNIVERSAL=0
MAKE_ZIP=0
MAKE_PKG=0
MAKE_DMG=0
RESET_TCC=0
for arg in "$@"; do
  case "$arg" in
    --install)   INSTALL=1 ;;
    --universal) UNIVERSAL=1 ;;
    --zip)       MAKE_ZIP=1 ;;
    --pkg)       MAKE_PKG=1 ;;
    --dmg)       MAKE_DMG=1 ;;
    --reset-tcc) RESET_TCC=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

# Whether an install already exists decides whether a rebuild is about to break its permissions.
HAD_PREVIOUS_INSTALL=0
[[ -d "/Applications/$APP_NAME.app" ]] && HAD_PREVIOUS_INSTALL=1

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
            -framework Carbon -framework ApplicationServices -framework Security
            -framework CoreAudio)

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

# Signing, and the one line in this script that decides whether permissions survive a rebuild.
#
# macOS pins every TCC grant (Accessibility, microphone) to the app's *designated requirement*.
# Left to itself, an ad-hoc signature designates `cdhash H"…"` — the code hash — so a rebuild is a
# different app as far as the system is concerned, and every grant the old one had is dead.
# Silently: the path and the bundle ID did not change, so System Settings goes on showing the
# checkbox ticked while the app sees no permission at all.
#
# Two ways out, best available wins:
#
#   * A real identity. Its default requirement is already "this bundle ID, signed by this
#     certificate" — stable across rebuilds *and*, unlike an identifier-only requirement, not
#     satisfiable by anything else that claims the same bundle ID. Tools/setup-signing.sh makes a
#     free self-signed one; a Developer ID works too.
#
#   * Failing that, ad-hoc with the requirement pinned to the bundle ID. Weaker — anything
#     claiming the id satisfies it — but it is what someone who has not run setup-signing.sh
#     actually needs, and it costs nothing. Verified: an app built from different sources still
#     satisfies `identifier "…"`, and fails `cdhash H"…"`.
#
# `CODESIGN_IDENTITY=-` forces ad-hoc.
IDENTITY="${CODESIGN_IDENTITY-}"
if [[ -z "$IDENTITY" ]]; then
  # By SHA-1 fingerprint, not by name. Importing a PKCS12 and then trusting the certificate leaves
  # two identically-named certificates in the keychain, and codesign refuses a name matching more
  # than one: `Hearo Dev: ambiguous (matches "Hearo Dev" and "Hearo Dev")`. A fingerprint is
  # unambiguous by construction, so nothing has to be deleted from anyone's keychain to fix it.
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/"Hearo Dev"/ { print $2; exit }')"
fi
if [[ -z "$IDENTITY" ]]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application:.*\)"/\1/p' | head -1)
fi
IDENTITY="${IDENTITY:--}"

SIGN_ARGS=(--force --identifier "$BUNDLE_ID" --sign "$IDENTITY")
if [[ "$IDENTITY" == "-" ]]; then
  # Ad-hoc: no timestamp server, no hardened runtime — just the stable requirement.
  SIGN_ARGS+=(-r="designated => identifier \"$BUNDLE_ID\"")
else
  # Notarization requires a secure timestamp and the hardened runtime. The microphone
  # entitlement goes with the latter — see the entitlements file for why leaving it out gives
  # you a build that launches happily and then records silence.
  SIGN_ARGS+=(--timestamp --options runtime --entitlements Resources/Hearo.entitlements)
fi

if codesign "${SIGN_ARGS[@]}" "$APP" >/dev/null 2>&1; then
  if [[ "$IDENTITY" == "-" ]]; then
    echo "signed ad-hoc, requirement pinned to $BUNDLE_ID (permissions survive rebuilds)"
  else
    echo "signed with: $IDENTITY"
    # Printed rather than promised: this is what TCC actually matches on, and it must not mention
    # cdhash. If it does, grants reset on the next rebuild and you want to know now, not then.
    echo "  requirement: $(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')"
  fi
else
  echo "warning: codesign failed with identity '$IDENTITY'; permissions will not stick"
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

if [[ $MAKE_PKG == 1 ]]; then
  PKG="build/$APP_NAME-$VERSION.pkg"
  PKGROOT=$(mktemp -d)
  ditto "$APP" "$PKGROOT/$APP_NAME.app"
  # Not relocatable: otherwise Installer "updates" whichever copy of the bundle ID it finds first,
  # which may be a dev build in someone's build/ folder.
  pkgbuild --analyze --root "$PKGROOT" "$PKGROOT.plist" >/dev/null
  plutil -replace 0.BundleIsRelocatable -bool NO "$PKGROOT.plist"
  pkgbuild --root "$PKGROOT" --component-plist "$PKGROOT.plist" \
    --scripts Resources/pkg-scripts --identifier "$BUNDLE_ID.pkg" --version "$VERSION" \
    --install-location /Applications "$PKG" >/dev/null
  rm -rf "$PKGROOT" "$PKGROOT.plist"
  echo "packaged $PKG"
fi

if [[ $MAKE_DMG == 1 ]]; then
  Tools/make-dmg.sh "$APP" "build/$APP_NAME-$VERSION.dmg"
fi

if [[ $INSTALL == 1 ]]; then
  # What the outgoing install pinned its permissions to, read before it is replaced. A
  # requirement containing `cdhash` belongs to a build signed before this script pinned the
  # identifier — every grant it holds is bound to a code hash we are about to remove, so it is
  # already unusable and the record left in System Settings is worse than nothing: it looks
  # granted and behaves denied.
  PREVIOUS_REQUIREMENT=""
  if [[ $HAD_PREVIOUS_INSTALL == 1 ]]; then
    PREVIOUS_REQUIREMENT=$(codesign -d -r- "/Applications/$APP_NAME.app" 2>/dev/null || true)
  fi

  pkill -x "$APP_NAME" 2>/dev/null || true
  sleep 0.4
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/$APP_NAME.app"
  echo "installed to /Applications/$APP_NAME.app"

  STALE_GRANT=0
  [[ "$PREVIOUS_REQUIREMENT" == *cdhash* ]] && STALE_GRANT=1

  if [[ $STALE_GRANT == 1 || $RESET_TCC == 1 ]]; then
    if [[ $STALE_GRANT == 1 ]]; then
      echo "the previous install pinned its permissions to a code hash — that grant cannot work"
    fi
    # Removing a record that provably cannot authorise anything is a repair, not a loss: macOS
    # simply asks again. Toggling the stale checkbox in System Settings often does not rewrite
    # the requirement, which is why this is the reliable way out.
    if tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1; then
      echo "cleared it — macOS will ask again the first time Hearo inserts text"
    else
      echo "warning: could not clear it; remove Hearo from System Settings →"
      echo "         Privacy & Security → Accessibility by hand, then add it again"
    fi
  fi

  open "/Applications/$APP_NAME.app"
fi
