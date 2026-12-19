// 自动化指令 · AppDelegate

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

@MainActor
final class AutomationProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var process: Process?
    nonisolated(unsafe) private var cancelled = false

    nonisolated func begin(_ p: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if cancelled { return false }
        process = p
        return true
    }

    nonisolated func finish(_ p: Process) {
        lock.lock(); defer { lock.unlock() }
        if process === p { process = nil }
    }

    nonisolated var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    nonisolated func reset() {
        lock.lock(); defer { lock.unlock() }
        cancelled = false
        process = nil
    }

    nonisolated func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        process?.terminate()
        process = nil
    }
}

final class AutomationNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AutomationNotifier()
    var onStop: (() -> Void)?
    var onDelay: (() -> Void)?
    var onAllowSchedule: (() -> Void)?
    var onDeclineSchedule: (() -> Void)?
    var onOpenScheduleReport: (() -> Void)?
    var onRetryIncomplete: (() -> Void)?
    var onSkipIncomplete: (() -> Void)?
    var onStopAILookup: (() -> Void)?
    var onLoginCompleted: (() -> Void)?
    var onOpenLoginWindow: (() -> Void)?
    var onDeadlineAction: ((DeadlineReminderAction) -> Void)?
    private let categoryID = "AUTOMATION_RUNNING"
    private let scheduleCategoryID = "AUTOMATION_SCHEDULE_RUNNING"
    private let schedulePermissionCategoryID = "AUTOMATION_SCHEDULE_PERMISSION"
    private let completionCategoryID = "SCHEDULE_COMPLETE"
    private let incompleteCategoryID = "AUTOMATION_INCOMPLETE"
    private let aiLookupCategoryID = "AUTOMATION_AI_LOOKUP"
    private let loginCategoryID = "AUTOMATION_LOGIN_REQUIRED"
    private let loginNoWindowCategoryID = "AUTOMATION_LOGIN_REQUIRED_NO_WINDOW"
    private let stopAILookupActionID = "STOP_AI_LOOKUP"
    private let dismissAILookupActionID = "DISMISS_AI_LOOKUP"
    private let loginCompletedActionID = "LOGIN_COMPLETED"
    private let openLoginWindowActionID = "OPEN_LOGIN_WINDOW"
    private let stopActionID = "STOP_AUTOMATION"
    private let allowScheduleActionID = "ALLOW_SCHEDULE"
    private let declineScheduleActionID = "DECLINE_SCHEDULE"
    private let delayActionID = "DELAY_15_MINUTES"
    private let retryActionID = "RETRY_AUTOMATION"
    private let skipActionID = "SKIP_AUTOMATION"
    private var currentID: String?
    private var schedulePermissionID: String?
    private var incompleteID: String?
    private var aiLookupID: String?
    private var aiLookupTimeout: DispatchWorkItem?
    private var loginID: String?
    private var pendingLoginCompleted = false
    private var pendingOpenLoginWindow = false
    private var pendingOpenScheduleReport = false
    private var pendingRetryIncomplete = false
    private var pendingSkipIncomplete = false
    private var pendingAllowSchedule = false
    private var pendingDeclineSchedule = false
    private var pendingDeadlineActions: [DeadlineReminderAction] = []

    func setup() {
        let center = UNUserNotificationCenter.current()
        // 截止提醒要从上一次启动一直留到真正截止；只清掉自动化运行通知，
        // 不能把 ddl-deadline-* 一起清掉。
        center.getDeliveredNotifications { notifications in
            let ids = notifications.map(\.request.identifier)
                .filter { !$0.hasPrefix(DeadlineReminder.notificationPrefix) }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier)
                .filter { !$0.hasPrefix(DeadlineReminder.notificationPrefix) }
            if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
        }
        center.delegate = self
        let stop = UNNotificationAction(identifier: stopActionID, title: String(localized: "停止"), options: [.destructive])
        let delay = UNNotificationAction(identifier: delayActionID, title: String(localized: "15分钟后运行"), options: [])
        let normal = UNNotificationCategory(identifier: categoryID, actions: [stop], intentIdentifiers: [], options: [])
        let scheduled = UNNotificationCategory(identifier: scheduleCategoryID, actions: [stop, delay], intentIdentifiers: [], options: [])
        let allowSchedule = UNNotificationAction(identifier: allowScheduleActionID,
                                                 title: String(localized: "允许操作"),
                                                 options: [])
        let declineSchedule = UNNotificationAction(identifier: declineScheduleActionID,
                                                   title: String(localized: "停止"),
                                                   options: [.destructive])
        let schedulePermission = UNNotificationCategory(identifier: schedulePermissionCategoryID,
                                                        actions: [allowSchedule, declineSchedule, delay],
                                                        intentIdentifiers: [], options: [])
        let completed = UNNotificationCategory(identifier: completionCategoryID, actions: [], intentIdentifiers: [], options: [])
        let retry = UNNotificationAction(identifier: retryActionID, title: String(localized: "重新执行当前任务"), options: [])
        let skip = UNNotificationAction(identifier: skipActionID, title: String(localized: "跳过"), options: [.destructive])
        let incomplete = UNNotificationCategory(identifier: incompleteCategoryID, actions: [retry, skip], intentIdentifiers: [], options: [])
        let stopAI = UNNotificationAction(identifier: stopAILookupActionID, title: String(localized: "停止"), options: [.destructive])
        let dismissAI = UNNotificationAction(identifier: dismissAILookupActionID, title: String(localized: "关闭"), options: [])
        let aiLookup = UNNotificationCategory(identifier: aiLookupCategoryID, actions: [stopAI, dismissAI], intentIdentifiers: [], options: [])
        let loginDone = UNNotificationAction(identifier: loginCompletedActionID, title: String(localized: "登录完成"), options: [])
        let openLogin = UNNotificationAction(identifier: openLoginWindowActionID, title: String(localized: "打开登录窗口"), options: [])
        let login = UNNotificationCategory(identifier: loginCategoryID, actions: [loginDone, openLogin], intentIdentifiers: [], options: [])
        let loginNoWindow = UNNotificationCategory(identifier: loginNoWindowCategoryID, actions: [loginDone], intentIdentifiers: [], options: [])
        let deadlineDone = UNNotificationAction(identifier: DeadlineReminder.completedActionIdentifier,
                                                title: String(localized: "已完成"),
                                                options: [])
        let deadlineNotDone = UNNotificationAction(identifier: DeadlineReminder.notCompletedActionIdentifier,
                                                  title: String(localized: "还没完成"),
                                                  options: [])
        let deadline = UNNotificationCategory(identifier: DeadlineReminder.categoryIdentifier,
                                              actions: [deadlineDone, deadlineNotDone],
                                              intentIdentifiers: [], options: [])
        center.setNotificationCategories([normal, scheduled, schedulePermission, completed, incomplete, aiLookup, login, loginNoWindow, deadline])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// 定时聊天日程提取的询问通知：允许操作 / 停止 / 15 分钟后运行。
    /// 由 AppModel 在 1 秒内没有收到选择时自行启动，通知本身也会被移除。
    func askSchedulePermission(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        if let schedulePermissionID {
            center.removeDeliveredNotifications(withIdentifiers: [schedulePermissionID])
            center.removePendingNotificationRequests(withIdentifiers: [schedulePermissionID])
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = schedulePermissionCategoryID
        content.interruptionLevel = .timeSensitive
        let id = "schedule-permission-\(UUID().uuidString)"
        schedulePermissionID = id
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func dismissSchedulePermission() {
        guard let schedulePermissionID else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [schedulePermissionID])
        center.removePendingNotificationRequests(withIdentifiers: [schedulePermissionID])
        self.schedulePermissionID = nil
    }

    func begin(name: String, body: String, allowDelay: Bool = false) {
        let center = UNUserNotificationCenter.current()
        if let currentID { center.removeDeliveredNotifications(withIdentifiers: [currentID]) }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "自动化指令正在运行")
        content.body = body
        content.sound = .default
        content.categoryIdentifier = allowDelay ? scheduleCategoryID : categoryID
        content.interruptionLevel = .timeSensitive
        content.userInfo = ["automation": name]
        let id = "automation-\(UUID().uuidString)"
        currentID = id
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func showNotice(title: String, body: String, route: String? = nil) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(body.prefix(300))
        content.sound = .default
        content.categoryIdentifier = completionCategoryID
        content.threadIdentifier = "automation-notice"
        if let route { content.userInfo = ["route": route] }
        center.add(UNNotificationRequest(identifier: "notice-\(UUID().uuidString)",
                                         content: content, trigger: nil))
    }

    /// 聊天软件未登录：等待超时后以错误通知收尾，而不是静默返回 0 条。
    func showChatLoginFailed(apps: [String], seconds: Int) {
        guard !apps.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        let names = apps.joined(separator: String(localized: "、"))
        content.title = String(format: String(localized: "%@未登录，聊天日程提取未完成"), names)
        content.body = String(format: String(localized: "已等待 %lld 秒仍未完成登录。请完成登录后重新运行；其他聊天软件已继续处理。"),
                              seconds)
        content.sound = .default
        content.categoryIdentifier = completionCategoryID
        content.threadIdentifier = "automation-notice"
        content.interruptionLevel = .timeSensitive
        let id = "chat-login-failed-\(UUID().uuidString)"
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func showScheduleCompletion(created: Int, pending: Int, voluntary: Int) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = String(localized: "聊天日程提取完成")
        content.body = String(format: String(localized: "新增 %lld 项 · 待确认 %lld 项 · 需报名 %lld 项"),
                              created, pending, voluntary)
        content.sound = .default
        content.categoryIdentifier = completionCategoryID
        content.userInfo = ["route": "scheduleReport"]
        let id = "schedule-complete-\(UUID().uuidString)"
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func showCourseImportCompletion(_ result: CourseImportResult) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = result.ok ? String(localized: "课程录入完成") : String(localized: "课程录入失败")
        if result.ok {
            var parts = [String(format: String(localized: "课程 %lld 项"), result.course_added)]
            if result.exam_added > 0 || !result.exams.isEmpty {
                parts.append(String(format: String(localized: "考试 %lld 项"), result.exam_added))
            }
            if !result.exams.isEmpty {
                let names = result.exams.prefix(5).map { $0.title }.joined(separator: String(localized: "；"))
                let more = result.exams.count > 5
                    ? String(format: String(localized: " 等 %lld 场"), result.exams.count) : ""
                parts.append(String(format: String(localized: "%@%@"), names, more))
            }
            content.body = parts.joined(separator: " · ")
        } else {
            content.body = String(format: String(localized: "录入失败：%@"), result.message)
        }
        content.sound = .default
        content.categoryIdentifier = completionCategoryID
        center.add(UNNotificationRequest(identifier: "course-import-\(UUID().uuidString)", content: content, trigger: nil))
    }

    func showCourseImportFailure(_ message: String) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = String(localized: "课程录入失败")
        content.body = String(message.prefix(300))
        content.sound = .default
        content.categoryIdentifier = completionCategoryID
        center.add(UNNotificationRequest(identifier: "course-import-\(UUID().uuidString)", content: content, trigger: nil))
    }

    func showCompletionMissing(site: String, title: String) {
        let center = UNUserNotificationCenter.current()
        if let incompleteID { center.removeDeliveredNotifications(withIdentifiers: [incompleteID]) }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "没有检测到完成标记")
        let skipped = String(localized: " · 已自动跳过并继续下一个")
        content.body = title.isEmpty ? site + skipped : site + " · " + title + skipped
        content.sound = .default
        content.categoryIdentifier = incompleteCategoryID
        content.interruptionLevel = .timeSensitive
        let id = "incomplete-\(UUID().uuidString)"
        incompleteID = id
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func showScheduleAIDirection(title: String, direction: String) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = String(localized: "再审核完成：时间仍不明确")
        content.body = title.isEmpty ? direction : "\(title) · \(direction)"
        content.sound = .default
        content.categoryIdentifier = completionCategoryID
        content.userInfo = ["route": "scheduleReport"]
        center.add(UNNotificationRequest(identifier: "ai-direction-\(UUID().uuidString)", content: content, trigger: nil))
    }

    func showLoginRequired(site: String, title: String, allowLoginWindow: Bool) {
        let center = UNUserNotificationCenter.current()
        if let loginID { center.removeDeliveredNotifications(withIdentifiers: [loginID]) }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "等待登录后才能继续")
        let paused = String(localized: " · 自动化已暂停操作")
        let hint = String(localized: " · 登录后点击“登录完成”")
        content.body = site + (title.isEmpty ? paused : " · " + title) + hint
        content.sound = .default
        content.categoryIdentifier = allowLoginWindow ? loginCategoryID : loginNoWindowCategoryID
        content.interruptionLevel = .timeSensitive
        let id = "login-required-\(UUID().uuidString)"
        loginID = id
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func dismissLogin() {
        guard let loginID else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [loginID])
        self.loginID = nil
    }

    func showAILookupRunning(title: String) {
        let center = UNUserNotificationCenter.current()
        aiLookupTimeout?.cancel()
        if let aiLookupID { center.removeDeliveredNotifications(withIdentifiers: [aiLookupID]) }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "AI 正在再审核日程")
        let detail = String(localized: "核对时间、地点与详细要求")
        content.body = title.isEmpty ? detail : "\(title) · \(detail)"
        content.sound = .default
        content.categoryIdentifier = aiLookupCategoryID
        content.interruptionLevel = .active
        let id = "ai-lookup-\(UUID().uuidString)"
        aiLookupID = id
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.aiLookupID == id else { return }
            self.aiLookupTimeout = nil
            DispatchQueue.main.async { self.onStopAILookup?() }
        }
        aiLookupTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: timeout)
    }

    func endAILookup() {
        aiLookupTimeout?.cancel()
        aiLookupTimeout = nil
        let center = UNUserNotificationCenter.current()
        if let aiLookupID {
            center.removeDeliveredNotifications(withIdentifiers: [aiLookupID])
            center.removePendingNotificationRequests(withIdentifiers: [aiLookupID])
        }
        center.getDeliveredNotifications { notifications in
            let ids = notifications
                .map(\.request.identifier)
                .filter { $0.hasPrefix("ai-lookup-") }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
        center.getPendingNotificationRequests { requests in
            let ids = requests
                .map(\.identifier)
                .filter { $0.hasPrefix("ai-lookup-") }
            if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
        }
        self.aiLookupID = nil
    }

    func dismissIncomplete() {
        guard let incompleteID else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [incompleteID])
        self.incompleteID = nil
    }

    func flushPendingActions() {
        if pendingOpenScheduleReport {
            pendingOpenScheduleReport = false
            onOpenScheduleReport?()
        }
        if pendingRetryIncomplete {
            pendingRetryIncomplete = false
            onRetryIncomplete?()
        }
        if pendingSkipIncomplete {
            pendingSkipIncomplete = false
            onSkipIncomplete?()
        }
        if pendingLoginCompleted {
            pendingLoginCompleted = false
            onLoginCompleted?()
        }
        if pendingOpenLoginWindow {
            pendingOpenLoginWindow = false
            onOpenLoginWindow?()
        }
        if pendingAllowSchedule {
            pendingAllowSchedule = false
            onAllowSchedule?()
        }
        if pendingDeclineSchedule {
            pendingDeclineSchedule = false
            onDeclineSchedule?()
        }
        if !pendingDeadlineActions.isEmpty {
            let actions = pendingDeadlineActions
            pendingDeadlineActions.removeAll()
            for action in actions { onDeadlineAction?(action) }
        }
    }

    func end() {
        guard let currentID else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [currentID])
        center.removePendingNotificationRequests(withIdentifiers: [currentID])
        self.currentID = nil
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == loginCompletedActionID {
            DispatchQueue.main.async {
                if let handler = self.onLoginCompleted { handler() }
                else { self.pendingLoginCompleted = true }
            }
        } else if response.actionIdentifier == openLoginWindowActionID {
            DispatchQueue.main.async {
                if let handler = self.onOpenLoginWindow { handler() }
                else { self.pendingOpenLoginWindow = true }
            }
        } else if response.actionIdentifier == stopAILookupActionID || response.actionIdentifier == dismissAILookupActionID {
            DispatchQueue.main.async { self.onStopAILookup?() }
        } else if response.actionIdentifier == stopActionID {
            DispatchQueue.main.async { self.onStop?() }
        } else if response.actionIdentifier == allowScheduleActionID {
            DispatchQueue.main.async {
                if let handler = self.onAllowSchedule { handler() }
                else { self.pendingAllowSchedule = true }
            }
        } else if response.actionIdentifier == declineScheduleActionID {
            DispatchQueue.main.async {
                if let handler = self.onDeclineSchedule { handler() }
                else { self.pendingDeclineSchedule = true }
            }
        } else if response.actionIdentifier == delayActionID {
            DispatchQueue.main.async { self.onDelay?() }
        } else if response.actionIdentifier == retryActionID {
            DispatchQueue.main.async {
                if let handler = self.onRetryIncomplete { handler() }
                else { self.pendingRetryIncomplete = true }
            }
        } else if response.actionIdentifier == skipActionID {
            DispatchQueue.main.async {
                if let handler = self.onSkipIncomplete { handler() }
                else { self.pendingSkipIncomplete = true }
            }
        } else if response.actionIdentifier == DeadlineReminder.completedActionIdentifier
                    || response.actionIdentifier == DeadlineReminder.notCompletedActionIdentifier {
            if let action = deadlineAction(from: response) {
                DispatchQueue.main.async {
                    if let handler = self.onDeadlineAction { handler(action) }
                    else { self.pendingDeadlineActions.append(action) }
                }
            }
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
                  response.notification.request.content.userInfo["route"] as? String == "scheduleReport" {
            DispatchQueue.main.async {
                if let handler = self.onOpenScheduleReport { handler() }
                else { self.pendingOpenScheduleReport = true }
            }
        }
        completionHandler()
    }

    private func deadlineAction(from response: UNNotificationResponse) -> DeadlineReminderAction? {
        let info = response.notification.request.content.userInfo
        guard let key = info[DeadlineReminder.userInfoKey] as? String, !key.isEmpty,
              let title = info[DeadlineReminder.userInfoTitle] as? String else { return nil }
        let time = (info[DeadlineReminder.userInfoTime] as? Double)
            ?? (info[DeadlineReminder.userInfoTime] as? NSNumber)?.doubleValue
        guard let time else { return nil }
        let uid = info[DeadlineReminder.userInfoUID] as? String ?? ""
        return DeadlineReminderAction(
            scheduleKey: key,
            uid: uid,
            displayTitle: title,
            deadline: Date(timeIntervalSince1970: time),
            completed: response.actionIdentifier == DeadlineReminder.completedActionIdentifier)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let model = AppModel.shared
    private var automationMenu: NSMenu?
    private var libraryMenu: NSMenu?
    private var menuGuardObserver: NSObjectProtocol?
    private var scheduledTask: String?
    private var scheduledPollTimer: Timer?
    private var scheduledHideTimer: Timer?
    /// 小组件的 automationcommands:// 链接；等 SwiftUI 窗口挂载后统一处理。
    private var pendingOpenURLs: [URL] = []
    private var scheduledStartedAt: Date?
    private var scheduledInactiveAt: Date?
    private var scheduledPIDURL: URL {
        URL(fileURLWithPath: AppPaths.dataDirectory + "/app.pid")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 窗口一出现就按上次的尺寸/位置显示，不做系统自带的“先缩后放”开场动画。
        for window in NSApp.windows { window.animationBehavior = .none }
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--scheduled-task"), arguments.indices.contains(index + 1) {
            scheduledTask = arguments[index + 1]
        }
        if let task = scheduledTask {
            if anotherAppInstanceIsRunning() {
                NSApp.terminate(nil)
                return
            }
            writeAppPID()
            AutomationNotifier.shared.setup()
            AutomationNotifier.shared.onStop = { [weak self] in
                Task { @MainActor in self?.model.stopEverything() }
            }
            AutomationNotifier.shared.onDelay = { [weak self] in
                Task { @MainActor in self?.model.handleDelayNotificationAction() }
            }
            AutomationNotifier.shared.onAllowSchedule = { [weak self] in
                Task { @MainActor in self?.model.allowPendingDailySchedule() }
            }
            AutomationNotifier.shared.onDeclineSchedule = { [weak self] in
                Task { @MainActor in self?.model.declinePendingDailySchedule() }
            }
            AutomationNotifier.shared.onOpenScheduleReport = { [weak self] in
                Task { @MainActor in self?.openScheduleReport() }
            }
            AutomationNotifier.shared.onRetryIncomplete = { [weak self] in
                Task { @MainActor in self?.model.retryIncompleteAutomation() }
            }
            AutomationNotifier.shared.onSkipIncomplete = { [weak self] in
                Task { @MainActor in self?.model.skipIncompleteAutomation() }
            }
            AutomationNotifier.shared.onStopAILookup = { [weak self] in
                Task { @MainActor in self?.model.cancelAILookup() }
            }
            AutomationNotifier.shared.onLoginCompleted = { [weak self] in
                Task { @MainActor in self?.model.loginCompleted() }
            }
            AutomationNotifier.shared.onOpenLoginWindow = { [weak self] in
                Task { @MainActor in self?.model.openLoginWindowForCurrent() }
            }
            AutomationNotifier.shared.onDeadlineAction = { [weak self] action in
                Task { @MainActor in self?.model.handleDeadlineNotificationAction(action) }
            }
            AutomationNotifier.shared.flushPendingActions()
            NSApp.setActivationPolicy(.accessory)
            scheduledHideTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
                for window in NSApp.windows { window.orderOut(nil) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.runScheduledTask(task)
            }
            return
        }
        writeAppPID()
        ScheduledTaskInstaller.shared.sync()
        AutomationNotifier.shared.setup()
        AutomationNotifier.shared.onStop = { [weak self] in
            Task { @MainActor in self?.model.stopEverything() }
        }
        AutomationNotifier.shared.onDelay = { [weak self] in
            Task { @MainActor in self?.model.handleDelayNotificationAction() }
        }
        AutomationNotifier.shared.onAllowSchedule = { [weak self] in
            Task { @MainActor in self?.model.allowPendingDailySchedule() }
        }
        AutomationNotifier.shared.onDeclineSchedule = { [weak self] in
            Task { @MainActor in self?.model.declinePendingDailySchedule() }
        }
        AutomationNotifier.shared.onOpenScheduleReport = { [weak self] in
            Task { @MainActor in self?.openScheduleReport() }
        }
        AutomationNotifier.shared.onRetryIncomplete = { [weak self] in
            Task { @MainActor in self?.model.retryIncompleteAutomation() }
        }
        AutomationNotifier.shared.onSkipIncomplete = { [weak self] in
            Task { @MainActor in self?.model.skipIncompleteAutomation() }
        }
        AutomationNotifier.shared.onStopAILookup = { [weak self] in
            Task { @MainActor in self?.model.cancelAILookup() }
        }
        AutomationNotifier.shared.onLoginCompleted = { [weak self] in
            Task { @MainActor in self?.model.loginCompleted() }
        }
        AutomationNotifier.shared.onOpenLoginWindow = { [weak self] in
            Task { @MainActor in self?.model.openLoginWindowForCurrent() }
        }
        AutomationNotifier.shared.onDeadlineAction = { [weak self] action in
            Task { @MainActor in self?.model.handleDeadlineNotificationAction(action) }
        }
        AutomationNotifier.shared.flushPendingActions()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            AutomationNotifier.shared.flushPendingActions()
        }
        installAboutMenu()
        installUtilityMenus()
        launchEngine()
        menuGuardObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didUpdateNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.ensureUtilityMenus() }
        }
        for delay in [0.3, 1.0, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.ensureUtilityMenus()
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.model.startNoteCleanupIfNeeded()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if let window = NSApp.windows.first {
                WindowCloseGuard.shared.install(on: window)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func writeAppPID() {
        try? FileManager.default.createDirectory(
            at: scheduledPIDURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? "\(getpid())".write(to: scheduledPIDURL, atomically: true, encoding: .utf8)
    }

    private func anotherAppInstanceIsRunning() -> Bool {
        guard let text = try? String(contentsOf: scheduledPIDURL, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid != getpid() else { return false }
        return kill(pid, 0) == 0
    }

    private func runScheduledTask(_ task: String) {
        scheduledStartedAt = Date()
        switch task {
        case "chat":
            model.checkDailySchedule()
        case "course-import":
            model.checkCourseImportSchedule()
        default:
            finishScheduledTask()
            return
        }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkScheduledTaskFinished(task) }
        }
        RunLoop.main.add(timer, forMode: .common)
        scheduledPollTimer = timer
    }

    private func checkScheduledTaskFinished(_ task: String) {
        guard let started = scheduledStartedAt, Date().timeIntervalSince(started) > 2 else { return }
        let active = task == "chat" ? model.scheduleRunning : model.courseImportRunning
        let delayed = task == "chat" && model.isScheduleDelayPending
        if active || delayed {
            scheduledInactiveAt = nil
            return
        }
        if scheduledInactiveAt == nil { scheduledInactiveAt = Date() }
        if let inactiveAt = scheduledInactiveAt, Date().timeIntervalSince(inactiveAt) >= 2.5 {
            finishScheduledTask()
        }
    }

    private func finishScheduledTask() {
        scheduledPollTimer?.invalidate()
        scheduledPollTimer = nil
        scheduledHideTimer?.invalidate()
        scheduledHideTimer = nil
        AutomationNotifier.shared.end()
        if let text = try? String(contentsOf: scheduledPIDURL, encoding: .utf8),
           Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) == Int(getpid()) {
            try? FileManager.default.removeItem(at: scheduledPIDURL)
        }
        NSApp.terminate(nil)
    }

    private func installAboutMenu() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }
        for item in appMenu.items where item.action == #selector(NSApplication.orderFrontStandardAboutPanel(_:)) {
            item.target = self
            item.action = #selector(showAboutPanel)
        }
    }

    @objc private func showAboutPanel() {
        // 关于页只保留开发者署名，不再附带个人邮箱或邮件链接。
        let credits = NSAttributedString(
            string: "\(String(localized: "开发者"))：TianzeDai",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: String(localized: "自动化指令"),
            .applicationVersion: "2.3.13",
            .version: "2612.24",
            .credits: credits
        ])
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 自定义菜单只在对不上时重建。位置以 AppKit 自己的 `windowsMenu` 为准，
    /// 不比对标题，所以换系统语言不需要在这里维护任何翻译。
    private func ensureUtilityMenus() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let autoTitle = String(localized: "自动化")
        let libraryTitle = String(localized: "资料库")
        let autoAttached = automationMenu.map { menu in
            mainMenu.items.contains { $0.submenu === menu }
        } ?? false
        let libraryAttached = libraryMenu.map { menu in
            mainMenu.items.contains { $0.submenu === menu }
        } ?? false
        if autoAttached, libraryAttached,
           automationMenu?.title == autoTitle,
           libraryMenu?.title == libraryTitle {
            return
        }
        installUtilityMenus()
    }

    private func installUtilityMenus() {
        guard let mainMenu = NSApp.mainMenu else { return }
        // Reuse the two submenus; only their top-level positions are rebuilt.
        let autoTitle = String(localized: "自动化")
        let libraryTitle = String(localized: "资料库")
        let auto = automationMenu ?? NSMenu(title: autoTitle)
        auto.title = autoTitle
        auto.delegate = self
        auto.autoenablesItems = false
        let library = libraryMenu ?? NSMenu(title: libraryTitle)
        library.title = libraryTitle
        library.delegate = self
        library.autoenablesItems = false
        let stale = mainMenu.items.filter { $0.submenu === auto || $0.submenu === library }
        stale.forEach(mainMenu.removeItem)
        let autoItem = NSMenuItem(title: autoTitle, action: nil, keyEquivalent: "")
        autoItem.submenu = auto
        let libraryItem = NSMenuItem(title: libraryTitle, action: nil, keyEquivalent: "")
        libraryItem.submenu = library
        // 插在系统的「显示」和「窗口」之间：用 AppKit 的 windowsMenu 定位，
        // 和菜单标题、系统语言都无关。
        let insertAt = NSApp.windowsMenu
            .flatMap { windowMenu in mainMenu.items.firstIndex { $0.submenu === windowMenu } }
            ?? mainMenu.items.count
        mainMenu.insertItem(autoItem, at: insertAt)
        mainMenu.insertItem(libraryItem, at: insertAt + 1)
        automationMenu = auto
        libraryMenu = library
        rebuildAutomationMenu()
        rebuildLibraryMenu()
    }

    private func rebuildAutomationMenu() {
        guard let menu = automationMenu else { return }
        menu.removeAllItems()
        for id in model.visibleAutomationOrder {
            guard let page = model.page(for: id) else { continue }
            let item = NSMenuItem(title: model.automationName(id),
                                  action: #selector(selectAutomationFromMenu(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.image = NSImage(systemSymbolName: model.automationIcon(id), accessibilityDescription: nil)
            item.state = model.selection == page ? .on : .off
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            let empty = NSMenuItem(title: String(localized: "没有可用的自动化"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
    }

    private func rebuildLibraryMenu() {
        guard let menu = libraryMenu else { return }
        menu.removeAllItems()
        let entries: [(String, String, Page)] = [
            ("scheduleReport", String(localized: "日程看板"), .scheduleReport),
            ("report", String(localized: "课程讨论看板"), .report),
            ("status", String(localized: "监视器"), .status)
        ]
        let symbols = ["report": "bubble.left.and.bubble.right",
                       "scheduleReport": "calendar",
                       "status": "speedometer"]
        for (id, title, page) in entries {
            let item = NSMenuItem(title: title,
                                  action: #selector(selectLibraryFromMenu(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.image = NSImage(systemSymbolName: symbols[id] ?? "doc", accessibilityDescription: nil)
            item.state = model.selection == page ? .on : .off
            menu.addItem(item)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === automationMenu { rebuildAutomationMenu() }
        if menu === libraryMenu { rebuildLibraryMenu() }
    }

    @objc private func selectAutomationFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let page = model.page(for: id) else { return }
        model.selectPage(page)
        NSApp.activate(ignoringOtherApps: true)
        WindowBridge.main?.makeKeyAndOrderFront(nil)
    }

    @objc private func selectLibraryFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        switch id {
        case "report": model.selectPage(.report)
        case "scheduleReport": model.selectPage(.scheduleReport)
        case "status": model.selectPage(.status)
        default: return
        }
        NSApp.activate(ignoringOtherApps: true)
        WindowBridge.main?.makeKeyAndOrderFront(nil)
    }

    @MainActor
    private func openScheduleReport() {
        model.selection = .scheduleReport
        model.reloadScheduleReport()
        NSApp.activate(ignoringOtherApps: true)
        if let window = WindowBridge.main {
            window.makeKeyAndOrderFront(nil)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            WindowBridge.main?.makeKeyAndOrderFront(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 桌面小组件通过自定义 URL 打开「日程看板 › 概述」。
    /// 不再走 SwiftUI 的 onOpenURL：单 Window 场景在外部链接到达时会被系统
    /// 收起到后台，必须在这里显式把主窗口带回前台。
    func application(_ application: NSApplication, open urls: [URL]) {
        let links = urls.filter { $0.scheme == "automationcommands" }
        guard !links.isEmpty else { return }
        pendingOpenURLs.append(contentsOf: links)
        DispatchQueue.main.async { [weak self] in
            self?.handlePendingOpenURLs()
        }
    }

    private func handlePendingOpenURLs() {
        guard !pendingOpenURLs.isEmpty else { return }
        pendingOpenURLs.removeAll()
        guard scheduledTask == nil else { return }
        model.selection = .scheduleReport
        model.scheduleReportCategory = "overview"
        model.refreshAIAdviceIfNeeded()
        if let window = WindowBridge.main {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        // 冷启动时 URL 可能早于主窗口挂载；等窗口出现后再把应用和窗口一起带到前台。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            WindowBridge.main?.makeKeyAndOrderFront(nil)
            self?.activateApplication()
        }
    }

    private func activateApplication() {
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window = sender.windows.first { window.makeKeyAndOrderFront(nil) }
        sender.activate(ignoringOtherApps: true)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 退出前再存一次主窗口 frame，保证“下次打开就是上次的大小”。
        WindowBridge.main?.saveFrame(usingName: "main")
        AutomationNotifier.shared.endAILookup()
        if scheduledTask == nil {
            ScheduledTaskInstaller.shared.sync()
        }
        if let text = try? String(contentsOf: scheduledPIDURL, encoding: .utf8),
           Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) == Int(getpid()) {
            try? FileManager.default.removeItem(at: scheduledPIDURL)
        }
        let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.automationcommands.engine"
        )
        for app in running where !app.isTerminated { app.terminate() }
    }

    private func launchEngine() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let engine = home
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("自动化指令引擎.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: engine.path) else {
            NSLog("Engine not found at %@", engine.path)
            return
        }
        let alreadyRunning = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.automationcommands.engine"
        ).contains { !$0.isTerminated }
        if alreadyRunning { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: engine, configuration: config) { _, error in
            if let error { NSLog("Could not launch engine: %@", error.localizedDescription) }
        }
    }
}

enum WindowBridge {
    static weak var main: NSWindow?
}

struct WindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            WindowBridge.main = window
            WindowCloseGuard.shared.install(on: window)
            // 窗口大小永远以用户上次拖动后的尺寸为准：AppKit 的 frame autosave
            // 在窗口创建时恢复上次的 frame，这里再显式绑定一次同样的名字，
            // 防止 SwiftUI 先用默认尺寸铺开再被恢复；`animationBehavior = .none`
            // 让窗口回来后直接到位，不再做二次尺寸动画。
            window.animationBehavior = .none
            window.setFrameAutosaveName("main")
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

final class WindowCloseGuard: NSObject, NSWindowDelegate {
    static let shared = WindowCloseGuard()
    func install(on window: NSWindow) {
        if window.delegate !== self { window.delegate = self }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // 关窗（不退出）也把当前 frame 写回存档，下次打开还是这个大小。
        sender.saveFrame(usingName: "main")
        sender.orderOut(nil)
        return false
    }
}

// MARK: - Schedule board columns
