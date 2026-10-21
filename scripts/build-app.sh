#!/bin/zsh
# Builds a universal Phase.app (release) into ./build.
# Usage: scripts/build-app.sh [--install] [--dist]
#   --dist  also packages build/dist/Phase-<version>.dmg and .zip for download
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=1.0.0
# One build per architecture, merged with lipo. (`--arch a --arch b` switches SwiftPM to the
# Xcode build system, which can't resolve SwiftTerm's build-tool plugin.)
BIN=build/universal
mkdir -p "$BIN"
for arch in arm64 x86_64; do
  swift build -c release --triple $arch-apple-macosx15.0
done
for product in Phase phase-mcp; do
  lipo -create "$(swift build -c release --triple arm64-apple-macosx15.0 --show-bin-path)/$product" \
               "$(swift build -c release --triple x86_64-apple-macosx15.0 --show-bin-path)/$product" \
               -output "$BIN/$product"
done

APP=build/Phase.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Phase" "$APP/Contents/MacOS/Phase"
cp "$BIN/phase-mcp" "$APP/Contents/MacOS/phase-mcp"

rm -rf build/Phase.iconset
swift scripts/make-icon.swift build/Phase.iconset build/Phase-icon.png
iconutil -c icns build/Phase.iconset -o build/Phase.icns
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
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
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

for arg in "$@"; do
  case $arg in
    --install)
      rm -rf /Applications/Phase.app
      cp -R "$APP" /Applications/
      echo "Installed to /Applications/Phase.app" ;;
    --dist)
      DIST=build/dist
      rm -rf "$DIST" build/dmg
      mkdir -p "$DIST" build/dmg
      cp -R "$APP" build/dmg/
      ln -s /Applications build/dmg/Applications
      hdiutil create -volname "Phase $VERSION" -srcfolder build/dmg -ov -format UDZO -fs HFS+ \
        "$DIST/Phase-$VERSION.dmg" >/dev/null
      rm -rf build/dmg
      ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/Phase-$VERSION.zip"
      (cd "$DIST" && shasum -a 256 Phase-$VERSION.dmg Phase-$VERSION.zip > SHA256SUMS)
      echo "Packaged:"; ls -lh "$DIST" ;;
  esac
done
