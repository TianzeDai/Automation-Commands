// 自动化指令 · ScheduleEntryModels

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

/// One important matter card: exam, meeting or trip.  The three kinds share
/// the same calendar-backed row, but each keeps its own SF Symbol so the
/// right-hand list and the countdown card stay readable at a glance.
enum ImportantMatterKind: String {
    case exam
    case meeting
    case trip

    var title: String {
        switch self {
        case .exam: return String(localized: "考试")
        case .meeting: return String(localized: "会议")
        case .trip: return String(localized: "行程")
        }
    }

    var symbol: String {
        switch self {
        case .exam: return "graduationcap.fill"
        case .meeting: return "bubble.left.and.bubble.right.fill"
        case .trip: return "airplane"
        }
    }

    private static let examWords = [
        "考试", "测验", "测试", "结业", "期中", "期末", "模拟考",
        "考核", "体测", "补考", "缓考", "四级", "六级", "CET"
    ]
    private static let examExclusions = ["报名", "宣讲", "分享", "截止", "DDL"]
    private static let meetingWords = [
        "会议", "开会", "例会", "组会", "班会", "团会", "团生会",
        "座谈会", "研讨会", "答辩", "面试", "评审会", "汇报会",
        "讨论会", "监考会"
    ]
    private static let tripWords = [
        "行程", "出差", "旅行", "旅游", "航班", "车次", "高铁", "动车",
        "飞机", "出发", "返程", "返校", "报到", "接送", "研学", "出行"
    ]

    /// Meeting/trip keywords are checked first so “考试监考会议” is a meeting
    /// and “考试行程” is a trip; plain exam titles still fall through to exam.
    static func classify(_ rawTitle: String) -> ImportantMatterKind? {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        if meetingWords.contains(where: title.contains) { return .meeting }
        if tripWords.contains(where: title.contains) { return .trip }
        guard examWords.contains(where: title.contains) else { return nil }
        if examExclusions.contains(where: title.contains) { return nil }
        return .exam
    }
}

struct UpcomingExam: Identifiable {
    let id: String
    let uid: String
    let kind: ImportantMatterKind
    let title: String
    let calendar: String
    let start: String
    let end: String
    let location: String
    let notes: String

    var startDate: Date? { HumanDate.parse(start) }
    var endDate: Date? { HumanDate.parse(end) }
    var requirements: [String] { ScheduleNotes.requirementLines(from: notes) }

}

/// Relative countdown text used by the 概述 summary cards.
enum CountdownText {
    /// Minutes / hours / days / weeks / months / years, following the ranges
    /// requested for the overview card.
    static func relative(to date: Date, now: Date = Date()) -> (value: String, unit: String) {
        let seconds = max(0, date.timeIntervalSince(now))
        if seconds < 3600 {
            return ("\(Int(seconds / 60))", String(localized: "分钟"))
        }
        if seconds < 86_400 {
            return ("\(Int(seconds / 3600))", String(localized: "小时"))
        }
        if seconds < 7 * 86_400 {
            return ("\(Int(seconds / 86_400))", String(localized: "天"))
        }
        if seconds < 30 * 86_400 {
            return ("\(Int(seconds / (7 * 86_400)))", String(localized: "周"))
        }
        if seconds < 365 * 86_400 {
            return ("\(Int(seconds / (30 * 86_400)))", String(localized: "月"))
        }
        return ("\(Int(seconds / (365 * 86_400)))", String(localized: "年"))
    }

    /// Deadline card: minutes within one hour, hours within one day, and
    /// whole days beyond that.  Every unit is truncated, not rounded up:
    /// 30 hours is 1 day, not 2.
    static func deadline(to date: Date, now: Date = Date()) -> (value: String, unit: String) {
        let seconds = max(0, date.timeIntervalSince(now))
        if seconds < 3600 {
            return ("\(Int(seconds / 60))", String(localized: "分钟"))
        }
        if seconds < 86_400 {
            return ("\(Int(seconds / 3600))", String(localized: "小时"))
        }
        return ("\(Int(seconds / 86_400))", String(localized: "天"))
    }
}

