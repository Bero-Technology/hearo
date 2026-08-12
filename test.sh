#!/bin/bash
# Builds a test binary from the app's own sources (everything but main.swift) plus
# Tools/selftest/main.swift, so the logic under test is literally the shipping code.
set -euo pipefail
cd "$(dirname "$0")"

SOURCES=$(find Sources -name '*.swift' ! -name 'main.swift' | sort)
mkdir -p build
# shellcheck disable=SC2086
swiftc -target "$(uname -m)-apple-macos14.0" \
  -framework AppKit -framework SwiftUI -framework AVFoundation \
  -framework Carbon -framework ApplicationServices -framework Security \
  -framework CoreAudio \
  $SOURCES Tools/selftest/main.swift -o build/selftest
exec ./build/selftest
