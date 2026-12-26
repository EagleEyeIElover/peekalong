#!/bin/sh
# Builds dist/Peekalong.app. Pass "debug" for a debug build.
# Set SIGN_IDENTITY to choose a certificate. By default the first Apple Development one is used, so macOS keeps
# the screen permission between builds. Without one the app is signed ad hoc and must be allowed again each time.
set -eu
cd "$(dirname "$0")/.."
CONFIG=${1:-release}
VERSION=${VERSION:-0.3.0}
ARCHS=${ARCHS:-} # for example "--arch arm64 --arch x86_64"
/usr/bin/xcrun swift build -c "$CONFIG" $ARCHS --product Peekalong
APP=dist/Peekalong.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(/usr/bin/xcrun swift build -c "$CONFIG" $ARCHS --show-bin-path)/Peekalong" "$APP/Contents/MacOS/"
if [ ! -f .build/Peekalong.icns ] || [ scripts/make-icon.swift -nt .build/Peekalong.icns ]; then
  /usr/bin/xcrun swift scripts/make-icon.swift .build/Peekalong.iconset
  iconutil -c icns .build/Peekalong.iconset -o .build/Peekalong.icns
fi
cp .build/Peekalong.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.eagleeyeielover.peekalong</string>
<key>CFBundleName</key><string>Peekalong</string>
<key>CFBundleExecutable</key><string>Peekalong</string>
<key>CFBundleIconFile</key><string>Peekalong</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Peekalong adds your voice to recordings when you turn the microphone on.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Peekalong turns speech in a recording into captions, on this Mac.</string>
</dict></plist>
PLIST
cat > .build/entitlements.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>
PLIST
IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}
codesign --force --options runtime --entitlements .build/entitlements.plist --sign "${IDENTITY:--}" "$APP"
echo "Built $APP"
