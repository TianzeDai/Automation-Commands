// 自动化指令 · DeadlineReminder
// 截止时刻询问通知的共享标识和回调载荷。AppModel 负责排期/更新标题，
// AutomationNotifier 负责注册系统动作并把用户的选择送回来。

import Foundation

enum DeadlineReminder {
    /// 通知分类：截止时刻的“已完成 / 还没完成”询问。
    static let categoryIdentifier = "DEADLINE_CHECK"
    static let completedActionIdentifier = "DEADLINE_COMPLETED"
    static let notCompletedActionIdentifier = "DEADLINE_NOT_COMPLETED"

    /// 所有截止提醒通知的 identifier 前缀；重新排期时只清理这一组。
    static let notificationPrefix = "ddl-deadline-"

    static let userInfoKey = "deadlineKey"
    static let userInfoUID = "deadlineUID"
    static let userInfoTitle = "deadlineTitle"
    static let userInfoTime = "deadlineTime"

    static func notificationIdentifier(for scheduleKey: String) -> String {
        notificationPrefix + scheduleKey
    }
}

/// 用户在截止通知上做出的选择。
struct DeadlineReminderAction {
    let scheduleKey: String
    let uid: String
    let displayTitle: String
    let deadline: Date
    /// true = 已完成；false = 还没完成。
    let completed: Bool
}
