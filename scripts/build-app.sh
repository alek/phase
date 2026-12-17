#!/bin/zsh
# Builds a universal Phase.app (release) into ./build.
# Usage: scripts/build-app.sh [--install] [--dist]
#   --dist  also builds the macOS 12–14 variant (build/legacy/Phase.app) and packages
#           build/dist/Phase-<version>.dmg/.zip plus Phase-<version>-macOS12.dmg/.zip for download
#
# Signing: with a "Developer ID Application" certificate in the keychain (or PHASE_SIGN_ID set),
# the app is signed with the hardened runtime; otherwise it is ad-hoc signed and Gatekeeper warns.
# Notarization (--dist only): store credentials once with
#   xcrun notarytool store-credentials phase-notary --apple-id <id> --team-id <team>
# (or set PHASE_NOTARY_PROFILE); the app and the dmgs are then notarized and stapled.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=1.0.0

SIGN_ID=${PHASE_SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:.*\)"/\1/p' | head -1)}
NOTARY_PROFILE=${PHASE_NOTARY_PROFILE:-phase-notary}
if [[ -n $SIGN_ID ]]; then
  echo "Signing with $SIGN_ID"
  ENTITLEMENTS=build/Phase.entitlements
  mkdir -p build
  cat > $ENTITLEMENTS <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.device.audio-input</key><true/>
  <key>com.apple.security.cs.disable-library-validation</key><true/>
</dict>
</plist>
PLIST
else
  echo "No Developer ID Application certificate found: ad-hoc signing (downloads will warn)"
fi

can_notarize() {
  [[ -n $SIGN_ID ]] && xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1
}

# notarize <file>: submits a .zip or .dmg and waits for Apple's verdict
notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
}

rm -rf build/Phase.iconset
swift scripts/make-icon.swift build/Phase.iconset build/Phase-icon.png
iconutil -c icns build/Phase.iconset -o build/Phase.icns

# build_app <min macOS> <scratch path> <app path>
build_app() {
  local os=$1 scratch=$2 app=$3
  # One build per architecture, merged with lipo. (`--arch a --arch b` switches SwiftPM to the
  # Xcode build system, which can't resolve SwiftTerm's build-tool plugin.)
  local bin=$scratch/universal
  mkdir -p "$bin"
  for arch in arm64 x86_64; do
    swift build -c release --triple $arch-apple-macosx$os --scratch-path "$scratch"
  done
  for product in Phase phase-mcp; do
    lipo -create "$(swift build -c release --triple arm64-apple-macosx$os --scratch-path "$scratch" --show-bin-path)/$product" \
                 "$(swift build -c release --triple x86_64-apple-macosx$os --scratch-path "$scratch" --show-bin-path)/$product" \
                 -output "$bin/$product"
  done

  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$bin/Phase" "$app/Contents/MacOS/Phase"
  cp "$bin/phase-mcp" "$app/Contents/MacOS/phase-mcp"
  cp build/Phase.icns "$app/Contents/Resources/Phase.icns"
  # The instruments that come with Phase (plugins/<name>), as .phaseplugin bundles.
  mkdir -p "$app/Contents/PlugIns"
  make -s -C sdk SRC=../plugins PLUGINS="$(ls plugins | tr '\n' ' ')" BUILD="$PWD/$app/Contents/PlugIns" \
    MINOS=-mmacosx-version-min=$os

  cat > "$app/Contents/Info.plist" <<PLIST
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
  <key>LSMinimumSystemVersion</key><string>$os</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSMicrophoneUsageDescription</key><string>Phase records your audio interface's inputs in Record mode.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Phase listens to samples to label their slices with the words they say.</string>
</dict>
</plist>
PLIST

  if [[ -n $SIGN_ID ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$app/Contents/MacOS/phase-mcp"
    for plugin in "$app"/Contents/PlugIns/*.phaseplugin; do
      codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$plugin"
    done
    codesign --force --options runtime --timestamp --entitlements $ENTITLEMENTS --sign "$SIGN_ID" "$app"
    codesign --verify --strict "$app"
  else
    codesign --force --deep --sign - "$app" >/dev/null 2>&1 || true
  fi
  echo "Built $app (macOS $os+)"
}

# package <app path> <file name stem>
package() {
  local app=$1 stem=$2
  if [[ $NOTARIZE == 1 ]]; then
    ditto -c -k --keepParent "$app" build/notarize.zip
    notarize build/notarize.zip
    rm build/notarize.zip
    xcrun stapler staple "$app"
  fi
  rm -rf build/dmg
  mkdir -p build/dmg
  cp -R "$app" build/dmg/
  ln -s /Applications build/dmg/Applications
  hdiutil create -volname "Phase $VERSION" -srcfolder build/dmg -ov -format UDZO -fs HFS+ "$DIST/$stem.dmg" >/dev/null
  rm -rf build/dmg
  if [[ $NOTARIZE == 1 ]]; then
    codesign --force --timestamp --sign "$SIGN_ID" "$DIST/$stem.dmg"
    notarize "$DIST/$stem.dmg"
    xcrun stapler staple "$DIST/$stem.dmg"
  fi
  ditto -c -k --sequesterRsrc --keepParent "$app" "$DIST/$stem.zip"
}

APP=build/Phase.app
build_app 15.0 .build "$APP"

for arg in "$@"; do
  case $arg in
    --install)
      rm -rf /Applications/Phase.app
      cp -R "$APP" /Applications/
      echo "Installed to /Applications/Phase.app" ;;
    --dist)
      PHASE_LEGACY=1 build_app 12.0 .build/legacy build/legacy/Phase.app
      DIST=build/dist
      rm -rf "$DIST"
      mkdir -p "$DIST"
      NOTARIZE=0
      if can_notarize; then NOTARIZE=1
      elif [[ -n $SIGN_ID ]]; then echo "No notarytool profile '$NOTARY_PROFILE': signed but not notarized"; fi
      package "$APP" "Phase-$VERSION"
      package build/legacy/Phase.app "Phase-$VERSION-macOS12"
      (cd "$DIST" && shasum -a 256 *.dmg *.zip > SHA256SUMS)
      echo "Packaged:"; ls -lh "$DIST" ;;
  esac
done
