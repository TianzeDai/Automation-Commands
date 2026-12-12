import AppKit
import ObjectiveC

/// Dock 图标下方的进度条。
///
/// macOS 26/27 的 Dock 原生支持应用进度：应用只要把进度交给 AppKit 的
/// `-[NSApplication _displayProgressNotification:isIndeterminate:]`，
/// 进度条就由 Dock 自己绘制（Liquid Glass 胶囊轨道 + 浅色填充，位于图标正下方），
/// 外观与系统的下载/安装进度完全一致，不需要自绘。
///
/// 只有在取不到该入口的极旧系统上，才退回自绘视图。
@MainActor
final class DockProgressController {
    static let shared = DockProgressController()

    private static let notificationSelector = NSSelectorFromString("_displayProgressNotification:isIndeterminate:")
    private typealias ProgressReporter = @convention(c) (AnyObject, Selector, Float, ObjCBool) -> Void

    private lazy var reporter: ProgressReporter? = {
        guard let method = class_getInstanceMethod(NSApplication.self, Self.notificationSelector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: ProgressReporter.self)
    }()

    private var lastValue: Double?
    private var fallbackView: DockTileProgressView?

    /// `nil` 表示自动化没有在运行，Dock 收起进度条。
    func update(_ progress: Double?) {
        if let reporter {
            report(progress, with: reporter)
        } else {
            updateFallback(progress)
        }
    }

    /// 把进度交给系统：Dock 会在应用图标下方绘制原生进度条。
    /// 进度 1.0 等同于结束，Dock 会收起进度条。
    private func report(_ progress: Double?, with reporter: ProgressReporter) {
        guard let progress else {
            guard lastValue != nil else { return }
            lastValue = nil
            reporter(NSApp, Self.notificationSelector, 1, ObjCBool(false))
            return
        }
        let value = min(max(progress, 0), 1)
        if let lastValue, abs(lastValue - value) < 0.0005 { return }
        lastValue = value
        reporter(NSApp, Self.notificationSelector, Float(value), ObjCBool(false))
    }

    private func updateFallback(_ progress: Double?) {
        guard let progress else {
            if fallbackView != nil || lastValue != nil {
                NSApp.dockTile.contentView = nil
                NSApp.dockTile.display()
                fallbackView = nil
                lastValue = nil
            }
            return
        }
        let value = min(max(progress, 0), 1)
        if fallbackView == nil {
            let size = NSApp.dockTile.size
            let frame = NSRect(origin: .zero, size: size.width > 0 && size.height > 0 ? size : NSSize(width: 128, height: 128))
            fallbackView = DockTileProgressView(frame: frame)
            NSApp.dockTile.contentView = fallbackView
        }
        if let lastValue, abs(lastValue - value) < 0.0005 { return }
        lastValue = value
        fallbackView?.progress = value
        NSApp.dockTile.display()
    }
}

/// 仅作旧系统兜底：自绘图标 + 进度条。
final class DockTileProgressView: NSView {
    var progress: Double = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let icon = NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)
        icon?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)

        let inset: CGFloat = 10
        let barHeight: CGFloat = 7
        let track = NSRect(x: inset, y: 5, width: max(1, bounds.width - inset * 2), height: barHeight)
        let radius = barHeight / 2
        let background = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)
        NSColor.black.withAlphaComponent(0.45).setFill()
        background.fill()

        let fillWidth = max(0, track.width * min(max(progress, 0), 1))
        guard fillWidth > 0 else { return }
        let fillRect = NSRect(x: track.minX, y: track.minY, width: fillWidth, height: track.height)
        let fill = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)
        NSColor.controlAccentColor.setFill()
        fill.fill()
    }
}
