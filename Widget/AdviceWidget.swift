// 自动化指令 · AdviceWidget
// macOS 桌面小组件：显示「日程看板 › 概述 › 建议」的 AI 建议；
// 大号布局在三建议下方显示「截止事项倒计时」（标题简化为「倒计时」）。
// 主应用把建议与倒计时分别镜像到 Application Support，小组件只读快照。

import AppKit
import SwiftUI
import WidgetKit

private let adviceDeepLink = URL(string: "automationcommands://schedule/overview")

// 沿用原生小组件的纵向渐变结构，主色换回应用原来的主题蓝。
private let widgetBlueTop = Color(red: 0x39 / 255.0, green: 0x8F / 255.0, blue: 1.0)
private let widgetBlueBase = Color(red: 0x28 / 255.0, green: 0x88 / 255.0, blue: 1.0)
private let widgetBlueBottom = Color(red: 0x1B / 255.0, green: 0x83 / 255.0, blue: 1.0)
private let widgetInk = Color(red: 0.03, green: 0.07, blue: 0.14)
private let widgetAccent = Color(red: 0.04, green: 0.20, blue: 0.48)
private let widgetPrimary = widgetInk
private let widgetSecondary = widgetInk.opacity(0.78)
private let widgetTertiary = widgetInk.opacity(0.55)
private let widgetIconBoxFill = Color.white.opacity(0.18)

struct AdviceWidgetEntry: TimelineEntry {
    let date: Date
    let content: AIAdviceContent?
    let deadlines: [AIWidgetDeadlineItem]
}

struct AdviceWidgetProvider: TimelineProvider {
    private static let sampleSuggestions: [AIAdviceSuggestion] = [
        AIAdviceSuggestion(text: "整理逾期作业清单，标出可补交项并联系老师", symbol: "list.bullet"),
        AIAdviceSuggestion(text: "提前到二教302，确认团生会材料与地点", symbol: "mappin.and.ellipse"),
        AIAdviceSuggestion(text: "用20分钟预习明天无机化学重点章节", symbol: "sparkles")
    ]

