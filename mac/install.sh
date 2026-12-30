#!/bin/sh
# Builds and installs "Sidebar Pins.app" into ~/Applications and starts it at login (LaunchAgent).
# Run on your Mac from mac/install.sh in this repo.
# macOS ties the Accessibility switch to one exact build: a new build under an old entry shows the switch as on and still
# does not get it. So this clears the helper's own entry, and you turn the switch on once after each install.
# The previous app is packed into ~/.local/state/sidebar-pins/before-DATE.tgz before it is replaced.
set -e
W="${TMPDIR:-/tmp/}sidebar-pins-build"
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sh "$ROOT/build.sh"
A="$W/Sidebar Pins.app"; ID=net.sidebarpins.app; S="$HOME/.local/state/sidebar-pins"
T="$HOME/Applications/Sidebar Pins.app"; L="$HOME/Library/LaunchAgents/$ID.plist"; M="$S/memory.json"
codesign --verify --strict "$A"
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"; install -d -m 700 "$S"
if launchctl bootout "gui/$(id -u)/$ID" 2>/dev/null; then sleep 1; fi
if [ -e "$T" ]; then      # packed, so that macOS knows only one app with this name
  B="$S/before-$(date +%Y%m%d-%H%M%S).tgz"; tar czf "$B" -C "$HOME/Applications" "Sidebar Pins.app"
  tar tzf "$B" | grep -q "Contents/MacOS/Sidebar Pins"; rm -rf "$T"; echo "the previous app is in $B"
fi
mv "$A" "$T"; codesign --verify --strict "$T"
tccutil reset Accessibility "$ID"
if [ -f "$M" ]; then sed -i '' 's/"asked":true/"asked":false/' "$M"; fi      # so that it asks for the switch again
cat > "$L" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>Label</key><string>$ID</string>
	<key>ProgramArguments</key><array><string>$T/Contents/MacOS/Sidebar Pins</string></array>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
	<key>AssociatedBundleIdentifiers</key><string>$ID</string>
	<key>ProcessType</key><string>Interactive</string>
</dict></plist>
EOF
plutil -lint "$L"
launchctl bootstrap "gui/$(id -u)" "$L"
sleep 4
launchctl print "gui/$(id -u)/$ID" | grep -E "^	(state|pid|last exit code) ="
codesign -dvvv "$T" 2>&1 | grep -E "^(Identifier|CDHash)"
echo "Now turn on Accessibility for Sidebar Pins in System Settings > Privacy & Security > Accessibility."
