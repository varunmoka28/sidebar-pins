#!/bin/sh
# Builds "Sidebar Pins.app" and "Self Test.app" on this Mac from this repo checkout. Installs nothing.
# Then run: sh "${TMPDIR:-/tmp}sidebar-pins-build/selftest.sh"   (optional self-test on a fake sidebar)
# Then run: sh install.sh                                        (installs to ~/Applications)
set -e
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
W="${TMPDIR:-/tmp/}sidebar-pins-build"; mkdir -p "$W/test"; cd "$W"
cp "$ROOT/sidebar-pins.swift" test/main.swift
cp "$ROOT/test/fake.swift" test/fake.swift
cp "$ROOT/Info.plist" "$ROOT/selftest.sh" "$ROOT/install.sh" .

make_app() {      # NAME, then what goes to the compiler
  A="$W/$1.app"; rm -rf "$A"; mkdir -p "$A/Contents/MacOS"
  sed "s/Sidebar Pins</$1</; s/net\.sidebarpins\.app/net.sidebarpins.$(echo "$1" | tr 'A-Z ' 'a-z-')/" Info.plist > "$A/Contents/Info.plist"; N="$1"; shift
  swiftc -sdk "$(xcrun --show-sdk-path)" -swift-version 5 -target arm64-apple-macos14.2 -o "$A/Contents/MacOS/$N" "$@" 2>&1
  codesign --force --sign - "$A" 2>&1; codesign --verify --strict "$A" && echo "built: $A"
}
make_app "Self Test" -D SELFTEST test/main.swift test/fake.swift > test.log 2>&1 & T=$!
make_app "Sidebar Pins" -O sidebar-pins.swift
wait $T || { cat test.log; exit 1; }; cat test.log
