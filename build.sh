#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DEV="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
BUILD="/tmp/automated-commands-build"
UI_APP="$BUILD/自动化指令.app"
ENGINE_APP="$BUILD/自动化指令引擎.app"
ENGINE_SRC="$ROOT/Scripts/Engine/engine.applescript"
BRIDGE="$ROOT/Scripts/Engine/bridge_server.py"
YJS="$ROOT/Scripts/Controllers/yuketang.js"
MJS="$ROOT/Scripts/Controllers/mooc.js"
SWIFT_SOURCES=("$ROOT"/Sources/**/*.swift)

BGCLICK_SRC="$ROOT/Tools/BackgroundClick.swift"
APPVIS_SRC="$ROOT/Tools/AppVisibility.swift"
WINMOVE_SRC="$ROOT/Tools/WindowMove.swift"
WINCAP_SRC="$ROOT/Tools/WindowCapture.swift"
WECOMAX_SRC="$ROOT/Tools/WeComAccessibility.swift"
WIDGET_SRC="$ROOT/Widget/AdviceWidget.swift"
WIDGET_SUPPORT_SRC="$ROOT/Sources/Core/AIAdviceWidgetSupport.swift"
WIDGET_ENTITLEMENTS="$ROOT/Packaging/AdviceWidget.entitlements"
SWIFTC="$(xcrun --find swiftc)"
TOOLCHAIN_DIR="$(cd "$(dirname "$SWIFTC")/../.." && pwd)"
SDK_ROOT="$(xcrun --sdk macosx --show-sdk-path)"
XCODE_PRODUCT_BUILD_VERSION="$(xcodebuild -version 2>/dev/null | sed -n 's/^Build version //p')"
CONST_PROTOCOLS="$BUILD/appintents-const-protocols.json"
CONST_VALUES="$BUILD/AutomatedCommands.swiftconstvalues"
SIRI_METADATA_TOOL="$TOOLCHAIN_DIR/usr/bin/appintentsmetadataprocessor"
for f in "$ENGINE_SRC" "$BRIDGE" "$YJS" "$MJS" \
         "$ROOT/Scripts/Engine/embed_controllers.py" \
         "$ROOT/Scripts/Engine/discussion_agent.py" \
         "$ROOT/Scripts/Shared/ai_usage.py" "$BGCLICK_SRC" "$APPVIS_SRC" "$WINMOVE_SRC" "$WINCAP_SRC" "$WECOMAX_SRC" \
         "$WIDGET_SRC" "$WIDGET_SUPPORT_SRC" "$WIDGET_ENTITLEMENTS" \
         "$TOOLCHAIN_DIR/usr/share/swift/SwiftConstantValues/AppIntents.json" \
         "$SIRI_METADATA_TOOL"; do
  [[ -f "$f" ]] || { echo "缺少文件：$f" >&2; exit 1; }
