#!/bin/zsh
# 构建并打包可下载的 zip（含两个 App、安装脚本和说明）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="/tmp/automated-commands-build"
UI_APP="$BUILD_DIR/自动化指令.app"
ENGINE_APP="$BUILD_DIR/自动化指令引擎.app"

"$ROOT/build.sh"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$UI_APP/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$UI_APP/Contents/Info.plist")"
ARCH="$(uname -m)"
NAME="AutomationCommands-${VERSION}-macOS-${ARCH}"
DIST="$ROOT/dist"
STAGE="$(mktemp -d "/tmp/${NAME}.XXXXXX")"
PKG="$STAGE/$NAME"

mkdir -p "$DIST" "$PKG"
ditto "$UI_APP" "$PKG/自动化指令.app"
ditto "$ENGINE_APP" "$PKG/自动化指令引擎.app"
cp "$ROOT/Packaging/安装.command" "$PKG/安装.command"
cp "$ROOT/Packaging/安装说明.txt" "$PKG/安装说明.txt"
chmod +x "$PKG/安装.command"

ZIP="$DIST/${NAME}.zip"
rm -f "$ZIP" "$ZIP.sha256"
ditto -c -k --norsrc --keepParent "$PKG" "$ZIP"
( cd "$DIST" && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256" )
rm -rf "$STAGE"

echo "版本：$VERSION ($BUILD)"
echo "已生成：$ZIP"
echo "已生成：$ZIP.sha256"
