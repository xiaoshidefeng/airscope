#!/bin/bash
# 构建 AirScope.app（release 二进制 + Info.plist + 图标）
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="AirScope"
BUNDLE_ID="com.airscope.app"
VERSION="0.1.0"
# 稳定签名身份：钥匙串 ACL 按签名身份放行，ad-hoc 签名每次构建都变化，
# 会导致每次重编译后访问路由器密码都弹"登录钥匙串"授权框。
# 需先在『钥匙串访问 → 证书助理 → 创建证书』建一个同名代码签名证书。
SIGN_IDENTITY="AirScope Local"
BUILD_DIR=".build/release"
APP_DIR="build/${APP_NAME}.app"

echo "▸ swift build -c release"
# set -e 已兜底：构建失败即退出，且能完整看到编译诊断
swift build -c release --product AirScopeApp

echo "▸ 组装 bundle"
rm -rf "$APP_DIR"
# 注意：Resources 必须在 Contents/ 下。之前误建在 bundle 根，图标从未进包，
# codesign 也会因 "unsealed contents present in the bundle root" 拒签。
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BUILD_DIR/AirScopeApp" "$APP_DIR/Contents/MacOS/$APP_NAME"

# SPM 资源包（logo.png 所在）。缺了它 Bundle.module 指向不存在的路径：
# BrandMark 回退为符号占位，新 UI 首次渲染就触碰该缺失路径。
RESOURCE_BUNDLE="$BUILD_DIR/AirScope_AirScopeApp.bundle"
if [ -d "$RESOURCE_BUNDLE" ]; then
    cp -R "$RESOURCE_BUNDLE" "$APP_DIR/Contents/Resources/"
else
    echo "⚠ 未找到资源包 $RESOURCE_BUNDLE，logo 将回退为符号占位" >&2
fi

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
    iconutil -c icns "$ICONSET" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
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
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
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

plutil -lint "$APP_DIR/Contents/Info.plist"

if security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$SIGN_IDENTITY\""; then
    codesign --force --sign "$SIGN_IDENTITY" "$APP_DIR"
else
    echo "⚠ 未找到签名证书 '$SIGN_IDENTITY'，回退 ad-hoc 签名（重编译后访问钥匙串会重新弹授权框）" >&2
    if ! codesign --force --sign - "$APP_DIR" 2>&1; then
        echo '⚠ 签名失败：app 可能无法启动；可运行 codesign -dv <app> 排查' >&2
    fi
fi

echo "✅ $APP_DIR"
