#!/bin/sh
# Builds build/Devsweep.app (universal: Apple silicon and Intel).
# Pass --install to copy it to /Applications.
set -eu

cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Devsweep"

APP=build/Devsweep.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Devsweep"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature: enough to run on this Mac, not to share with others
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  pkill -x Devsweep 2>/dev/null || true
  rm -rf /Applications/Devsweep.app
  cp -R "$APP" /Applications/
  echo "Installed /Applications/Devsweep.app"
fi
