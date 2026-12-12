#!/bin/bash
# Build ClaudeHub, bundle it as ClaudeHub.app, install to /Applications, install hooks, launch.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "→ swift build -c release"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/ClaudeHub"

echo "→ assembling ClaudeHub.app"
APP="$ROOT/build/ClaudeHub.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClaudeHub"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/hooks/claudehub-hook.sh" "$ROOT/scripts/install-hooks.sh" "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Prefer the local "ClaudeHub Local Signing" identity: macOS permissions (Full Disk Access,
# Automation) then survive rebuilds. Ad-hoc signatures change every build and drop them.
IDENTITY=$(security find-identity -p codesigning 2>/dev/null | awk '/"ClaudeHub Local Signing"/ {print $2; exit}')
if [ -n "$IDENTITY" ]; then
  echo "→ codesign (ClaudeHub Local Signing)"
  codesign --force --deep --sign "$IDENTITY" "$APP"
else
  echo "→ codesign (ad-hoc — run scripts/make-signing-cert.sh to keep permissions across rebuilds)"
  codesign --force --deep --sign - "$APP"
fi

echo "→ installing to /Applications"
pkill -x ClaudeHub 2>/dev/null || true
sleep 0.5
rm -rf /Applications/ClaudeHub.app
cp -R "$APP" /Applications/

echo "→ hooks"
"$ROOT/scripts/install-hooks.sh"

echo "→ launching"
open /Applications/ClaudeHub.app
echo "Done. ClaudeHub is in the menu bar."
