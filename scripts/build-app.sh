#!/bin/zsh
# Builds Phase.app (release) into ./build. Usage: scripts/build-app.sh [--install]
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Phase
swift build -c release --product phase-mcp
BIN=$(swift build -c release --show-bin-path)

APP=build/Phase.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Phase" "$APP/Contents/MacOS/Phase"
cp "$BIN/phase-mcp" "$APP/Contents/MacOS/phase-mcp"

if [[ ! -f build/Phase.icns ]]; then
  swift scripts/make-icon.swift build/Phase.iconset
  iconutil -c icns build/Phase.iconset -o build/Phase.icns
fi
cp build/Phase.icns "$APP/Contents/Resources/Phase.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Phase</string>
  <key>CFBundleDisplayName</key><string>Phase</string>
  <key>CFBundleIdentifier</key><string>app.phase.studio</string>
  <key>CFBundleExecutable</key><string>Phase</string>
  <key>CFBundleIconFile</key><string>Phase</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  rm -rf /Applications/Phase.app
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/Phase.app"
fi
