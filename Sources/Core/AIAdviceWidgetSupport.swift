// 自动化指令 · AIAdviceWidgetSupport
// 主应用生成「建议」快照时，同时把可重新生成建议所需的日程上下文交给桌面小组件。
// 这个文件只依赖 Foundation，主 App 和 WidgetKit 扩展都会编译它。

import Foundation

struct AIWidgetAdviceEntry: Codable {
    var scheduleKey: String
    var title: String
    var start: String
    var end: String
    var calendar: String
    var location: String
    var isDeadline: Bool
}

/// 桌面小组件在不启动主 App 时，用这份日程快照 + 当前时间重新请求 AI 建议。
struct AIWidgetAdviceInput: Codable {
    var version: Int
    var generatedAt: String
    var entries: [AIWidgetAdviceEntry]
    var symbolPrompt: String
    var symbolNames: [String]
}

/// 主 App 写给桌面小组件的 AI 控制快照。小组件是独立进程，主 App
/// 退出后它也要遵守「启用 AI 调用」「降低 AI 调用次数」和每日用量上限。
struct AIWidgetAIControl: Codable, Equatable {
    var version: Int
    var enabled: Bool
    var reducedFrequency: Bool
    var dailyLimitReached: Bool
}

enum AIAdviceWidgetSupport {
    static let currentVersion = 1
    static let separator = "\u{1f}"
    /// 「降低 AI 调用次数」开启后的建议更新间隔。
    static let reducedFrequencyInterval: TimeInterval = 3 * 60 * 60

    private static let iso: DateFormatter = make("yyyy-MM-dd'T'HH:mm:ss", locale: "en_US_POSIX")
    private static let spaceSeconds: DateFormatter = make("yyyy-MM-dd HH:mm:ss", locale: "en_US_POSIX")
    private static let spaceMinutes: DateFormatter = make("yyyy-MM-dd HH:mm", locale: "en_US_POSIX")
    private static let spaceDay: DateFormatter = make("yyyy-MM-dd", locale: "en_US_POSIX")
    private static let windowDay: DateFormatter = make("yyyy-MM-dd", locale: "en_US_POSIX")
    private static let clockFormatter = makeTemplate("jm")
    private static let monthDayFormatter = makeTemplate("MMMd")
    private static let yearMonthDayFormatter = makeTemplate("yMMMd")

    private static func make(_ format: String, locale: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateFormat = format
        return formatter
    }

    private static func makeTemplate(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let date = iso.date(from: raw) { return date }
        if let date = spaceSeconds.date(from: raw) { return date }
        if let date = spaceMinutes.date(from: raw) { return date }
        return spaceDay.date(from: raw)
    }

    static func isoString(_ date: Date) -> String {
        iso.string(from: date)
    }

