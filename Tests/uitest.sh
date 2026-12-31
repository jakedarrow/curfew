#!/bin/sh
# Build Curfew and click through its preview windows with real key presses and clicks.
# Uses an isolated test bundle and fake config; never touches live Curfew or sends texts.
# Usage: Tests/uitest.sh [test ...]     or: Tests/uitest.sh --list
set -eu
cd "$(dirname "$0")/.."

swift build >/dev/null
bin="$(swift build --show-bin-path)/Curfew"

app=build/uitest/Curfew.app
rm -rf build/uitest && mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/Curfew"
chmod +x "$app/Contents/MacOS/Curfew"

cat <<'EOF' > "$app/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>Curfew</string>
    <key>CFBundleIdentifier</key>
    <string>com.jakedarrow.Curfew.uitest</string>
    <key>CFBundleName</key>
    <string>Curfew UITest</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

codesign --force --sign - "$app" 2>/dev/null
swiftc -swift-version 5 -o build/uitest/driver Tests/UITest/*.swift
exec build/uitest/driver "$PWD/$app" "$@"
