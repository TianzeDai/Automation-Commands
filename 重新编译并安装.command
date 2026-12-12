#!/bin/zsh
# 双击即可：重新编译「自动化指令」并把新版本安装到 ~/Applications，然后重新打开应用。
# 修改 Sources/ 下的 Swift 或 Scripts/ 下的脚本后，双击本文件即可让改动生效。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DEV="/Applications/Xcode.app/Contents/Developer"
SDK="$DEV/Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.2.sdk"
APP="$HOME/Applications/自动化指令.app"

paused_exit() {
  echo ""
  echo "按任意键关闭这个窗口…"
  read -k 1 -s || true
  exit "${1:-0}"
}

# ---------- 1. 选择可用工具链 ----------
# 本机 Xcode 许可尚未接受，/usr/bin/swiftc 不可用；优先使用 Xcode 内置工具链并显式指定 SDK。
SWIFTC=""
for c in "$DEV/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc" "/usr/bin/swiftc"; do
  [[ -x "$c" ]] || continue
  if [[ -d "$SDK" ]]; then
    if "$c" -sdk "$SDK" -typecheck - <<< 'import Foundation' >/dev/null 2>&1; then
      SWIFTC="$c -sdk $SDK"
      break
    fi
  fi
  if "$c" -typecheck - <<< 'import Foundation' >/dev/null 2>&1; then
    SWIFTC="$c"
    break
  fi
done

PYTHON=""
for c in "/usr/bin/python3" "$DEV/usr/bin/python3" "/opt/homebrew/bin/python3" "/usr/local/bin/python3"; do
  [[ -x "$c" ]] || continue
  if "$c" -c 'import sys' >/dev/null 2>&1; then PYTHON="$c"; break; fi
done

[[ -n "$SWIFTC" ]] || { echo "❌ 找不到可用的 Swift 编译器。请先在终端执行：sudo xcodebuild -license accept"; paused_exit 1; }
[[ -n "$PYTHON" ]] || { echo "❌ 找不到可用的 python3。"; paused_exit 1; }

BUILDTOOLS="$ROOT/.build-tools"
mkdir -p "$BUILDTOOLS"
cat > "$BUILDTOOLS/swiftc" <<SH
#!/bin/zsh
exec $SWIFTC "\$@"
SH
cat > "$BUILDTOOLS/python3" <<SH
#!/bin/zsh
exec $PYTHON "\$@"
SH
chmod +x "$BUILDTOOLS/swiftc" "$BUILDTOOLS/python3"

# ---------- 2. 编译并安装 ----------
cd "$ROOT"
echo "正在编译…"
if ! PATH="$BUILDTOOLS:$PATH" DEVELOPER_DIR="$DEV" ./build.sh; then
  echo ""
  echo "❌ 编译失败（错误在上面）。把红色文字发给我即可。"
  paused_exit 1
fi

echo "正在安装…"
if ! DEVELOPER_DIR="$DEV" ./install.sh; then
  echo ""
  echo "❌ 安装失败（错误在上面）。"
  paused_exit 1
fi

# ---------- 3. 退出旧进程并重新打开 ----------
echo "正在重新打开应用…"
osascript -e 'quit app "自动化指令"' >/dev/null 2>&1 || true
for _ in {1..20}; do
  pgrep -f '自动化指令\.app/Contents/MacOS/自动化指令' >/dev/null || break
  sleep 0.3
done
pkill -9 -f '自动化指令\.app/Contents/MacOS/自动化指令' >/dev/null 2>&1 || true
open "$APP"

echo ""
echo "✅ 完成。新版本已安装并打开。"
echo "   以后改完 Swift 或脚本，双击本文件即可。"
paused_exit 0
