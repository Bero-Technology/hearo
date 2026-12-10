#!/bin/bash
# Wraps an app in the usual drag-to-install disk image: the app beside an Applications shortcut.
#   Tools/make-dmg.sh build/Hearo.app build/Hearo-1.2.3.dmg
set -euo pipefail
APP="$1"; OUT="$2"
NAME=$(basename "$APP" .app)
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/$NAME.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$OUT"
hdiutil create -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$OUT" >/dev/null
echo "packaged $OUT"
