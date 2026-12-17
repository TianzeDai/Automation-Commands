// 自动化指令 · AdviceWidget
// macOS 桌面小组件：显示「日程看板 › 概述 › 建议」的三条 AI 建议。
// 主应用把建议镜像到 `~/Library/Application Support/自动化指令/ai_advice.json`，
// 这里只读那个快照；点击小组件会通过 automationcommands:// 打开看板。

import AppKit
import SwiftUI
import WidgetKit

private let adviceDeepLink = URL(string: "automationcommands://schedule/overview")
private let overviewBlue = Color(red: 0x28 / 255.0, green: 0x88 / 255.0, blue: 1.0)

struct AdviceWidgetEntry: TimelineEntry {
    let date: Date
    let content: AIAdviceContent?
}

struct AdviceWidgetProvider: TimelineProvider {
    private static let sampleSuggestions: [AIAdviceSuggestion] = [
        AIAdviceSuggestion(text: "整理逾期作业清单，标出可补交项并联系老师", symbol: "list.bullet"),
        AIAdviceSuggestion(text: "提前到二教302，确认团生会材料与地点", symbol: "mappin.and.ellipse"),
        AIAdviceSuggestion(text: "用20分钟预习明天无机化学重点章节", symbol: "sparkles")
    ]

    private static let sample = AIAdviceContent(suggestions: sampleSuggestions,
                                                 generatedAt: "",
                                                 windowSignature: nil)

    func placeholder(in context: Context) -> AdviceWidgetEntry {
        AdviceWidgetEntry(date: Date(), content: Self.sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (AdviceWidgetEntry) -> Void) {
        let content = context.isPreview ? Self.sample : (AIAdviceCache.loadWidgetSnapshot() ?? Self.sample)
        completion(AdviceWidgetEntry(date: Date(), content: content))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AdviceWidgetEntry>) -> Void) {
        let now = Date()
        let entry = AdviceWidgetEntry(date: now, content: AIAdviceCache.loadWidgetSnapshot())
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
        family == .systemSmall ? Array(suggestions.prefix(2)) : Array(suggestions.prefix(3))
    }

    private var titleSize: CGFloat {
        family == .systemLarge ? 16 : 14
    }

    private var bodySize: CGFloat {
        switch family {
        case .systemSmall: return 11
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

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
            header
            if suggestions.isEmpty {
                emptyState
            } else {
                VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
                    ForEach(Array(visibleSuggestions.enumerated()), id: \.offset) { _, suggestion in
                        row(suggestion)
                    }
                    if family == .systemSmall, suggestions.count > visibleSuggestions.count {
                        Text("还有 \(suggestions.count - visibleSuggestions.count) 项")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if family == .systemLarge, let updated = updatedText {
                    Text(updated)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(adviceDeepLink)
        .containerBackground(for: .widget) {
            widgetBackground
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: titleSize - 2, weight: .semibold))
                    .foregroundStyle(overviewBlue)
                Text("建议")
                    .font(.system(size: titleSize, weight: .bold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                if !suggestions.isEmpty {
                    Text("共 \(suggestions.count) 项")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(overviewBlue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(overviewBlue.opacity(0.14)))
                }
            }
            Text("日程看板 · 概述")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private func row(_ suggestion: AIAdviceSuggestion) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(overviewBlue.opacity(0.16))
                Image(systemName: suggestion.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(overviewBlue)
            }
            .frame(width: 24, height: 24)

            Text(suggestion.text)
                .font(.system(size: bodySize, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(lineLimit)
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            Text("暂无 AI 建议")
                .font(.system(size: bodySize + 1, weight: .semibold))
            Text("打开自动化指令 › 日程看板 › 概述")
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
        .description("显示日程看板 › 概述里的 AI 建议，最多三条。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
