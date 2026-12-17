// 自动化指令 · AdviceWidget
// macOS 桌面小组件：显示「日程看板 › 概述 › 建议」的 AI 建议；
// 大号布局在三建议下方再显示「接下来」卡片的前三条非全天日程。
// 主应用把建议与「接下来」分别镜像到 Application Support，小组件只读快照。

import AppKit
import SwiftUI
import WidgetKit

private let adviceDeepLink = URL(string: "automationcommands://schedule/overview")
private let overviewBlue = Color(red: 0x28 / 255.0, green: 0x88 / 255.0, blue: 1.0)

struct AdviceWidgetEntry: TimelineEntry {
    let date: Date
    let content: AIAdviceContent?
    let nextUp: [AIWidgetNextUpItem]
}

struct AdviceWidgetProvider: TimelineProvider {
    private static let sampleSuggestions: [AIAdviceSuggestion] = [
        AIAdviceSuggestion(text: "整理逾期作业清单，标出可补交项并联系老师", symbol: "list.bullet"),
        AIAdviceSuggestion(text: "提前到二教302，确认团生会材料与地点", symbol: "mappin.and.ellipse"),
        AIAdviceSuggestion(text: "用20分钟预习明天无机化学重点章节", symbol: "sparkles")
    ]

    private static let sampleNextUp: [AIWidgetNextUpItem] = [
        AIWidgetNextUpItem(title: "团生会", timeText: "今天 14:30–15:30", location: "二教302", symbol: "person.fill"),
        AIWidgetNextUpItem(title: "大学英语视听说（高级）（1-2节）", timeText: "明天 08:00–09:40", location: "三教C104", symbol: "graduationcap.fill"),
        AIWidgetNextUpItem(title: "无机及分析化学A（3-4节）", timeText: "明天 10:00–11:40", location: "二教403", symbol: "graduationcap.fill")
    ]

    private static let sample = AIAdviceContent(suggestions: sampleSuggestions,
                                                 generatedAt: "",
                                                 windowSignature: nil)

    func placeholder(in context: Context) -> AdviceWidgetEntry {
        AdviceWidgetEntry(date: Date(), content: Self.sample, nextUp: Self.sampleNextUp)
    }

    func getSnapshot(in context: Context, completion: @escaping (AdviceWidgetEntry) -> Void) {
        let content = AIAdviceCache.loadWidgetSnapshot() ?? (context.isPreview ? Self.sample : nil)
        let storedNextUp = AIAdviceCache.loadWidgetNextUp()
        let nextUp = storedNextUp.isEmpty && context.isPreview ? Self.sampleNextUp : storedNextUp
        completion(AdviceWidgetEntry(date: Date(), content: content, nextUp: nextUp))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AdviceWidgetEntry>) -> Void) {
        let now = Date()
        let entry = AdviceWidgetEntry(date: now,
                                       content: AIAdviceCache.loadWidgetSnapshot(),
                                       nextUp: AIAdviceCache.loadWidgetNextUp())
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
        case .systemSmall: return 13
        case .systemLarge: return 13
        default: return 12.5
        }
    }

    private var lineLimit: Int {
        switch family {
        case .systemSmall: return 2
        case .systemLarge: return 2
        default: return 1
        }
    }

    private var iconSize: CGFloat {
        family == .systemSmall ? 26 : 24
    }

    var body: some View {
        Group {
            if family == .systemSmall {
                smallLayout
            } else {
                regularLayout
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(adviceDeepLink)
        .containerBackground(for: .widget) {
            widgetBackground
        }
    }

    /// 小号只有一个建议：标题下方留白，让这一条建议在剩余空间里纵向居中。
    private var smallLayout: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if suggestions.isEmpty {
                emptyState
            } else {
                Spacer(minLength: 4)
                ForEach(Array(visibleSuggestions.enumerated()), id: \.offset) { _, suggestion in
                    row(suggestion)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var regularLayout: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if suggestions.isEmpty {
                emptyState
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(visibleSuggestions.enumerated()), id: \.offset) { _, suggestion in
                        row(suggestion)
                    }
                }
                if family == .systemLarge, !entry.nextUp.isEmpty {
                    nextUpSection
                }
                Spacer(minLength: 0)
                if family == .systemLarge, let updated = updatedText {
                    Text(updated)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: titleSize - 2, weight: .semibold))
                .foregroundStyle(overviewBlue)
            Text("建议")
                .font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
    }

    private func row(_ suggestion: AIAdviceSuggestion) -> some View {
        HStack(alignment: .center, spacing: 8) {
            iconBox(symbol: suggestion.symbol, size: iconSize)
            Text(suggestion.text)
                .font(.system(size: bodySize, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(lineLimit)
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var nextUpSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 5) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(overviewBlue)
                Text("接下来")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(entry.nextUp.prefix(3).enumerated()), id: \.offset) { _, item in
                    nextUpRow(item)
                }
            }
        }
    }

    private func nextUpRow(_ item: AIWidgetNextUpItem) -> some View {
        HStack(alignment: .center, spacing: 8) {
            iconBox(symbol: item.symbol, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Text(nextUpDetail(item))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func nextUpDetail(_ item: AIWidgetNextUpItem) -> String {
        let location = item.location.trimmingCharacters(in: .whitespacesAndNewlines)
        return location.isEmpty ? item.timeText : "\(item.timeText) · \(location)"
    }

    private func iconBox(symbol: String, size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(overviewBlue.opacity(0.16))
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(overviewBlue)
        }
        .frame(width: size, height: size)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            Text("暂无 AI 建议")
                .font(.system(size: bodySize + 1, weight: .semibold))
            Text("打开自动化指令查看")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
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
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(colors: [overviewBlue.opacity(0.20), overviewBlue.opacity(0.02)],
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)
        }
    }
}

@main
struct AdviceWidgets: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AIAdviceCache.widgetKind, provider: AdviceWidgetProvider()) { entry in
            AdviceWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("日程建议")
        .description("显示最重要、最紧急的 AI 建议；大号还会列出接下来的日程。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
