// 自动化指令 · SplitWidth

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

enum SplitWidth {
    /// 日程看板中栏（`NavigationSplitView` 的 content 列）的理想宽度。
    /// 右栏不存档，永远只占剩下的宽度。
    static let boardMiddleKey = "native_splitBoardMiddleWidth"
    /// 左侧导航栏的理想宽度；切换页面（两列/三列两套 NavigationSplitView）时共用。
    static let sidebarKey = "native_splitSidebarWidth"
}

/// 只把“用户真的拖过分隔线”造成的列宽写回 ideal：
/// 启动、切页、拖窗口边缘造成的列宽变化都不会覆盖用户存下的值。
@MainActor
final class SplitWidthRecorder: ObservableObject {
    private var lastCommitted: CGFloat?
    private var pending: CGFloat?
    private var pressStartX: CGFloat?
    private var didDrag = false
    private var lastWindowFrame: NSRect?
    private var dragStartWindowFrame: NSRect?
    private var commitHandler: ((CGFloat) -> Void)?
    private var mouseUpMonitor: Any?

    init() {
        mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            Task { @MainActor [weak self] in self?.flush() }
            return event
        }
    }

    func record(_ width: CGFloat, onCommit: @escaping (CGFloat) -> Void) {
        guard width >= 80 else { return }
        commitHandler = onCommit
        let windowFrame = NSApp.keyWindow?.frame
        defer { lastWindowFrame = windowFrame }

        guard NSEvent.pressedMouseButtons != 0 else {
            pressStartX = nil
            didDrag = false
            pending = nil
            return
        }

        let mouseX = NSEvent.mouseLocation.x
        if pressStartX == nil {
            pressStartX = mouseX
            dragStartWindowFrame = windowFrame
            didDrag = false
        }
        if let start = pressStartX, abs(mouseX - start) > 5 { didDrag = true }
        guard didDrag else { return }
        if let lastWindowFrame, let windowFrame, !windowFrame.equalTo(lastWindowFrame) { return }
        pending = width.rounded()
    }

    private func flush() {
        defer {
            pressStartX = nil
            didDrag = false
            lastWindowFrame = nil
            dragStartWindowFrame = nil
        }
        // 拖窗口边缘也会让列宽变化：只有窗口 frame 和按下时完全一致才算“拖分栏”。
        if let start = dragStartWindowFrame,
           let now = NSApp.keyWindow?.frame,
           !now.equalTo(start) {
            pending = nil
            return
        }
        guard let pending, pending != lastCommitted else { return }
        lastCommitted = pending
        commitHandler?(pending)
        self.pending = nil
    }
}

struct ColumnWidthReader: ViewModifier {
    let onWidth: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { onWidth(proxy.size.width) }
                    .onChange(of: proxy.size.width) { _, newWidth in
                        onWidth(newWidth)
                    }
            }
        )
    }
}

extension View {
    func readColumnWidth(_ onWidth: @escaping (CGFloat) -> Void) -> some View {
        modifier(ColumnWidthReader(onWidth: onWidth))
    }

    /// 右侧页面统一的顶部内容 padding：加在安全区底线与滚动内容之间，不动安全区本身。
    /// 顶部用单独的 `rightPageTopInset`，所有页面共用同一个值。
    @ViewBuilder
    func rightPageTopPadding(_ amount: CGFloat = rightPageTopInset) -> some View {
        if amount == 0 {
            self
        } else {
            contentMargins(.top, amount, for: .scrollContent)
        }
    }
}

/// The schedule tools are Python scripts. Use the system Python when it is
/// usable and fall back to a known installation (Homebrew or the Xcode
/// developer tools) when `/usr/bin/python3` cannot start.
