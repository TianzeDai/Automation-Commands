// 自动化指令 · HumanDate

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

/// 统一的中文日期显示。
/// DateFormatter 创建成本高，这里按格式复用；只在主线程（视图与 AppModel）调用。
enum HumanDate {
    private static func make(_ format: String, locale: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: locale)
        f.dateFormat = format
        return f
    }

    /// 显示用格式一律走系统的本地化模板：中文仍是「12月10日」「21:33」，
    /// 英文则是 "Dec 10" / "9:33 PM"，不再把中文格式串写死在代码里。
    private static func makeTemplate(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = .current
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }

    private static let iso = make("yyyy-MM-dd'T'HH:mm:ss", locale: "en_US_POSIX")
    private static let spaceSeconds = make("yyyy-MM-dd HH:mm:ss", locale: "en_US_POSIX")
    private static let spaceMinutes = make("yyyy-MM-dd HH:mm", locale: "en_US_POSIX")
    private static let spaceDay = make("yyyy-MM-dd", locale: "en_US_POSIX")
    private static let clockFormatter = makeTemplate("jm")
    private static let monthDayFormatter = makeTemplate("MMMd")
    private static let yearMonthDayFormatter = makeTemplate("yMMMd")

    static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let d = iso.date(from: raw) { return d }
        if let d = spaceSeconds.date(from: raw) { return d }
        if let d = spaceMinutes.date(from: raw) { return d }
        return spaceDay.date(from: raw)
    }

    private static func absoluteDate(_ date: Date) -> String {
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: Date())
        return (sameYear ? monthDayFormatter : yearMonthDayFormatter).string(from: date)
    }

    private static func shortDate(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return String(localized: "今天") }
        if cal.isDateInTomorrow(date) { return String(localized: "明天") }
        if cal.isDateInYesterday(date) { return String(localized: "昨天") }
        return absoluteDate(date)
    }

    static func clock(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    static func dateTime(_ raw: String?) -> String {
        guard let date = parse(raw) else { return raw?.isEmpty == false ? raw! : "—" }
        return "\(shortDate(date)) \(clock(date))"
    }

    static func time(_ date: Date) -> String {
        "\(shortDate(date)) \(clock(date))"
    }

    static func range(start rawStart: String?, end rawEnd: String?) -> String {
        guard let start = parse(rawStart) else {
            return rawStart?.isEmpty == false ? rawStart! : "—"
        }
        guard let end = parse(rawEnd) else { return dateTime(rawStart) }
        let cal = Calendar.current
        if abs(end.timeIntervalSince(start)) < 1 {
            return "\(shortDate(start)) \(clock(start))"
        }
        if cal.component(.hour, from: start) == 0 && cal.component(.minute, from: start) == 0 &&
            ((cal.component(.hour, from: end) == 23 && cal.component(.minute, from: end) >= 59) ||
             (cal.isDate(end, inSameDayAs: cal.date(byAdding: .day, value: 1, to: start) ?? start) && cal.component(.hour, from: end) == 0)) {
            if cal.isDate(start, inSameDayAs: end) || cal.isDate(end, inSameDayAs: cal.date(byAdding: .day, value: 1, to: start) ?? start) {
                return String(format: String(localized: "%@ 全天"), shortDate(start))
            }
            return String(format: String(localized: "%@–%@ 全天"), absoluteDate(start), absoluteDate(end))
        }
        if cal.isDate(start, inSameDayAs: end) {
            return "\(shortDate(start)) \(clock(start))–\(clock(end))"
        }
        return "\(shortDate(start)) \(clock(start)) – \(shortDate(end)) \(clock(end))"
    }

    static func window(_ raw: String) -> String {
        let parts = raw.components(separatedBy: "→").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2 {
            return "\(dateTime(parts[0])) → \(dateTime(parts[1]))"
        }
        return raw
    }
}
