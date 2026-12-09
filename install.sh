#!/bin/bash
# Install or update Hearo. Run it again any time; it always lands on the latest release.
#
#   curl -fsSL https://github.com/Bero-Technology/hearo/releases/latest/download/install.sh | bash
#
# Downloads the latest prebuilt app (arm64 + x86_64) from GitHub Releases, checks its SHA-256
# against the release's latest.json, and puts it in /Applications. No Xcode needed.
#
# curl, unlike a browser, does not mark what it downloads as quarantined, so Gatekeeper never
# gets involved: no "unidentified developer" dialog, no trip to System Settings.
#
#   bash install.sh --from-source     compile this source folder (or a fresh clone) instead
#
# After this, Hearo keeps itself up to date (设置 → 自动更新到最新版本).
set -euo pipefail

REPO="${HEARO_REPO:-Bero-Technology/hearo}"
LATEST="https://github.com/$REPO/releases/latest/download"
DEST="${HEARO_DEST:-/Applications/Hearo.app}"

bold() { printf '\n\033[1m==>\033[0m %s\n' "$*"; }
die()  { printf '\n\033[31m×\033[0m %s\n\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "Hearo only runs on macOS."
macos=$(sw_vers -productVersion)
[[ "${macos%%.*}" -ge 14 ]] || die "Hearo needs macOS 14 or newer. This Mac is on $macos."

FROM_SOURCE=0
for arg in "$@"; do
  case "$arg" in
    --from-source) FROM_SOURCE=1 ;;
    *) die "unknown option: $arg" ;;
  esac
done

finish() {
  cat <<'DONE'

==> Done. Hearo is the waveform icon in your menu bar — no Dock icon, no window.

    What it needs:
      1. The Codex app, signed in with your ChatGPT account (https://openai.com/codex).
         Hearo transcribes with that login; it has no API key of its own.
      2. Two permissions, asked for on first use:
           microphone     required
           accessibility  so the text lands at your cursor instead of on the clipboard

    Then hold ⌘` and talk. Let go and the words appear wherever you were typing.
    (⌘` is normally macOS's "switch windows in this app"; pick another key in 设置, ⌘,)
DONE
}

# --- from source -----------------------------------------------------------------------------

if [[ $FROM_SOURCE == 1 ]]; then
  SELF="${BASH_SOURCE[0]:-}"
  SRC=""
  if [[ -n "$SELF" ]]; then
    candidate=$(cd "$(dirname "$SELF")" && pwd)
    [[ -f "$candidate/build.sh" && -d "$candidate/Sources" ]] && SRC="$candidate"
  fi
  if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
    xcode-select --install >/dev/null 2>&1 || true
    die "Building from source needs the Xcode Command Line Tools. Install them (a dialog should be open) and run this again."
  fi
  if [[ -z "$SRC" ]]; then
    SRC="${HEARO_SRC:-$HOME/.local/share/hearo}"
    if [[ -d "$SRC/.git" ]]; then
      git -C "$SRC" fetch --quiet origin main && git -C "$SRC" reset --hard --quiet origin/main
    else
      rm -rf "$SRC" && mkdir -p "$(dirname "$SRC")"
      git clone --quiet --depth 1 "https://github.com/$REPO.git" "$SRC"
    fi
  fi
  xattr -dr com.apple.quarantine "$SRC" 2>/dev/null || true
  bold "Compiling and installing (about 20 seconds)"
  bash "$SRC/build.sh" --install
  finish
  exit 0
fi

# --- prebuilt release ------------------------------------------------------------------------

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

bold "Finding the latest release"
curl -fsSL "$LATEST/latest.json" -o "$WORK/latest.json" || die "Could not reach $LATEST/latest.json"
# plutil reads JSON, and it ships with every Mac — no python, no jq.
VERSION=$(plutil -extract version raw -o - "$WORK/latest.json")
ZIP_URL=$(plutil -extract zip raw -o - "$WORK/latest.json")
SHA=$(plutil -extract sha256 raw -o - "$WORK/latest.json")

if [[ -d "$DEST" ]]; then
  current=$(defaults read "$DEST/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "?")
  echo "    installed: $current   latest: $VERSION"
fi

bold "Downloading Hearo $VERSION"
curl -fL --progress-bar "$ZIP_URL" -o "$WORK/Hearo.zip"
actual=$(shasum -a 256 "$WORK/Hearo.zip" | cut -d' ' -f1)
[[ "$actual" == "$SHA" ]] || die "The download does not match its checksum. Nothing was installed."
ditto -x -k "$WORK/Hearo.zip" "$WORK/unpacked"
codesign --verify --deep --strict "$WORK/unpacked/Hearo.app" || die "The app's signature does not verify. Nothing was installed."

bold "Installing to /Applications"
osascript -e 'quit app id "com.henryzhang.hearo"' >/dev/null 2>&1 || true
pkill -x Hearo 2>/dev/null || true
SUDO=""
[[ -w /Applications && ( ! -e "$DEST" || -w "$DEST" ) ]] || SUDO="sudo"
[[ -n "$SUDO" ]] && echo "    /Applications needs your password to write to."
$SUDO rm -rf "$DEST"
$SUDO ditto "$WORK/unpacked/Hearo.app" "$DEST"
# Owned by you, so it can update itself later without asking for a password.
[[ -n "$SUDO" ]] && sudo chown -R "$(id -un)":staff "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
open "$DEST"

finish