done
(( ${#SWIFT_SOURCES[@]} > 0 )) || { echo "Sources/ 下没有 Swift 文件" >&2; exit 1; }
[[ -f "$ROOT/assets/AppIcon.icns" ]] || { echo "缺少 assets/AppIcon.icns" >&2; exit 1; }

case "$BUILD" in
  /tmp/automated-commands-build) rm -rf "$BUILD" ;;
  *) echo "拒绝删除不安全的路径：$BUILD" >&2; exit 1 ;;
esac
mkdir -p "$BUILD"

# Swift 编译器的常量提取只接受一个纯字符串数组；Xcode 自己在工具链里
# 保存的 AppIntents.json 是 {"version":..., "constValueProtocols":[...]}。
python3 - "$TOOLCHAIN_DIR/usr/share/swift/SwiftConstantValues/AppIntents.json" "$CONST_PROTOCOLS" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as source:
    data = json.load(source)
with open(sys.argv[2], "w", encoding="utf-8") as target:
    json.dump(data["constValueProtocols"], target, ensure_ascii=False)
PY

# ---------- 后台引擎（AppleScript，控制 Safari） ----------
ENGINE_TMP="$BUILD/.engine.applescript"
python3 "$ROOT/Scripts/Engine/embed_controllers.py" "$ENGINE_SRC" "$YJS" "$MJS" "$ENGINE_TMP"
osacompile -s -o "$ENGINE_APP" "$ENGINE_TMP"
rm -f "$ENGINE_TMP"
mkdir -p "$ENGINE_APP/Contents/Resources"
cp "$BRIDGE" "$ENGINE_APP/Contents/Resources/bridge_server.py"
cp "$ROOT/Scripts/Engine/discussion_agent.py" "$ENGINE_APP/Contents/Resources/discussion_agent.py"
cp "$ROOT/Scripts/Shared/ai_usage.py" "$ENGINE_APP/Contents/Resources/ai_usage.py"
cp "$ROOT/assets/AppIcon.icns" "$ENGINE_APP/Contents/Resources/AppIcon.icns"
rm -f "$ENGINE_APP/Contents/Resources/Assets.car" "$ENGINE_APP/Contents/Resources/applet.icns"

EPLIST="$ENGINE_APP/Contents/Info.plist"
epb() {
  local key="$1" type="$2" value="$3"
  /usr/libexec/PlistBuddy -c "Set :$key $value" "$EPLIST" >/dev/null 2>&1 \
    || /usr/libexec/PlistBuddy -c "Add :$key $type $value" "$EPLIST"
}
epb CFBundleIdentifier string com.automationcommands.engine
epb CFBundleName string 自动化指令引擎
epb CFBundleDisplayName string 自动化指令
epb CFBundleIconFile string AppIcon
/usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$EPLIST" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Add :LSUIElement bool true" "$EPLIST" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Set :LSUIElement true" "$EPLIST"
epb CFBundleShortVersionString string 2.3.13
xattr -cr "$ENGINE_APP"
codesign --force --deep --sign - "$ENGINE_APP" >/dev/null 2>&1 || true

# ---------- 原生窗口（SwiftUI + WKWebView） ----------
mkdir -p "$UI_APP/Contents/MacOS" "$UI_APP/Contents/Resources"
cp "$ROOT/assets/icon.png" "$UI_APP/Contents/Resources/icon.png"
cp "$ROOT/README.md" "$UI_APP/Contents/Resources/README.md"
cp -R "$ROOT/Resources/"*.lproj "$UI_APP/Contents/Resources/"

# ---------- 原生本地化：String Catalog 编译成各语言 Localizable.strings ----------
XCSTRINGSTOOL="$DEV/usr/bin/xcstringstool"
[[ -x "$XCSTRINGSTOOL" ]] || XCSTRINGSTOOL="$(xcrun -f xcstringstool 2>/dev/null || true)"
[[ -n "$XCSTRINGSTOOL" && -x "$XCSTRINGSTOOL" ]] || {
  echo "缺少 xcstringstool（随 Xcode 提供，需要 Xcode 15+）。" >&2
  exit 1
}
LOC_TMP="$BUILD/.loc"
"$XCSTRINGSTOOL" compile "$ROOT/Resources/Localizable.xcstrings" --output-directory "$LOC_TMP"
# App Shortcut 的语音短语必须放在 AppShortcuts 这张独立的表里，
# 放在主 Localizable 表里 Siri 不会识别。没有该文件时仍可构建旧资源。
if [[ -f "$ROOT/Resources/AppShortcuts.xcstrings" ]]; then
  "$XCSTRINGSTOOL" compile "$ROOT/Resources/AppShortcuts.xcstrings" --output-directory "$LOC_TMP"
fi
for lproj in "$LOC_TMP"/*.lproj; do
  lang="$(basename "$lproj")"
  mkdir -p "$UI_APP/Contents/Resources/$lang"
  cp "$lproj"/*.strings "$UI_APP/Contents/Resources/$lang/"
done
rm -rf "$LOC_TMP"
cp "$ROOT/assets/AppIcon.car" "$UI_APP/Contents/Resources/Assets.car"
cp "$ROOT/assets/AppIcon.icns" "$UI_APP/Contents/Resources/AppIcon.icns"
# 自动化脚本按来源分装，但打包时仍平铺到 Resources 根目录，
# 运行时的 Bundle 资源名和 Python 互相 import 的模块名保持不变。
cp "$ROOT"/Scripts/Schedule/*.py "$UI_APP/Contents/Resources/"
cp "$ROOT"/Scripts/CourseImport/*.py "$UI_APP/Contents/Resources/"
cp "$ROOT"/Scripts/Shared/*.py "$UI_APP/Contents/Resources/"
# 后台鼠标/滚轮注入助手：先编译到 bin，再随 Resources 一起安装。
swiftc -O "$BGCLICK_SRC" -o "$ROOT/Scripts/Shared/bin/bgclick"
swiftc -O "$APPVIS_SRC" -o "$ROOT/Scripts/Shared/bin/apphide"
swiftc -O "$WINMOVE_SRC" -o "$ROOT/Scripts/Shared/bin/winmove"
swiftc -O "$WINCAP_SRC" -o "$ROOT/Scripts/Shared/bin/wincapture"
swiftc -O "$WECOMAX_SRC" -o "$ROOT/Scripts/Shared/bin/wecomax"
cp -R "$ROOT/Scripts/Shared/bin" "$UI_APP/Contents/Resources/bin"
cp -R "$ROOT/Scripts/Shared/applescript" "$UI_APP/Contents/Resources/applescript"
cp -R "$ROOT/Scripts/Controllers" "$UI_APP/Contents/Resources/controllers"

swiftc -O -whole-module-optimization -parse-as-library \
  -module-name AutomatedCommands \
  -framework SwiftUI -framework AppKit -framework Security -framework UserNotifications -framework WebKit -framework EventKit \
  -framework AppIntents \
  -Xfrontend -const-gather-protocols-file -Xfrontend "$CONST_PROTOCOLS" \
  -emit-const-values-path "$CONST_VALUES" \
  -o "$UI_APP/Contents/MacOS/自动化指令" "${SWIFT_SOURCES[@]}"

# ---------- Siri / App Intents 元数据 ----------
# Siri 和“快捷指令”不读源码，只读 App 包里的 Metadata.appintents。Xcode 会自动
# 运行这一步；本工程用 swiftc 手工构建，所以这里用同一条工具链生成同样的元数据，
# 包含工具标题、说明、实体查询、App Shortcut 短语和本地化键。
SOURCE_LIST="$BUILD/appintents-source-files.txt"
CONST_LIST="$BUILD/appintents-const-values.txt"
METADATA_OUT="$BUILD/appintents-metadata"
printf '%s\n' "${SWIFT_SOURCES[@]}" > "$SOURCE_LIST"
printf '%s\n' "$CONST_VALUES" > "$CONST_LIST"
rm -rf "$METADATA_OUT"
"$SIRI_METADATA_TOOL" \
  --output "$METADATA_OUT" \
  --toolchain-dir "$TOOLCHAIN_DIR" \
  --module-name AutomatedCommands \
  --sdk-root "$SDK_ROOT" \
  --xcode-version "$XCODE_PRODUCT_BUILD_VERSION" \
  --platform-family macOS \
  --deployment-target 27.2 \
  --target-triple arm64-apple-macos27.2 \
  --source-file-list "$SOURCE_LIST" \
  --swift-const-vals-list "$CONST_LIST" \
  --binary-file "$UI_APP/Contents/MacOS/自动化指令" \
  --bundle-identifier com.automationcommands.app \
  --compile-time-extraction \
  --deployment-aware-processing \
  --no-app-shortcuts-localization
[[ -f "$METADATA_OUT/Metadata.appintents/extract.actionsdata" ]] || {
  echo "Siri 元数据生成失败：没有 extract.actionsdata" >&2
  exit 1
}
rm -rf "$UI_APP/Contents/Resources/Metadata.appintents"
ditto "$METADATA_OUT/Metadata.appintents" "$UI_APP/Contents/Resources/Metadata.appintents"

IPLIST="$UI_APP/Contents/Info.plist"
plutil -create xml1 "$IPLIST"
ipb() {
  local key="$1" type="$2" value="$3"
  /usr/libexec/PlistBuddy -c "Add :$key $type $value" "$IPLIST"
}
ipb CFBundlePackageType string APPL
ipb CFBundleInfoDictionaryVersion string 6.0
ipb CFBundleIdentifier string com.automationcommands.app
ipb CFBundleName string 自动化指令
ipb CFBundleDisplayName string 自动化指令
ipb CFBundleExecutable string 自动化指令
ipb CFBundleIconFile string AppIcon
ipb CFBundleIconName string AppIcon
ipb CFBundleShortVersionString string 2.3.13
ipb CFBundleVersion string 2612.24
ipb CFBundleDevelopmentRegion string zh-Hans
ipb LSMinimumSystemVersion string 27.2
ipb NSHighResolutionCapable bool true
ipb NSPrincipalClass string NSApplication
ipb LSApplicationCategoryType string public.app-category.education
ipb NSHumanReadableCopyright string "© 2026 自动化指令 · 保留一切权利"
ipb NSAppleEventsUsageDescription string "用于读取日历并写入课程、作业和个人日程。"
ipb NSCalendarsFullAccessUsageDescription string "用于读取系统日历，并将聊天中的课程、作业和个人日程写入你在设置中选择的日历。"
ipb NSCalendarsUsageDescription string "用于读取系统日历，并将聊天中的课程、作业和个人日程写入你选择的日历。"
ipb UNNotificationAlertStyle string alert
ipb NSUserNotificationAlertStyle string alert
ipb CFBundleGetInfoString string "自动化指令 · 保留一切权利"
/usr/libexec/PlistBuddy -c "Add :NSAppTransportSecurity dict" "$IPLIST"
/usr/libexec/PlistBuddy -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$IPLIST"
/usr/libexec/PlistBuddy -c "Add :NSAppTransportSecurity:NSAllowsArbitraryLoadsInWebContent bool true" "$IPLIST"
# 小组件点击后回到「日程看板 › 概述」的自定义 URL。
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes array" "$IPLIST"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:0 dict" "$IPLIST"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:0:CFBundleURLName string com.automationcommands.app" "$IPLIST"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes array" "$IPLIST"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes:0 string automationcommands" "$IPLIST"
printf 'APPL????' > "$UI_APP/Contents/PkgInfo"

# ---------- 桌面小组件：日程看板 › 概述 › 建议 ----------
WIDGET_APP="$UI_APP/Contents/PlugIns/AdviceWidget.appex"
mkdir -p "$WIDGET_APP/Contents/MacOS" "$WIDGET_APP/Contents/Resources"
# 用资源目录声明小组件原生背景色：浅色纯白、深色纯黑。
# NSWidgetBackgroundColorName 让小组件配置界面和系统默认底色都使用这个颜色。
xcrun actool --compile "$WIDGET_APP/Contents/Resources" --platform macosx \
  --minimum-deployment-target 27.2 --output-format human-readable-text \
  "$ROOT/Widget/WidgetAssets.xcassets"
# 手装 appex 需要 Xcode 的两半入口：@main 提供 WidgetKit 的注册代码，
# 链接器入口切换到扩展宿主（NSExtensionMain），否则 chronod 不会采用这个扩展。
swiftc -O -whole-module-optimization -parse-as-library -application-extension \
  -framework SwiftUI -framework WidgetKit -framework AppKit \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -o "$WIDGET_APP/Contents/MacOS/AdviceWidget" \
  "$WIDGET_SRC" "$ROOT/Sources/Core/AIAdviceCache.swift" "$WIDGET_SUPPORT_SRC"

WPLIST="$WIDGET_APP/Contents/Info.plist"
plutil -create xml1 "$WPLIST"
wpb() {
  local key="$1" type="$2" value="$3"
  /usr/libexec/PlistBuddy -c "Add :$key $type $value" "$WPLIST"
}
wpb CFBundlePackageType string XPC!
wpb CFBundleInfoDictionaryVersion string 6.0
wpb CFBundleIdentifier string com.automationcommands.app.advice
wpb CFBundleName string 自动化指令建议
wpb CFBundleDisplayName string 自动化指令建议
wpb CFBundleExecutable string AdviceWidget
wpb CFBundleShortVersionString string 2.3.13
wpb CFBundleVersion string 2612.24
wpb CFBundleDevelopmentRegion string zh-Hans
wpb LSMinimumSystemVersion string 27.2
/usr/libexec/PlistBuddy -c "Add :CFBundleSupportedPlatforms array" "$WPLIST"
/usr/libexec/PlistBuddy -c "Add :CFBundleSupportedPlatforms:0 string MacOSX" "$WPLIST"
/usr/libexec/PlistBuddy -c "Add :NSExtension dict" "$WPLIST"
/usr/libexec/PlistBuddy -c "Add :NSExtension:NSExtensionPointIdentifier string com.apple.widgetkit-extension" "$WPLIST"
wpb NSWidgetBackgroundColorName string WidgetBackgroundColor
wpb NSHumanReadableCopyright string "© 2026 自动化指令 · 保留一切权利"
printf 'XPC!????' > "$WIDGET_APP/Contents/PkgInfo"

xattr -cr "$WIDGET_APP" "$UI_APP"
# 先签小组件（带沙盒和只读快照路径），再签外层应用；外层不用 --deep，避免覆盖内层权限。
codesign --force --sign - --entitlements "$WIDGET_ENTITLEMENTS" "$WIDGET_APP"
codesign --force --sign -   --requirements '=designated => identifier "com.automationcommands.app"'   "$UI_APP"
codesign --verify --deep --strict --verbose=2 "$UI_APP"
echo "已生成：$UI_APP"
echo "已生成：$ENGINE_APP"
