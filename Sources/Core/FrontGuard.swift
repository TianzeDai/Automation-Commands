// 自动化指令 · FrontGuard
//
// 无人值守提取期间，把「聊天 App 抢前台」这件事在毫秒级按回去。
//
// 后台点击（bgclick）只负责把点击送进目标进程、不抬升窗口；但微信/QQ/企业微信
// 内部仍会自己调用 SetFrontProcess：微信在首次加载服务号/公众号网页、QQ 在弹出
// 独立会话窗口时都会这么做。这个动作发生在聊天 App 的进程里，事件注入拦不住，
// 所以这里监听系统激活通知：一旦被守卫的聊天 App 成为前台，立刻把前台还给
// 用户原本正在用的 App，让键盘输入和窗口层级马上回到原处。
//
// 注意：激活动作交给 bin/activate 助手完成。macOS 14 之后，前台 App 之外的
// 普通 GUI App 直接调用 NSRunningApplication.activate 会被系统忽略（本守卫
// 实测踩过），而独立助手进程的激活请求不受这个限制。

import AppKit
import CoreGraphics
import Foundation

final class FrontGuard {
    static let shared = FrontGuard()

    /// 需要守卫的聊天 App。命中后不会让它们保持前台。
    static let chatBundleIDs: Set<String> = [
        "com.tencent.xinWeChat",
        "com.tencent.qq",
        "com.tencent.WeWorkMac",
    ]
    private static let chatNames: Set<String> = ["微信", "QQ", "企业微信"]

    private let workspace = NSWorkspace.shared
    private var observer: NSObjectProtocol?
    private var pollTimer: Timer?

    /// 最近一个非聊天前台 App：首选归还目标。运行中用户换了 App 也会跟着换。
    private var fallbackPID: pid_t = 0
    /// 无人值守开始前用户所在的 App：上面的目标退出时用它兜底。
    private var keeperPID: pid_t = 0
    private var active = false
    private var restoring = false
    /// 用户主动切到聊天 App 后，守卫暂停一段时间，避免把人按回旧窗口。
    private var suspendUntil: Date?
    private var restoreTimes: [Date] = []
    private var restoreCount = 0
    /// 一次「被抢」事件里最多重试几次，抢不回来就等下一次激活通知。
    private var attempts = 0

    private init() {}

    var isActive: Bool { active }

    /// 需要用户手动登录时，暂时不再把聊天 App 按回后台：
    /// 登录窗口刚被抬到前台，守卫如果继续工作会立刻把它压回去。
    /// 与「用户主动点了聊天窗口」共用同一个让位机制。
    func pause(for seconds: TimeInterval) {
        guard active else { return }
        suspendUntil = Date().addingTimeInterval(seconds)
        log("pause \(Int(seconds))s for login")
    }

