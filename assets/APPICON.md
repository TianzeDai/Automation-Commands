# AppIcon 来源与重建

`AppIcon.icon` 是 Icon Composer 2 文档，没有手绘路径、手写渐变位图或自绘阴影。

- **主体形状**：Apple SF Symbols 的 `gearshape.arrow.trianglehead.2.clockwise.rotate.90`（齿轮 + 循环箭头）。`Assets/symbol.png` 只是用 AppKit 的 `NSImage(systemSymbolName:)` 把该原生符号栅格化为 1024×1024 的透明 PNG；整枚符号绕中心逆时针旋转 45°，让两个箭头三角位于左下—右上对角线，没有改动字形。
- **背景**：Icon Composer 的原生 `fill.linear-gradient`，从上方蓝绿到下方深海蓝，方向为 `(0.5, 0) → (0.5, 1)`。
- **主体填色**：Icon Composer 的原生图层渐变（浅冰青 → 水青）。
- **玻璃效果**：由 Icon Composer 2 原生渲染的 Specular（Outside）、Refractivity、Translucency、Blur Material 和 Chromatic Shadow；应用不绘制任何高光、折射或阴影位图。
- **外观变体**：Default、Dark、Tinted、Clear 都由 macOS 27 的图标管线从同一份 `.icon` 实时生成，不手写四套 PNG。

重新生成符号（可选）：

```bash
swift assets/render-symbol.swift assets/AppIcon.icon/Assets/symbol.png
```

重新编译图标栈：

```bash
./assets/build-icon.sh
```

该脚本用 `actool` 从 `AppIcon.icon` 编译 `AppIcon.car` 与 `AppIcon.icns`，并用 Icon Composer 自带的 `ictool`（`--design-generation 27`）导出 `icon.png`。

## 安装后刷新通知与系统图标缓存

只替换应用包里的 `Assets.car` / `AppIcon.icns` 还不够：Notification Center 和 `iconservicesagent` 会继续使用已经加载的旧图标。

1. 替换 `~/Applications/自动化指令.app`、`~/Applications/自动化指令引擎.app` 里的图标文件并重新签名，然后对两个应用执行 `lsregister -f`。
2. 结束 `iconservicesagent`，清掉 `$(getconf DARWIN_USER_CACHE_DIR)/com.apple.iconservices` 与 `.../com.apple.iconservicesagent` 这两个用户级缓存目录，再让系统按当前应用包重建缓存。
3. 重启 `NotificationCenter`、`Dock` 和 `Finder`，然后重新打开一次 `自动化指令.app`；应用启动时会删除旧的已送达通知，之后的新通知才会使用新图标。