    private static let sampleDeadlines: [AIWidgetDeadlineItem] = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let now = Date()
        return [
            AIWidgetDeadlineItem(title: "英语写作作业 (iWrite)",
                                 deadline: formatter.string(from: now.addingTimeInterval(2 * 3600)),
                                 timeText: "今天 16:00",
                                 isCompleted: true),
            AIWidgetDeadlineItem(title: "微积分作业 P143",
                                 deadline: formatter.string(from: now.addingTimeInterval(6 * 3600)),
                                 timeText: "今天 20:00",
                                 isCompleted: false),
            AIWidgetDeadlineItem(title: "工程基础论文",
                                 deadline: formatter.string(from: now.addingTimeInterval(30 * 3600)),
                                 timeText: "明天 23:59",
                                 isCompleted: false)
        ]
    }()

    private static let sample = AIAdviceContent(suggestions: sampleSuggestions,
                                                 generatedAt: "",
                                                 windowSignature: nil)

    func placeholder(in context: Context) -> AdviceWidgetEntry {
        AdviceWidgetEntry(date: Date(), content: Self.sample, deadlines: Self.sampleDeadlines)
    }

    func getSnapshot(in context: Context, completion: @escaping (AdviceWidgetEntry) -> Void) {
        let content = AIAdviceCache.loadWidgetSnapshot() ?? (context.isPreview ? Self.sample : nil)
        let storedDeadlines = AIAdviceCache.loadWidgetDeadlines()
        let deadlines = storedDeadlines.isEmpty && context.isPreview ? Self.sampleDeadlines : storedDeadlines
        completion(AdviceWidgetEntry(date: Date(), content: content, deadlines: deadlines))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AdviceWidgetEntry>) -> Void) {
        let now = Date()
        let entry = AdviceWidgetEntry(date: now,
                                       content: AIAdviceCache.loadWidgetSnapshot(),
                                       deadlines: AIAdviceCache.loadWidgetDeadlines())
        // 建议按当前时刻变化，主应用写入新内容时也会立刻 reload；
        // 这里每半小时兜底刷新一次，保证跨过时间分桶后不会长期停在旧内容。
        let calendar = Calendar.current
        let minute = calendar.component(.minute, from: now)
        let delta = 30 - (minute % 30)
        let next = calendar.date(byAdding: .minute, value: delta == 0 ? 30 : delta, to: now)
            ?? now.addingTimeInterval(30 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct AdviceWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: AdviceWidgetEntry

    private var suggestions: [AIAdviceSuggestion] {
        entry.content?.suggestions ?? []
    }

    private var visibleSuggestions: [AIAdviceSuggestion] {
        family == .systemSmall ? Array(suggestions.prefix(1)) : Array(suggestions.prefix(3))
    }

    private var titleSize: CGFloat {
        family == .systemLarge ? 16 : 14
    }

    private var bodySize: CGFloat {
        switch family {
        case .systemSmall: return 12
        case .systemLarge: return 13
        default: return 12.5
        }
    }

    private var lineLimit: Int {
        family == .systemLarge ? 2 : 1
    }

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallLayout
            case .systemLarge:
                largeLayout
            default:
                mediumLayout
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(adviceDeepLink)
        .containerBackground(for: .widget) {
            widgetBackground
        }
    }

    /// 小号：唯一的建议图标放大放在左上角，建议文字放在图标下方并允许完整换行。
    private var smallLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let first = visibleSuggestions.first {
                HStack(alignment: .center, spacing: 8) {
                    iconBox(symbol: first.symbol, size: 44)
                    Text("建议")
                        .font(.system(size: titleSize, weight: .bold))
                        .foregroundStyle(widgetPrimary)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 8)
                Text(first.text)
                    .font(.system(size: bodySize, weight: .medium))
                    .foregroundStyle(widgetPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            } else {
                header
                emptyState
            }
        }
    }

    /// 中号：三条建议在固定高度内均匀铺开，最后一条贴近内容区底部。
    private var mediumLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if suggestions.isEmpty {
                emptyState
            } else {
                Spacer(minLength: 8)
                ForEach(Array(visibleSuggestions.enumerated()), id: \.offset) { index, suggestion in
                    row(suggestion)
                    if index < visibleSuggestions.count - 1 {
                        Spacer(minLength: 8)
                    }
                }
            }
        }
    }

    /// 大号：建议和「倒计时」用一致的分区标题样式，多余高度均匀分给各行间隙。
    private var largeLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if suggestions.isEmpty {
                emptyState
            } else {
                Spacer(minLength: 8)
                ForEach(Array(visibleSuggestions.enumerated()), id: \.offset) { index, suggestion in
                    row(suggestion)
                    if index < visibleSuggestions.count - 1 {
                        Spacer(minLength: 8)
                    }
                }
                if !entry.deadlines.isEmpty {
                    Spacer(minLength: 12)
                    deadlineHeader
                    Spacer(minLength: 8)
                    ForEach(Array(entry.deadlines.prefix(3).enumerated()), id: \.offset) { index, item in
                        deadlineRow(item)
                        if index < min(entry.deadlines.count, 3) - 1 {
                            Spacer(minLength: 8)
                        }
                    }
                }
                if let updated = updatedText {
                    Spacer(minLength: 8)
                    Text(updated)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(widgetTertiary)
                } else {
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var header: some View {
        sectionHeader(icon: "sparkles", title: "建议")
    }

    private var deadlineHeader: some View {
        sectionHeader(icon: "timer", title: "倒计时")
    }

    private func sectionHeader(icon: String, title: String) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: titleSize - 2, weight: .semibold))
                .foregroundStyle(widgetAccent)
            Text(title)
                .font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(widgetPrimary)
            Spacer(minLength: 0)
        }
    }

    private func row(_ suggestion: AIAdviceSuggestion) -> some View {
        HStack(alignment: .center, spacing: 8) {
            iconBox(symbol: suggestion.symbol, size: 24)
            Text(suggestion.text)
                .font(.system(size: bodySize, weight: .medium))
                .foregroundStyle(widgetPrimary)
                .lineLimit(lineLimit)
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func deadlineRow(_ item: AIWidgetDeadlineItem) -> some View {
        let countdown = deadlineCountdown(for: item)
        return HStack(alignment: .center, spacing: 8) {
            VStack(spacing: 0) {
                Text(countdown.value)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(widgetAccent)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(countdown.unit)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(widgetSecondary)
                    .lineLimit(1)
            }
            .frame(width: 48)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.title)
                        .font(.system(size: bodySize, weight: .medium))
                        .foregroundStyle(widgetPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                    if item.isCompleted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.green)
                    }
                }
                Text(item.timeText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(widgetSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func deadlineCountdown(for item: AIWidgetDeadlineItem, now: Date = Date()) -> (value: String, unit: String) {
        guard let deadline = parseDeadline(item.deadline) else { return ("—", "") }
        let seconds = deadline.timeIntervalSince(now)
        if seconds <= 0 {
            let elapsed = -seconds
            if elapsed < 3600 { return ("已逾期", "\(max(1, Int(elapsed / 60))) 分钟") }
            if elapsed < 86_400 { return ("已逾期", "\(max(1, Int(elapsed / 3600))) 小时") }
            return ("已逾期", "\(max(1, Int(elapsed / 86_400))) 天")
        }
        if seconds < 60 { return ("即将", "") }
        if seconds < 3600 { return ("\(Int(seconds / 60))", "分钟后") }
        if seconds < 86_400 { return ("\(Int(seconds / 3600))", "小时后") }
        return ("\(Int(seconds / 86_400))", "天后")
    }

    private func parseDeadline(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.date(from: raw)
    }

    private func iconBox(symbol: String, size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(widgetIconBoxFill)
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(widgetAccent)
        }
        .frame(width: size, height: size)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            Text("暂无 AI 建议")
                .font(.system(size: bodySize + 1, weight: .semibold))
                .foregroundStyle(widgetPrimary)
            Text("打开自动化指令查看")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(widgetSecondary)
            Spacer(minLength: 0)
        }
    }

    private var updatedText: String? {
        guard let raw = entry.content?.generatedAt, !raw.isEmpty else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        guard let date = parser.date(from: raw) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "更新于 HH:mm"
        return formatter.string(from: date)
    }

    private var widgetBackground: some View {
        LinearGradient(stops: [
            .init(color: widgetBlueTop, location: 0),
            .init(color: widgetBlueBase, location: 0.5),
            .init(color: widgetBlueBottom, location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
}

@main
struct AdviceWidgets: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AIAdviceCache.widgetKind, provider: AdviceWidgetProvider()) { entry in
            AdviceWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("日程建议")
        .description("显示最重要、最紧急的 AI 建议；大号还会列出截止事项倒计时。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
