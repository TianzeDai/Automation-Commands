#!/bin/zsh
# 自动化指令 · 一键安装
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/Applications"

if [[ ! -d "$HERE/自动化指令.app" || ! -d "$HERE/自动化指令引擎.app" ]]; then
  echo "缺少「自动化指令.app」或「自动化指令引擎.app」，请先完整解压下载的 zip。"
  echo ""
  read -k 1 -s -r "?按任意键关闭…"
  exit 1
fi

echo "正在安装到 $DEST …"
mkdir -p "$DEST"
rm -rf "$DEST/自动化指令.app" "$DEST/自动化指令引擎.app"
ditto "$HERE/自动化指令.app" "$DEST/自动化指令.app"
ditto "$HERE/自动化指令引擎.app" "$DEST/自动化指令引擎.app"
xattr -cr "$DEST/自动化指令.app" "$DEST/自动化指令引擎.app"

echo "已安装：$DEST/自动化指令.app"
echo "首次运行请在系统设置里授予辅助功能、自动化、日历和通知权限。"
echo "正在打开…"
open "$DEST/自动化指令.app"
echo ""
read -k 1 -s -r "?按任意键关闭…"
