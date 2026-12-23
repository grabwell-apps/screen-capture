#!/bin/zsh
# Builds Grabwell Capture and wraps it in a .app in ./build. Every name and identifier comes from branding.env.
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=${1:-release}
source "${BRANDING_FILE:-./branding.env}"

# At most BUILD_JOBS compilers at once (default 2), at low priority, so the build doesn't take over the Mac.
JOBS="${BUILD_JOBS:-2}"
nice -n 15 swift build -c "$CONFIG" -j "$JOBS"
BIN_DIR="$(swift build -c "$CONFIG" -j "$JOBS" --show-bin-path)"
APP="build/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MacApp" "$APP/Contents/MacOS/$EXECUTABLE_NAME"
# Drop debug symbols and local symbol names: they carry the build machine's folder paths, which must not ship.
strip -S -x "$APP/Contents/MacOS/$EXECUTABLE_NAME"

if [ ! -f Packaging/AppIcon.icns ]; then
  swift scripts/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o Packaging/AppIcon.icns
  rm -rf build/AppIcon.iconset
fi
cp Packaging/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

xml() { print -r -- "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$(xml "$APP_NAME")</string>
  <key>CFBundleDisplayName</key><string>$(xml "$APP_NAME")</string>
  <key>CFBundleIdentifier</key><string>$(xml "$BUNDLE_ID")</string>
  <key>CFBundleExecutable</key><string>$(xml "$EXECUTABLE_NAME")</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleShortVersionString</key><string>$(xml "$VERSION")</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>$(xml "${COPYRIGHT:-}")</string>
  <key>NSMicrophoneUsageDescription</key><string>$(xml "$APP_NAME") records your voice with a screen recording when you switch on Record the microphone.</string>
  <key>NSCameraUsageDescription</key><string>$(xml "$APP_NAME") shows your camera in a bubble in a screen recording when you switch on Camera in a bubble.</string>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>$(xml "$BUNDLE_ID").commands</string><key>CFBundleURLSchemes</key><array><string>grabwell-capture</string></array></dict></array>
  <key>CFBundleDocumentTypes</key><array><dict><key>CFBundleTypeName</key><string>Uploader file</string><key>CFBundleTypeRole</key><string>Viewer</string><key>LSHandlerRank</key><string>Alternate</string><key>CFBundleTypeExtensions</key><array><string>sxcu</string></array></dict></array>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>AppHomePage</key><string>$(xml "${HOME_URL:-}")</string>
  <key>UpdateFeedURL</key><string>$(xml "${UPDATE_URL:-}")</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Signing: our self-signed "Grabwell Utilities" certificate when this Mac has it (the app keeps its Screen Recording
# permission across updates), otherwise ad hoc. Setup and backup: ~/.grabwell-signing/README.txt.
SIGN_DIR="${GRABWELL_SIGNING_DIR:-$HOME/.grabwell-signing}"
SIGN_KC="$HOME/Library/Keychains/grabwell-signing.keychain-db"
if [ -f "$SIGN_DIR/keychain-password.txt" ] && [ -f "$SIGN_KC" ]; then
  security unlock-keychain -p "$(cat "$SIGN_DIR/keychain-password.txt")" "$SIGN_KC"
  SIGN_ARGS=(--keychain "$SIGN_KC" --sign "Grabwell Utilities")
else
  SIGN_ARGS=(--sign -)
fi
codesign --force "${SIGN_ARGS[@]}" "$APP" >/dev/null
echo "Built $APP"
