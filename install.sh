#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
UI_SRC="/tmp/automated-commands-build/自动化指令.app"
ENGINE_SRC="/tmp/automated-commands-build/自动化指令引擎.app"
UI_DEST="$HOME/Applications/自动化指令.app"
ENGINE_DEST="$HOME/Applications/自动化指令引擎.app"

[[ -d "$UI_SRC" && -d "$ENGINE_SRC" ]] || { echo "先运行 ./build.sh" >&2; exit 1; }
mkdir -p "$HOME/Applications" "$(dirname "$ENGINE_DEST")"

case "$UI_DEST" in
  "$HOME"/Applications/*.app) ;;
  *) echo "拒绝删除不安全的路径：$UI_DEST" >&2; exit 1 ;;
esac
case "$ENGINE_DEST" in
  "$HOME"/Applications/*.app) ;;
  *) echo "拒绝删除不安全的路径：$ENGINE_DEST" >&2; exit 1 ;;
esac

# 先结束旧的桌面小组件扩展进程，再替换 appex；否则 chronod 可能继续用旧二进制，
# 更新后出现 bundle version 不匹配或旧界面。
pkill -f "$UI_DEST/Contents/PlugIns/AdviceWidget.appex/Contents/MacOS/AdviceWidget" 2>/dev/null || true

rm -rf "$UI_DEST" "$ENGINE_DEST"
ditto "$UI_SRC" "$UI_DEST"
ditto "$ENGINE_SRC" "$ENGINE_DEST"
xattr -cr "$UI_DEST" "$ENGINE_DEST"
# 只重签外层应用：内嵌的 AdviceWidget.appex 已经在 build.sh 里带着
# 沙盒和只读快照路径签名，--deep 会把它覆盖掉。
codesign --force --sign - --requirements '=designated => identifier "com.automationcommands.app"' "$UI_DEST"
codesign --verify --deep --strict --verbose=2 "$UI_DEST"
codesign --force --deep --sign - --requirements '=designated => identifier "com.automationcommands.engine"' "$ENGINE_DEST"
codesign --verify --deep --strict --verbose=2 "$ENGINE_DEST"
rm -rf "$HOME/Documents/auto-command/data/自动化指令引擎.app"
# 重新注册小组件扩展，确保 chronod 立刻看到新版本，而不是继续使用旧缓存。
pluginkit -a "$UI_DEST/Contents/PlugIns/AdviceWidget.appex" >/dev/null 2>&1 || true
killall Dock 2>/dev/null || true

echo "已安装 UI：$UI_DEST"
echo "已安装引擎：$ENGINE_DEST"
