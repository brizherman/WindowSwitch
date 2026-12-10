#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $(uname -s) != Darwin ]]; then echo 'Requires macOS and Xcode Command Line Tools.'; exit 1; fi
APP="$PWD/build/WindowSwitch.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
xcrun swiftc -O -framework AppKit -framework ApplicationServices -framework Carbon main.swift AppShortcuts.swift Tiling.swift Help.swift -o "$APP/Contents/MacOS/WindowSwitch"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>WindowSwitch</string><key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundleIdentifier</key><string>local.windowswitch.native</string><key>CFBundleName</key><string>WindowSwitch</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>5</string><key>CFBundleShortVersionString</key><string>0.5</string><key>LSUIElement</key><true/><key>NSHighResolutionCapable</key><true/></dict></plist>
PLIST
# Usa el certificado local si existe (mantiene los permisos de Accessibility); si no, firma ad hoc.
IDENTITY="-"
if security find-identity -v -p codesigning 2>/dev/null | grep -q '"WindowSwitch Local"'; then IDENTITY="WindowSwitch Local"; fi
codesign --force --sign "$IDENTITY" "$APP"
mkdir -p build/dmg-root
cp -R "$APP" build/dmg-root/
ln -sfn /Applications build/dmg-root/Applications
hdiutil create -ov -volname WindowSwitch -srcfolder build/dmg-root -format UDZO "$PWD/WindowSwitch.dmg"
echo "Created $PWD/WindowSwitch.dmg"
