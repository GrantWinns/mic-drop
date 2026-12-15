#!/bin/zsh
# Builds "Mic Drop.app" (Apple Silicon + Intel) and installs it into ~/Applications.
#   ./build.sh               build + install locally
#   ./build.sh --no-install  build only (used by package.sh)
set -euo pipefail
[[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
cd "${0:A:h}"

VERSION=$(cat VERSION)
APP="build/Mic Drop.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/AppIcon.iconset

# Icon
xcrun swiftc -O Tools/MakeIcon.swift -o build/makeicon
build/makeicon build/icon-1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon-1024.png --out "build/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d build/icon-1024.png --out "build/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# App: one binary for each chip, joined into a universal binary
for arch in arm64 x86_64; do
  xcrun swiftc -O -swift-version 5 -target $arch-apple-macos14.2 \
    Sources/*.swift -o build/MicDrop-$arch
done
lipo -create build/MicDrop-arm64 build/MicDrop-x86_64 -output "$APP/Contents/MacOS/MicDrop"
# The crash helper is the same program under a clear name (see Watchdog in Sources/App.swift).
cp "$APP/Contents/MacOS/MicDrop" "$APP/Contents/MacOS/Mic Drop Helper"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Mic Drop</string>
  <key>CFBundleDisplayName</key><string>Mic Drop</string>
  <key>CFBundleIdentifier</key><string>local.micdrop</string>
  <key>CFBundleExecutable</key><string>MicDrop</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.2</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAudioCaptureUsageDescription</key><string>Mic Drop changes the volume of each app. It does not record or save audio.</string>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict>
</plist>
PLIST

# Signature. With the local certificate (Tools/make-signing-cert.sh) macOS keeps the audio permission
# across rebuilds. Without it, the signature is ad-hoc and macOS asks again after each build.
SIGN_DIR="$HOME/.micdrop-signing"
if [[ -f "$SIGN_DIR/signing.keychain-db" ]]; then
  security unlock-keychain -p "$(cat "$SIGN_DIR/password")" "$SIGN_DIR/signing.keychain-db"
  codesign --force --deep --keychain "$SIGN_DIR/signing.keychain-db" -s "Mic Drop Local Signing" "$APP"
else
  codesign --force --deep -s - "$APP"
fi

[[ "${1:-}" == "--no-install" ]] && { echo "Built: $APP"; exit 0; }

# Install
pkill -x MicDrop 2>/dev/null && sleep 1 || true
mkdir -p ~/Applications
rm -rf ~/Applications/"Mic Drop.app"
cp -R "$APP" ~/Applications/
echo "Installed: ~/Applications/Mic Drop.app"