/// Calendar note helpers shared by the exam cards and the schedule editor.
/// Confirmed events keep their detailed requirements as “详细要求：” + “• …”
/// lines, the same canonical form the AI review writes.
enum ScheduleNotes {
    private static let fullTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static let clockTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func requirementLines(from notes: String) -> [String] {
        guard !notes.isEmpty else { return [] }
        let lines = notes.components(separatedBy: .newlines)
        guard let start = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("详细要求")
        }) else { return [] }
        var result: [String] = []
        for line in lines[(start + 1)...] {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("来源：") || text.hasPrefix("提醒：") ||
                text.hasPrefix("地点：") || text.hasPrefix("时间：") ||
                text.hasPrefix("DDL：") {
                break
            }
            guard let first = text.first, first == "•" || first == "-" else { continue }
            let value = text.dropFirst().trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { result.append(value) }
        }
        return result
    }

    static func merged(existing: String,
                       location: String?,
                       requirements: [String]?,
                       start: Date?,
                       end: Date?) -> String {
        let replaceLocation = !(location ?? "").isEmpty
        let replaceRequirements = !(requirements ?? []).isEmpty
        var cleaned: [String] = []
        var skippingRequirements = false
        for line in existing.components(separatedBy: .newlines) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if skippingRequirements {
                if text.hasPrefix("•") || text.hasPrefix("-") { continue }
                skippingRequirements = false
            }
            if text.hasPrefix("详细要求") {
                if replaceRequirements {
                    skippingRequirements = true
                    continue
                }
                cleaned.append(line)
                continue
            }
            if replaceLocation && (text.hasPrefix("地点：") || text.hasPrefix("地点:")) { continue }
            if start != nil && (text.hasPrefix("时间：") || text.hasPrefix("时间:")) { continue }
            cleaned.append(line)
        }
        while let last = cleaned.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            cleaned.removeLast()
        }
        if let start, let end {
            if Calendar.current.isDate(start, inSameDayAs: end) {
                cleaned.append("时间：\(fullTime.string(from: start))–\(clockTime.string(from: end))")
            } else {
                cleaned.append("时间：\(fullTime.string(from: start))–\(fullTime.string(from: end))")
            }
        }
        if replaceLocation, let location {
            cleaned.append("地点：\(location)")
        }
        if replaceRequirements, let requirements {
            cleaned.append("详细要求：")
            requirements.forEach { cleaned.append("• \($0)") }
        }
        return cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ScheduleEntry: Identifiable, Decodable {
    var title: String
    var calendar: String?
    var start: String?
    var end: String?
    var reason: String?
    var source: String?
    var evidence: String?
    var location: String?
    var alarm_note: String?
    var uid: String?
    var ai_direction: String?
    var ai_note: String?
    var ai_resolved: Bool?
    var requirements: String?
    var id: String { [title, start ?? "", reason ?? "", source ?? ""].joined(separator: "|") }
    var suggestedLocation: String {
        if let location, !location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return location
        }
        return Self.extractLocation(title: title, evidence: evidence ?? "")
    }
    var requirementLines: [String] {
        guard let requirements else { return [] }
        return requirements
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
    static func extractLocation(title: String, evidence: String) -> String {
        let text = title + " " + evidence
        let patterns = [
            #"(?:地点|地址|上课地点|活动地点)\s*[:：]\s*([^\n]{2,40})"#,
            #"(?:[一二三四五六七八九十\d]+教(?:学楼)?|综合楼|逸夫楼|教学楼|实验楼|学生综合服务楼|图书馆|体育馆|游泳馆|运动场|操场|大礼堂|报告厅|活动中心|食堂)\s*[A-Za-z]?\s*\d{1,4}\s*(?:室|教室)?"#,
            #"(?:东|西|南|北|新|老)?(?:体育馆|游泳馆|图书馆|大礼堂|报告厅|活动中心|运动场|操场|食堂)(?:[^\s，。；;、（(]{0,10}(?:馆|场|室))?"#,
            #"(?:腾讯会议|雨课堂|钉钉|Zoom|腾讯课堂|学习通|线上(?:会议)?)"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, range: range),
                  let hit = Range(match.range(at: match.numberOfRanges > 1 ? 1 : 0), in: text) else { continue }
            var value = String(text[hit])
            if let cut = value.range(of: #"于\s*\d{1,2}\s*月.*$"#, options: .regularExpression) {
                value.removeSubrange(cut)
            }
            value = value.replacingOccurrences(
                of: #"^[在：:，,。；;、\s]+|[：:，,。；;、\s]+$"#,
                with: "", options: .regularExpression)
            if !value.isEmpty { return value }
        }
        return ""
    }
    var hasTimeSpan: Bool {
        // A real interval (not a single moment) always shows start and end.
        guard let startDate, let endDate else { return false }
        return endDate.timeIntervalSince(startDate) > 60
    }
    var isDeadlineLike: Bool {
        // A real interval always wins: exams, classes and events span time.
        if hasTimeSpan {
            return false
        }
        let text = (title + " " + (reason ?? "") + " " + (calendar ?? "")).lowercased()
        let spanWords = ["考试", "测验", "测试", "答辩", "上课", "课程", "讲座", "会议",
                         "活动", "面试", "实验", "培训", "分享会", "宣讲", "招聘"]
        if spanWords.contains(where: { text.contains($0) }) { return false }
        let pointWords = ["ddl", "deadline", "截止", "提交", "作业", "报名截止"]
        if pointWords.contains(where: { text.contains($0) }) { return true }
        // A lone end time without a start is usually a deadline.
        if startDate == nil && endDate != nil { return true }
        return false
    }
    var isVoluntaryEntry: Bool {
        let text = reason ?? ""
        if text.isEmpty || text.contains("无法确认") { return false }
        if text.contains("按规则忽略") { return true }
        if text.range(of: "非学校硬性|非硬性|自愿|无需|不需要|不强制", options: .regularExpression) != nil { return true }
        if text.range(of: "学校硬性|必修|必须参加|硬性要求|教务|课程要求|班级通知|考试|作业|提交", options: .regularExpression) != nil { return false }
        return text.range(of: "需报名|报名类|招聘|社团招新|分享会|宣讲会|交流会|自愿讲座|自愿比赛", options: .regularExpression) != nil
    }
    var hasSpecificClockTime: Bool {
        let dates = [startDate, endDate].compactMap { $0 }
        guard !dates.isEmpty else { return false }
        return dates.contains {
            let comps = Calendar.current.dateComponents([.hour, .minute], from: $0)
            return (comps.hour ?? 0) != 0 || (comps.minute ?? 0) != 0
        }
    }
    var dayDedupKey: String {
        let clean = title.replacingOccurrences(of: "（[^）]*）|\\([^)]*\\)", with: "", options: .regularExpression)
        let day = start.map { String($0.prefix(10)) } ?? ""
        return clean.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression) + "|" + day
    }
    var startDate: Date? { HumanDate.parse(start) }
    var endDate: Date? { HumanDate.parse(end) }
    var isAllDay: Bool {
        guard let startDate, let endDate else { return false }
        let cal = Calendar.current
        return cal.component(.hour, from: startDate) == 0 && cal.component(.minute, from: startDate) == 0 &&
            (cal.component(.hour, from: endDate) == 23 ||
             (cal.component(.hour, from: endDate) == 0 && cal.component(.minute, from: endDate) == 0 && endDate > startDate))
    }
    var isPast: Bool {
        let now = Date()
        if isAllDay, let endDate { return endDate < now }
        if let startDate { return startDate < now }
        return false
    }
}

struct ScheduleReport: Decodable {
    var run_start: String
    var window: String
    var logs: String?
    var created: [ScheduleEntry]
    var updated: [ScheduleEntry]
    var pending: [ScheduleEntry]
    var skipped: [ScheduleEntry]
    var today: [ScheduleEntry]?
    var tomorrow: [ScheduleEntry]?
    var day_after: [ScheduleEntry]?
}

extension ScheduleEntry {
    /// 看板直接读取系统日历时构造的行；字段与报告里的 `calendar` 行保持一致。
    init(calendarEvent event: CalendarEventInfo, start: String, end: String) {
        self.init(title: event.title,
                  calendar: event.calendar,
                  start: start,
                  end: end,
                  reason: nil,
                  source: "calendar",
                  evidence: nil,
                  location: event.location.isEmpty ? nil : event.location,
                  alarm_note: nil,
                  uid: event.uid.isEmpty ? nil : event.uid,
                  ai_direction: nil,
                  ai_note: nil,
                  ai_resolved: nil,
                  requirements: nil)
    }
}
