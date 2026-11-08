#!/bin/bash
# 构建 AirScope.app（release 二进制 + Info.plist + 图标）
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="AirScope"
BUNDLE_ID="com.airscope.app"
BUILD_DIR=".build/release"
APP_DIR="build/${APP_NAME}.app"

echo "▸ swift build -c release"
swift build -c release --product AirScopeApp 2>&1 | grep -E "error|warning: unused" && exit 1 || true

echo "▸ 组装 bundle"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Resources"

cp "$BUILD_DIR/AirScopeApp" "$APP_DIR/Contents/MacOS/$APP_NAME"

# 图标：logo.png → iconset → icns（macOS 14+ 支持单尺寸 1024 也可以，但 iconutil 最稳）
if [ -f "Resources/logo.png" ]; then
    ICONSET="build/AppIcon.iconset"
    rm -rf "$ICONSET"; mkdir -p "$ICONSET"
    for size in 16 32 64 128 256 512 1024; do
        sips -z $size $size Resources/logo.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    done
    # Retina 命名
    mv "$ICONSET/icon_32x32.png" "$ICONSET/icon_16x16@2x.png" 2>/dev/null || true
    mv "$ICONSET/icon_64x64.png" "$ICONSET/icon_32x32@2x.png" 2>/dev/null || true
    mv "$ICONSET/icon_256x256.png" "$ICONSET/icon_128x128@2x.png" 2>/dev/null || true
    mv "$ICONSET/icon_512x512.png" "$ICONSET/icon_256x256@2x.png" 2>/dev/null || true
    mv "$ICONSET/icon_1024x1024.png" "$ICONSET/icon_512x512@2x.png" 2>/dev/null || true
    # 重新生成缺失的非 Retina 尺寸
    sips -z 16 16     Resources/logo.png --out "$ICONSET/icon_16x16.png"     >/dev/null || true
    sips -z 32 32     Resources/logo.png --out "$ICONSET/icon_32x32.png"     >/dev/null || true
    sips -z 128 128   Resources/logo.png --out "$ICONSET/icon_128x128.png"   >/dev/null || true
    sips -z 256 256   Resources/logo.png --out "$ICONSET/icon_256x256.png"   >/dev/null || true
    sips -z 512 512   Resources/logo.png --out "$ICONSET/icon_512x512.png"   >/dev/null || true
    iconutil -c icns "$ICONSET" -o "$APP_DIR/Resources/AppIcon.icns"
    rm -rf "$ICONSET"
fi

cat > "$APP_DIR/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>AirScope</string>
    <key>CFBundleVersion</key><string>0.1.0</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHumanReadableCopyright</key><string>Open source, read-only router monitor.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key><true/>
    </dict>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP_DIR" 2>/dev/null || echo "(跳过签名)"

echo "✅ $APP_DIR"
