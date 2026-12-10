#!/bin/bash
# Produces the artifacts other people download: a signed, notarized, stapled .pkg and .zip.
#
#   ./release.sh              -> build/Hearo-<version>.pkg + build/Hearo-<version>-macos.zip
#   ./release.sh --no-notarize -> sign only, skip the round trip to Apple (fast iteration)
#
# What each step buys you, because skipping any one of them fails differently:
#
#   universal build   both Intel and Apple Silicon from one download
#   Developer ID      Gatekeeper knows who made it; also a designated requirement that does not
#                     change on rebuild, so users keep their permissions across updates
#   hardened runtime  a hard requirement for notarization
#   notarization      without it macOS 15+ refuses to open the app at all, and unlike older
#                     releases there is no Control-click bypass left — the user has to go to
#                     System Settings and click "Open Anyway"
#   stapling          attaches the notarization ticket to the file, so a first launch works
#                     offline instead of waiting on a Gatekeeper network check
#
# Credentials are never read from arguments or from this file. Local runs use a keychain
# profile created once with:
#
#   xcrun notarytool store-credentials hearo-notary \
#     --apple-id you@example.com --team-id <TEAM_ID> --password <app-specific-password>
#
# CI uses an App Store Connect API key instead (see .github/workflows/build.yml).
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Hearo"
BUNDLE_ID="com.henryzhang.hearo"
VERSION="0.1.0"
APP="build/$APP_NAME.app"
PKG="build/$APP_NAME-$VERSION.pkg"
ZIP="build/$APP_NAME-$VERSION-macos.zip"

NOTARIZE=1
for arg in "$@"; do
  case "$arg" in
    --no-notarize) NOTARIZE=0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

die() { echo "error: $*" >&2; exit 1; }

# --- identities ---------------------------------------------------------------------------

APP_IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | sed -n 's/.*"\(Developer ID Application:.*\)"/\1/p' | head -1)}"
PKG_IDENTITY="${PRODUCTSIGN_IDENTITY:-$(security find-identity -v 2>/dev/null \
  | sed -n 's/.*"\(Developer ID Installer:.*\)"/\1/p' | head -1)}"

[[ -n "$APP_IDENTITY" ]] || die "no 'Developer ID Application' certificate in the keychain.
       Create one at https://developer.apple.com/account/resources/certificates
       (or Xcode → Settings → Accounts → Manage Certificates → +), then run this again."
[[ -n "$PKG_IDENTITY" ]] || die "no 'Developer ID Installer' certificate in the keychain.
       It is a separate certificate from the Application one — create it in the same place."

echo "app installer identity: $APP_IDENTITY"
echo "pkg installer identity: $PKG_IDENTITY"

# --- build + sign -------------------------------------------------------------------------

CODESIGN_IDENTITY="$APP_IDENTITY" ./build.sh --universal

codesign --verify --strict --verbose=2 "$APP" >/dev/null 2>&1 \
  || die "the signed app does not verify"
codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q audio-input \
  || die "the microphone entitlement is missing — the hardened runtime would mute the app"

# --- notarize the app, then staple it -------------------------------------------------------

notarize() { # notarize <file>
  if [[ -n "${NOTARY_KEY_PATH:-}" ]]; then
    xcrun notarytool submit "$1" --wait \
      --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER"
  else
    xcrun notarytool submit "$1" --wait --keychain-profile "${NOTARY_PROFILE:-hearo-notary}"
  fi
}

if [[ $NOTARIZE == 1 ]]; then
  # notarytool takes an archive, never a bare .app — but the ticket staples onto the .app.
  rm -f build/.notarize.zip
  ditto -c -k --sequesterRsrc --keepParent "$APP" build/.notarize.zip
  echo "notarizing the app…"
  notarize build/.notarize.zip
  rm -f build/.notarize.zip
  xcrun stapler staple "$APP"
fi

rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
echo "packaged $ZIP"

# --- pkg ------------------------------------------------------------------------------------

# --install-location rather than a payload path: this puts Hearo.app straight into
# /Applications, which is the whole point of shipping a .pkg instead of a "drag me" disk image.
rm -f "$PKG" build/.component.pkg
pkgbuild --component "$APP" --install-location /Applications \
  --identifier "$BUNDLE_ID.pkg" --version "$VERSION" build/.component.pkg >/dev/null
productsign --sign "$PKG_IDENTITY" --timestamp build/.component.pkg "$PKG" >/dev/null
rm -f build/.component.pkg

if [[ $NOTARIZE == 1 ]]; then
  echo "notarizing the installer…"
  notarize "$PKG"
  xcrun stapler staple "$PKG"
fi

# --- dmg ------------------------------------------------------------------------------------

# The app inside is already signed and stapled; the image itself gets a signature too so the
# download is checked as one piece.
DMG="build/$APP_NAME-$VERSION.dmg"
Tools/make-dmg.sh "$APP" "$DMG"
codesign --sign "$APP_IDENTITY" --timestamp "$DMG"
if [[ $NOTARIZE == 1 ]]; then
  echo "notarizing the disk image…"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
fi

# --- prove it ---------------------------------------------------------------------------------

echo
echo "=== what a user's Mac will see ==="
spctl --assess --type execute --verbose=2 "$APP" 2>&1 | sed 's/^/  app: /'
spctl --assess --type install  --verbose=2 "$PKG" 2>&1 | sed 's/^/  pkg: /'
  # Unanchored: a derived requirement (what a Developer ID build has) prints as "# designated".
codesign -d -r- "$APP" 2>/dev/null | grep 'designated =>' | sed 's/^/  requirement: /'
if [[ $NOTARIZE == 1 ]]; then
  xcrun stapler validate "$PKG" 2>&1 | sed 's/^/  staple: /'
fi
echo
echo "built $PKG"