    static func timeBucket(_ date: Date, reducedFrequency: Bool = false) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute],
                                                         from: date)
        if reducedFrequency {
            // 3 小时一个桶：按本地时间把小时归到 00 / 03 / 06 … 的整点。
            let hour = ((components.hour ?? 0) / 3) * 3
            return String(format: "%04d-%02d-%02d %02d:00",
                          components.year ?? 0, components.month ?? 0, components.day ?? 0,
                          hour)
        }
        let minute = ((components.minute ?? 0) / 30) * 30
        return String(format: "%04d-%02d-%02d %02d:%02d",
                      components.year ?? 0, components.month ?? 0, components.day ?? 0,
                      components.hour ?? 0, minute)
    }

    static func isCurrentBucket(_ generatedAt: String?, now: Date = Date(),
                                reducedFrequency: Bool = false) -> Bool {
        guard let generatedAt, let date = parseDate(generatedAt) else { return false }
        if reducedFrequency {
            return now.timeIntervalSince(date) < reducedFrequencyInterval
        }
        return timeBucket(date) == timeBucket(now)
    }

    static func adviceWindow(now: Date = Date()) -> (start: Date, end: Date) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 8, to: today)
            ?? today.addingTimeInterval(8 * 86_400)
        return (start, end)
    }

    static func candidateEntries(from input: AIWidgetAdviceInput,
                                 now: Date = Date()) -> [AIWidgetAdviceEntry] {
        let window = adviceWindow(now: now)
        return input.entries.filter { entry in
            guard let start = parseDate(entry.start) else { return false }
            let end = parseDate(entry.end) ?? start
            return end >= window.start && start < window.end
        }.sorted { lhs, rhs in
            let l = parseDate(lhs.start) ?? .distantFuture
            let r = parseDate(rhs.start) ?? .distantFuture
            if l == r { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
            return l < r
        }
    }

    /// 与主 App 的 adviceSignature 保持一致：窗口 + 时间分桶 + 日程条目
    /// （普通模式 30 分钟一桶，降低 AI 调用次数时 3 小时一桶）。
    static func adviceSignature(for input: AIWidgetAdviceInput,
                                now: Date = Date(),
                                reducedFrequency: Bool = false) -> String {
        let window = adviceWindow(now: now)
        let entries = candidateEntries(from: input, now: now)
        var lines = ["\(windowDay.string(from: window.start))|\(windowDay.string(from: window.end))|\(timeBucket(now, reducedFrequency: reducedFrequency))"]
        lines.append(contentsOf: entries.map { entry in
            [entry.scheduleKey, entry.title, entry.start, entry.end,
             entry.calendar, entry.location,
             entry.isDeadline ? "ddl" : "event"].joined(separator: separator)
        })
        return lines.joined(separator: "\n")
    }

    private static func shortDate(_ date: Date, now: Date) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return "今天" }
        if cal.isDateInTomorrow(date) { return "明天" }
        if cal.isDateInYesterday(date) { return "昨天" }
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
        return (sameYear ? monthDayFormatter : yearMonthDayFormatter).string(from: date)
    }

    private static func clock(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    private static func rangeText(start rawStart: String,
                                  end rawEnd: String,
                                  now: Date) -> String {
        guard let start = parseDate(rawStart) else {
            return rawStart.isEmpty ? "—" : rawStart
        }
        guard let end = parseDate(rawEnd) else {
            return "\(shortDate(start, now: now)) \(clock(start))"
        }
        let cal = Calendar.current
        if abs(end.timeIntervalSince(start)) < 1 {
            return "\(shortDate(start, now: now)) \(clock(start))"
        }
        if cal.isDate(start, inSameDayAs: end) {
            return "\(shortDate(start, now: now)) \(clock(start))–\(clock(end))"
        }
        return "\(shortDate(start, now: now)) \(clock(start)) – \(shortDate(end, now: now)) \(clock(end))"
    }

    static func context(for input: AIWidgetAdviceInput, now: Date) -> String {
        let entries = candidateEntries(from: input, now: now)
        guard !entries.isEmpty else { return "（窗口内没有日程）" }
        return entries.map { entry in
            let start = parseDate(entry.start) ?? now
            let end = parseDate(entry.end) ?? start
            var tags: [String] = []
            if end < now {
                tags.append(entry.isDeadline ? "已逾期" : "已结束")
            } else if start <= now {
                tags.append("进行中")
            } else {
                tags.append("即将")
            }
            if entry.isDeadline { tags.append("DDL") }
            if !entry.calendar.isEmpty { tags.append(entry.calendar) }
            let location = entry.location.isEmpty ? "" : " 地点：\(entry.location)"
            return "- \(rangeText(start: entry.start, end: entry.end, now: now)) \(entry.title)（\(tags.joined(separator: "，"))）\(location)"
        }.joined(separator: "\n")
    }

    static func prompt(for input: AIWidgetAdviceInput, now: Date) -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "zh_CN")
        timeFormatter.dateFormat = "yyyy年M月d日 EEEE HH:mm"
        let snapshot = parseDate(input.generatedAt).map { timeFormatter.string(from: $0) } ?? "未知"
        return """
        你是校园日程与行动规划助手。当前的具体时刻：\(timeFormatter.string(from: now))。
        下面是用户日历中过去 7 天到未来 7 天（含今天）的日程，按时间排序；已完成的 DDL 已排除。过去已经结束的日程只作为背景参考。这份日程数据快照生成于：\(snapshot)。
        \(context(for: input, now: now))

        请结合当前的具体时刻和这些日程，给出当下最值得马上做的三件具体事情。它们必须是马上可以执行的具体行动，不是日程条目；不要只是重复日程标题。
        要求：
        1. 结合现在是星期几、几点几分判断此刻适合做什么（例如深夜优先安排能立刻收尾、不影响休息的事）；
        2. 优先考虑即将截止或已经逾期的作业/DDL、接下来几小时内的课程/考试/会议，以及需要现在准备的复习或整理；
        3. 必须把当前最重要、最紧急、最应该马上做的一件事放在第一条；第二、三条按紧迫程度递减排列（小号桌面小组件只显示第一条，看板也按这个顺序显示）；
        4. 每条说明“做什么、做到什么程度”，不超过 40 个汉字；
        5. 为每条建议从下面的 SF Symbols 清单中选一个最能表达意思的图标，symbol 必须原样复制清单中的名称；
        6. 只输出严格 JSON，不要 Markdown，不要解释：
        {"suggestions":[{"text":"...","symbol":"..."},...]}
        【可选 SF Symbols（共 \(input.symbolNames.count) 个）】
        \(input.symbolPrompt)
        """
    }

    static func validatedSuggestions(from reply: AIAdvicePayload,
                                     input: AIWidgetAdviceInput) -> [AIAdviceSuggestion] {
        let allowedSymbols = Set(input.symbolNames)
        var suggestions: [AIAdviceSuggestion] = []
        var seen = Set<String>()
        for item in reply.suggestions {
            guard suggestions.count < 3 else { break }
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, seen.insert(text).inserted else { continue }
            let rawSymbol = item.symbol.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowercased = rawSymbol.lowercased()
            let symbol: String
            if allowedSymbols.contains(rawSymbol) {
                symbol = rawSymbol
            } else if allowedSymbols.contains(lowercased) {
                symbol = lowercased
            } else {
                symbol = "sparkles"
            }
            suggestions.append(AIAdviceSuggestion(text: text, symbol: symbol))
        }
        return suggestions
    }
}
