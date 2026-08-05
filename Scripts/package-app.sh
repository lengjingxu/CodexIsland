#!/bin/zsh
set -e

DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR"

echo "=== Building CodexIsland Release Binary ==="
swift build -c release

APP_DIR="$DIR/.build/CodexIsland.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$DIR/.build/release/CodexIsland" "$APP_DIR/Contents/MacOS/CodexIsland"

cat << 'PLIST' > "$APP_DIR/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>CodexIsland</string>
    <key>CFBundleIdentifier</key>
    <string>com.opencraft.CodexIsland</string>
    <key>CFBundleName</key>
    <string>CodexIsland</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>CodexIsland 仅在 Agent 语音对话期间使用麦克风，并默认不保存原始录音。</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
</dict>
</plist>
PLIST

echo "=== Successfully created $APP_DIR ==="
