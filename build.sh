#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="AppVolume.app"
echo "→ building…"
swift build -c release

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/AppVolume "$APP/Contents/MacOS/AppVolume"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>AppVolume</string>
  <key>CFBundleDisplayName</key><string>AppVolume</string>
  <key>CFBundleIdentifier</key><string>com.ammar.appvolume</string>
  <key>CFBundleExecutable</key><string>AppVolume</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.4</string>
  <key>LSUIElement</key><true/>
  <key>NSAudioCaptureUsageDescription</key>
  <string>يحتاج AppVolume إلى التقاط صوت النظام للتحكم في مستوى صوت كل تطبيق على حدة.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>يحتاج AppVolume إلى الوصول للصوت للتحكم في مستوى صوت كل تطبيق.</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "✓ $(pwd)/$APP"
