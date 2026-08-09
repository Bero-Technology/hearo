#!/bin/bash
# One command, two ways in — whichever one you have, it is the same script.
#
#   from a source folder   bash install.sh
#                          builds the folder it is sitting in. No network, no GitHub account,
#                          nothing to clone. This is the path for a zip someone sent you.
#
#   from the internet      curl -fsSL https://raw.githubusercontent.com/Henry8772/hearo/main/install.sh | bash
#                          clones first, then does the same thing. Needs the repo to be public
#                          (or your git credentials to reach it).
#
# It compiles on your machine on purpose. A locally built app never picks up the quarantine
# attribute, so Gatekeeper never gets involved — no "damaged app" dialog, and no trip to System
# Settings to click "Open Anyway", which since macOS 15 is the only bypass left.
set -euo pipefail

REPO_URL="${HEARO_REPO:-https://github.com/Henry8772/hearo.git}"
BRANCH="${HEARO_BRANCH:-main}"

bold() { printf '\n\033[1m==>\033[0m %s\n' "$*"; }
die()  { printf '\n\033[31m×\033[0m %s\n\n' "$*" >&2; exit 1; }

# --- which mode? -----------------------------------------------------------------------------

# Piped through `bash`, BASH_SOURCE is empty and there is nothing on disk to build. Sitting in a
# source folder, it is this file's path — and its neighbours are what we compile.
SELF="${BASH_SOURCE[0]:-}"
SRC=""
if [[ -n "$SELF" ]]; then
  candidate=$(cd "$(dirname "$SELF")" && pwd)
  [[ -f "$candidate/build.sh" && -d "$candidate/Sources" ]] && SRC="$candidate"
fi

# --- preflight --------------------------------------------------------------------------------

[[ "$(uname -s)" == "Darwin" ]] || die "This only runs on macOS."

version=$(sw_vers -productVersion)
[[ "${version%%.*}" -ge 14 ]] || die "Hearo needs macOS 14 or newer. This Mac is on $version."

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
  bold "The Xcode Command Line Tools are missing"
  cat <<'CLT'
    A system dialog should be opening now. Click Install and let it finish — it is a large
    download, so give it ten minutes or so. Then run this command again.

    If no dialog appeared, run this yourself:  xcode-select --install
CLT
  xcode-select --install >/dev/null 2>&1 || true
  exit 1
fi

# --- get the source ------------------------------------------------------------------------------

if [[ -z "$SRC" ]]; then
  command -v git >/dev/null 2>&1 || die "git is missing. Run: xcode-select --install"
  SRC="${HEARO_SRC:-$HOME/.local/share/hearo}"
  if [[ -d "$SRC/.git" ]]; then
    bold "Updating $SRC"
    git -C "$SRC" fetch --quiet origin "$BRANCH"
    git -C "$SRC" checkout --quiet "$BRANCH"
    # Hard reset rather than pull: this is a build cache, not somewhere anyone edits.
    git -C "$SRC" reset --hard --quiet "origin/$BRANCH"
  else
    bold "Downloading to $SRC"
    mkdir -p "$(dirname "$SRC")"
    rm -rf "$SRC"
    git clone --quiet --depth 1 --branch "$BRANCH" "$REPO_URL" "$SRC" \
      || die "Could not reach $REPO_URL.
   If that repository is private, ask for a source zip instead and run this script from inside it."
  fi
else
  bold "Building the source in $SRC"
  # Everything that arrives as a downloaded zip carries the quarantine attribute, including the
  # scripts about to run. Clearing it here means the recipient never sees a Gatekeeper dialog
  # halfway through. Scoped to this folder, and only because they just asked for it to be built.
  xattr -dr com.apple.quarantine "$SRC" 2>/dev/null || true
fi

# --- build + install --------------------------------------------------------------------------

bold "Compiling and installing (about 20 seconds)"
bash "$SRC/build.sh" --install

cat <<'DONE'

==> Done. Hearo is the waveform icon in your menu bar — there is no Dock icon and no window.

    A setup window should have opened. You need a Soniox API key of your own:
      1. make one at https://console.soniox.com
      2. paste it in and press 验证 — it checks the key against Soniox right there
      3. approve the two permission prompts:
           microphone     required, or there is nothing to transcribe
           accessibility  so the text lands at your cursor instead of on the clipboard

    Then hold ⌘` and talk. Let go and the words appear wherever you were typing.

    Note that ⌘` is normally macOS's "switch windows in this app" shortcut. Hearo takes it
    over; you can pick a different one under 设置 (⌘,).

DONE
