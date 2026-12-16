// 自动化指令 · ScheduleModels

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct ScheduleCategoryRule: Codable, Identifiable, Equatable {
    var category: String
    var calendar: String
    var reminders: [Int]

    var id: String { category }

    static let defaults: [ScheduleCategoryRule] = [
        ScheduleCategoryRule(category: "课程与考试", calendar: "课程与考试", reminders: [-60]),
        ScheduleCategoryRule(category: "作业", calendar: "作业", reminders: [-180, -60]),
        ScheduleCategoryRule(category: "个人", calendar: "个人", reminders: [-20])
    ]

    static let categoryOrder = ["课程与考试", "作业", "个人"]

    static func symbol(for category: String) -> String {
        switch category {
        case "课程与考试": return "graduationcap.fill"
        case "作业": return "checklist"
        default: return "person.fill"
        }
    }
}

struct ScheduleCategoryConfig: Codable {
    var version: Int
    var categories: [ScheduleCategoryRule]
}

/// 日程看板主动分析用的时间窗口：包含今天在内，过去 7 天和未来 7 天。
enum ScheduleWindow {
    static func advice(now: Date = Date()) -> (start: Date, end: Date) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 8, to: today)
            ?? today.addingTimeInterval(8 * 86_400)
        return (start, end)
    }
}

enum ScheduleReminderPreset {
    static let all: [(minutes: Int, title: String)] = [
        (0, String(localized: "日程开始时")),
        (-5, String(localized: "提前 5 分钟")),
        (-10, String(localized: "提前 10 分钟")),
        (-15, String(localized: "提前 15 分钟")),
        (-20, String(localized: "提前 20 分钟")),
        (-30, String(localized: "提前 30 分钟")),
        (-60, String(localized: "提前 1 小时")),
        (-120, String(localized: "提前 2 小时")),
        (-180, String(localized: "提前 3 小时")),
        (-1440, String(localized: "提前 1 天")),
        (-2880, String(localized: "提前 2 天")),
        (-10080, String(localized: "提前 1 周"))
    ]

    static func title(for minutes: Int) -> String {
        if minutes == 0 { return String(localized: "日程开始时") }
        // 预设值直接复用菜单文案，避免与列表里的单复数写法不一致。
        if let preset = all.first(where: { $0.minutes == minutes }) { return preset.title }
        let value = abs(minutes)
        let text: String
        if value % 10080 == 0 {
            text = String(format: String(localized: "%lld 周"), value / 10080)
        } else if value % 1440 == 0 {
            text = String(format: String(localized: "%lld 天"), value / 1440)
        } else if value % 60 == 0 {
            text = String(format: String(localized: "%lld 小时"), value / 60)
        } else {
            text = String(format: String(localized: "%lld 分钟"), value)
        }
        return minutes < 0
            ? String(format: String(localized: "提前 %@"), text)
            : String(format: String(localized: "延后 %@"), text)
    }
}