    /// 用 bin/activate 助手激活聊天 App。macOS 14+ 普通 GUI App 直接
    /// 调 NSRunningApplication.activate 会被系统忽略，助手进程不受限制。
    func activateChatApp(_ bundleID: String) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return }
        _ = activate(app)
    }

    /// 手动登录结束（或超时跳过）：恢复守卫，并把前台交还给运行前用户
    /// 所在的 App。聊天窗口留在后台而不是隐藏——隐藏后的窗口无法再用
    /// 后台点击读取，提取只能继续在“可见但在后面”的状态下进行。
    func resumeAndReturnToKeeper() {
        guard active else { return }
        suspendUntil = nil
        if let target = preferredTarget(), !isAutomationApp(target) {
            _ = activate(target)
        }
        log("manual login finished, returning to keeper")
    }

    /// 开始守卫。`keeper` 为空时取当前前台 App；如果用户本来就停在聊天 App 里，
    /// 就没有可归还的目标，直接不启动（避免自我拉锯）。
    func start(keeper: NSRunningApplication?) {
        stop()
        var target = keeper ?? workspace.frontmostApplication
        if let app = target, Self.isChat(app) { target = nil }
        if let app = target, app.activationPolicy != .regular { target = nil }
        if target == nil, let menuApp = workspace.menuBarOwningApplication,
           menuApp.activationPolicy == .regular, !Self.isChat(menuApp) {
            target = menuApp
        }
        keeperPID = target?.processIdentifier ?? 0
        fallbackPID = keeperPID
        active = true
        observer = workspace.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.handleActivation(app)
        }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.pollFrontmost()
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        log("start keeper=\(keeperPID) \(target?.localizedName ?? "-")")
    }

    func stop() {
        if let observer {
            workspace.notificationCenter.removeObserver(observer)
        }
        observer = nil
        pollTimer?.invalidate()
        pollTimer = nil
        if active {
            log("stop restores=\(restoreCount)")
        }
        active = false
        restoring = false
        suspendUntil = nil
        keeperPID = 0
        fallbackPID = 0
        restoreTimes.removeAll()
        restoreCount = 0
        attempts = 0
    }

    // MARK: - 内部

    private func handleActivation(_ app: NSRunningApplication) {
        guard active else { return }
        if Self.isChat(app) {
            attempts = 0
            restore(reason: "activate", front: app)
            return
        }
        // 用户自己切到了别的 App：把归还目标跟着换过去，不要把他按回旧窗口。
        if app.activationPolicy == .regular, !app.isTerminated {
            fallbackPID = app.processIdentifier
        }
    }

    private func pollFrontmost() {
        guard active, let front = workspace.frontmostApplication else { return }
        if Self.isChat(front) {
            restore(reason: "poll", front: front)
        }
    }

    /// 把前台还给用户。连续被抢时限流，避免菜单栏来回闪。
    private func restore(reason: String, front: NSRunningApplication?) {
        guard active, !restoring else { return }
        if let suspendUntil, Date() < suspendUntil { return }
        // 用户刚用鼠标自己点了聊天窗口：这是主动切换，不是被抢，让给他。
        // 判定要同时满足「有真实点击」和「点击落在该聊天窗口里」，否则用户在
        // 别的 App 里点鼠标时，微信自抢前台会被误判成用户操作。
        if let front, userClicked(front) {
            suspendUntil = Date().addingTimeInterval(90)
            log("yield user click, guard paused 90s reason=\(reason)")
            return
        }
        let now = Date()
        restoreTimes = restoreTimes.filter { now.timeIntervalSince($0) < 2.0 }
        guard restoreTimes.count < 10 else { return }
        guard attempts < 5, let target = preferredTarget() else { return }
        if workspace.frontmostApplication?.processIdentifier == target.processIdentifier { return }

        restoring = true
        attempts += 1
        restoreTimes.append(now)
        restoreCount += 1
        if isAutomationApp(target) {
            // 自动化指令自己是归还目标时，绝不能 activate：激活会把主窗口
            // 抬到最前，无人值守时看起来就是「自动化指令的窗口闪一下」。
            // 把抢前台的聊天 App 再藏回去，让 macOS 自然地把焦点还给原来的 App。
            front?.hide()
            log("hide chat->\(front?.localizedName ?? "-") reason=\(reason)")
        } else {
            let launched = activate(target)
            log("restore->\(target.localizedName ?? "\(target.processIdentifier)") reason=\(reason) via=\(launched ? "helper" : "none")")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.restoring = false
            guard let front = self.workspace.frontmostApplication else { return }
            if Self.isChat(front) {
                self.restore(reason: reason + "-retry", front: front)
            } else {
                self.attempts = 0
            }
        }
    }

    /// 用户是否刚用真实鼠标点了这个 App 的窗口。
    /// 后台点击走 CGEventPostToPid，不经过 HID 事件源，所以不会污染这个判断。
    private func userClicked(_ app: NSRunningApplication) -> Bool {
        let since = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDown)
        guard since >= 0, since < 0.5 else { return false }
        guard let event = CGEvent(source: nil) else { return false }
        let point = event.location   // 全局坐标，原点在主屏左上角
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return false }
        for info in windows {
            guard let owner = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  owner == app.processIdentifier else { continue }
            guard let raw = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw) else { continue }
            if bounds.contains(point) { return true }
        }
        return false
    }

    /// 自动化指令自己（这个进程 / 这个 bundle）不能作为「激活归还」的目标。
    private func isAutomationApp(_ app: NSRunningApplication) -> Bool {
        app.processIdentifier == ProcessInfo.processInfo.processIdentifier
            || app.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    private func preferredTarget() -> NSRunningApplication? {
        let candidates: [NSRunningApplication?] = [
            NSRunningApplication(processIdentifier: fallbackPID),
            NSRunningApplication(processIdentifier: keeperPID),
        ]
        for case let app? in candidates {
            if app.isTerminated || Self.isChat(app) { continue }
            if app.activationPolicy != .regular { continue }
            return app
        }
        return nil
    }

    /// 交给 bin/activate 助手：独立进程的激活请求不受 GUI App 的激活策略限制。
    private func activate(_ app: NSRunningApplication) -> Bool {
        guard let bid = app.bundleIdentifier, let helper = Self.activateHelper() else { return false }
        let process = Process()
        process.executableURL = helper
        process.arguments = [bid]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    private static func activateHelper() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("bin/activate"))
        }
        candidates.append(URL(fileURLWithPath: AppPaths.scriptsDirectory + "/Shared/bin/activate"))
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    private static func isChat(_ app: NSRunningApplication) -> Bool {
        if let bid = app.bundleIdentifier, chatBundleIDs.contains(bid) { return true }
        return chatNames.contains(app.localizedName ?? "")
    }

    private func log(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(message)\n"
        let path = AppPaths.dataDirectory + "/front_guard.log"
        let url = URL(fileURLWithPath: path)
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let attrs = try? fm.attributesOfItem(atPath: path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > 200_000 {
            try? "".write(to: url, atomically: true, encoding: .utf8)
        }
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}
