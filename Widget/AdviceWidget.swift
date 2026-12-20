// 自动化指令 · AdviceWidget
// macOS 桌面小组件：显示「日程看板 › 概述 › 建议」的 AI 建议；
// 大号布局在三建议下方显示「截止事项倒计时」，另有独立的「倒计时」中号卡片。
// 主应用把建议与倒计时分别镜像到 Application Support，小组件只读快照。

import AppKit
import Network
import SwiftUI
import WidgetKit

private let adviceDeepLink = URL(string: "automationcommands://schedule/overview")
private let overviewBlue = Color(red: 0x28 / 255.0, green: 0x88 / 255.0, blue: 1.0)

struct AdviceWidgetEntry: TimelineEntry {
    let date: Date
    let content: AIAdviceContent?
    let deadlines: [AIWidgetDeadlineItem]
}

private enum WidgetAdviceLocalCache {
    private static let defaultsKey = "widget_generated_advice_v1"

    static func load() -> AIAdviceContent? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(AIAdviceContent.self, from: data)
    }

    static func save(_ content: AIAdviceContent) {
        guard let data = try? JSONEncoder().encode(content) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
        UserDefaults.standard.synchronize()
    }
}

struct AdviceWidgetProvider: TimelineProvider {
    /// WidgetKit 的 `.after` 只是“不早于”，失败重试经常被推迟到半小时后。
    /// 监听网络路径，一旦从不可用变为可用就主动重跑时间线，网络恢复后
    /// 不用等系统下一次按预算放行（例如午休后刚登录 Wi-Fi）。
    private static let networkRecoveryMonitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            WidgetCenter.shared.reloadTimelines(ofKind: AIAdviceCache.widgetKind)
        }
        monitor.start(queue: DispatchQueue(label: "com.automationcommands.advice-widget-network"))
        return monitor
    }()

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

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 50
        return URLSession(configuration: configuration)
    }()

    func getSnapshot(in context: Context, completion: @escaping (AdviceWidgetEntry) -> Void) {
        let now = Date()
        let content = latestContent() ?? (context.isPreview ? Self.sample : nil)
        let storedDeadlines = AIAdviceCache.loadWidgetDeadlines()
        let deadlines = storedDeadlines.isEmpty && context.isPreview ? Self.sampleDeadlines : storedDeadlines
        completion(AdviceWidgetEntry(date: now, content: content, deadlines: deadlines))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AdviceWidgetEntry>) -> Void) {
        _ = Self.networkRecoveryMonitor
        let now = Date()
        let deadlines = AIAdviceCache.loadWidgetDeadlines()
        let input = AIAdviceCache.loadWidgetAdviceInput()
        let control = AIAdviceCache.loadWidgetAIControl()
        let enabled = control?.enabled ?? true
        let reduced = control?.reducedFrequency ?? false
        let dailyLimitReached = control?.dailyLimitReached ?? false
        let expectedSignature = input.map {
            AIAdviceWidgetSupport.adviceSignature(for: $0, now: now, reducedFrequency: reduced)
        }

        // 「启用 AI 调用」关闭或今天已到用量上限：不再请求 DeepSeek，
        // 只回退到最后一份建议；主 App 重新开启或跨天时会刷新时间线。
        if !enabled || dailyLimitReached {
            let entry = AdviceWidgetEntry(date: now, content: latestContent(), deadlines: deadlines)
            completion(Timeline(entries: [entry], policy: .after(nextBucket(after: now))))
            return
        }

        if let current = currentContent(now: now, signature: expectedSignature, reducedFrequency: reduced) {
            let entry = AdviceWidgetEntry(date: now, content: current, deadlines: deadlines)
            let next = reduced ? reducedRefreshDate(after: now, content: current) : nextBucket(after: now)
            completion(Timeline(entries: [entry], policy: .after(next)))
            return
        }

        // 「降低 AI 调用次数」：日程变化也不能提前请求，从上次生成起至少隔 3 小时。
        if reduced, let latest = latestContent() {
            let due = generatedAt(latest)
                .addingTimeInterval(AIAdviceWidgetSupport.reducedFrequencyInterval)
            if now < due {
                let entry = AdviceWidgetEntry(date: now, content: latest, deadlines: deadlines)
                completion(Timeline(entries: [entry], policy: .after(due)))
                return
            }
        }

        guard let input, let expectedSignature,
              let key = AIAdviceCache.loadWidgetKey(), !key.isEmpty else {
            let entry = AdviceWidgetEntry(date: now,
                                          content: latestContent(),
                                          deadlines: deadlines)
            completion(Timeline(entries: [entry], policy: .after(nextBucket(after: now))))
            return
        }

        requestAdvice(input: input, key: key, signature: expectedSignature, now: now) { content in
            let entry = AdviceWidgetEntry(date: now,
                                          content: content ?? self.latestContent(),
                                          deadlines: deadlines)
            let next: Date
            if content == nil {
                next = now.addingTimeInterval(10 * 60)
            } else if reduced {
                next = now.addingTimeInterval(AIAdviceWidgetSupport.reducedFrequencyInterval)
            } else {
                next = self.nextBucket(after: now)
            }
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    /// 与最后一次写入的日程上下文处于同一时间桶、同一签名，或没有上下文时
    /// 处于当前 30 分钟桶（或 3 小时限流模式下距生成不足 3 小时），才算“已经是最新建议”。
    private func currentContent(now: Date, signature: String?,
                                reducedFrequency: Bool = false) -> AIAdviceContent? {
        let candidates = [AIAdviceCache.loadWidgetSnapshot(), WidgetAdviceLocalCache.load()]
            .compactMap { $0 }
        if let signature {
            return candidates.filter { $0.windowSignature == signature }
                .max(by: { generatedAt($0) < generatedAt($1) })
        }
        return candidates.filter {
            AIAdviceWidgetSupport.isCurrentBucket($0.generatedAt, now: now,
                                                  reducedFrequency: reducedFrequency)
        }
            .max(by: { generatedAt($0) < generatedAt($1) })
    }

    private func latestContent() -> AIAdviceContent? {
        [AIAdviceCache.loadWidgetSnapshot(), WidgetAdviceLocalCache.load()]
            .compactMap { $0 }
            .max(by: { generatedAt($0) < generatedAt($1) })
    }

    private func generatedAt(_ content: AIAdviceContent) -> Date {
        AIAdviceWidgetSupport.parseDate(content.generatedAt) ?? .distantPast
    }

    private func nextBucket(after now: Date) -> Date {
        let calendar = Calendar.current
        let minute = calendar.component(.minute, from: now)
        let delta = 30 - (minute % 30)
        return calendar.date(byAdding: .minute, value: delta == 0 ? 30 : delta, to: now)
            ?? now.addingTimeInterval(30 * 60)
    }

    /// 「降低 AI 调用次数」下，当前建议距离下一次允许更新还有多久。
    private func reducedRefreshDate(after now: Date, content: AIAdviceContent) -> Date {
        let due = generatedAt(content)
            .addingTimeInterval(AIAdviceWidgetSupport.reducedFrequencyInterval)
        return due > now ? due : nextBucket(after: now)
    }

    private func requestAdvice(input: AIWidgetAdviceInput,
                               key: String,
                               signature: String,
                               now: Date,
                               completion: @escaping (AIAdviceContent?) -> Void) {
        let prompt = AIAdviceWidgetSupport.prompt(for: input, now: now)
        let body: [String: Any] = [
            "model": "deepseek-chat",
            "messages": [["role": "user", "content": prompt]],
            "max_tokens": 320,
            "temperature": 0.3,
            "response_format": ["type": "json_object"]
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body),
              let url = URL(string: "https://api.deepseek.com/chat/completions") else {
            completion(nil)
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = payload
        Self.session.dataTask(with: request) { data, response, _ in
            let content = Self.decodeAdvice(data: data,
                                            response: response,
                                            input: input,
                                            signature: signature,
                                            now: now)
            DispatchQueue.main.async {
                if let content {
                    WidgetAdviceLocalCache.save(content)
                }
                completion(content)
            }
        }.resume()
    }

    private static func decodeAdvice(data: Data?,
                                     response: URLResponse?,
                                     input: AIWidgetAdviceInput,
                                     signature: String,
                                     now: Date) -> AIAdviceContent? {
        guard let data,
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let raw = message["content"] as? String else { return nil }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.replacingOccurrences(of: "^```(?:json)?\\s*", with: "",
                                               options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: "\\s*```$", with: "",
                                               options: .regularExpression)
        guard let contentData = cleaned.data(using: .utf8),
              let reply = try? JSONDecoder().decode(AIAdvicePayload.self, from: contentData) else {
            return nil
        }
        let suggestions = AIAdviceWidgetSupport.validatedSuggestions(from: reply, input: input)
        guard !suggestions.isEmpty else { return nil }
        return AIAdviceContent(suggestions: suggestions,
                               generatedAt: AIAdviceWidgetSupport.isoString(now),
                               windowSignature: signature)
    }
}

enum AdviceWidgetMode {
    case advice
    case deadlines
}

struct AdviceWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: AdviceWidgetEntry
    let mode: AdviceWidgetMode

    init(entry: AdviceWidgetEntry, mode: AdviceWidgetMode = .advice) {
        self.entry = entry
        self.mode = mode
    }

    private var suggestions: [AIAdviceSuggestion] {
        entry.content?.suggestions ?? []
    }

    private var visibleSuggestions: [AIAdviceSuggestion] {
        family == .systemSmall ? Array(suggestions.prefix(1)) : Array(suggestions.prefix(3))
    }

    // 大号和中号共用同一套图标/文字栅格；大号多出的高度只用来分配
    // 分区间距和「倒计时」区块，不再单独放大字号或增加建议行数。
    private var titleSize: CGFloat {
        14
    }

    private var bodySize: CGFloat {
        family == .systemSmall ? 12 : 12.5
    }

    private var lineLimit: Int {
        1
    }

    var body: some View {
        Group {
            switch mode {
            case .advice:
                switch family {
                case .systemSmall:
                    smallLayout
                case .systemLarge:
                    largeLayout
                default:
                    mediumLayout
                }
            case .deadlines:
                countdownLayout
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
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 8)
                Text(first.text)
                    .font(.system(size: bodySize, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            } else {
                header
                emptyState
            }
        }
    }

    /// 中号：不显示「建议」标题和图标，三条建议用弹性间距铺满整个小组件。
    private var mediumLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            if suggestions.isEmpty {
                emptyState
            } else {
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
                Spacer(minLength: 0)
            }
        }
    }

    /// 独立中号「倒计时」小组件：不显示标题和图标，只留三条倒计时。
    private var countdownLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            if entry.deadlines.isEmpty {
                deadlineEmptyState
            } else {
                ForEach(Array(entry.deadlines.prefix(3).enumerated()), id: \.offset) { index, item in
                    deadlineRow(item)
                    if index < min(entry.deadlines.count, 3) - 1 {
                        Spacer(minLength: 6)
                    }
                }
            }
        }
    }

    private var deadlineEmptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            Text("暂无截止事项")
                .font(.system(size: bodySize + 1, weight: .semibold))
            Text("有截止事项时会显示倒计时")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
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
                .foregroundStyle(overviewBlue)
            Text(title)
                .font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
    }

    private func row(_ suggestion: AIAdviceSuggestion) -> some View {
        HStack(alignment: .center, spacing: 8) {
            iconBox(symbol: suggestion.symbol, size: 24)
            Text(suggestion.text)
                .font(.system(size: bodySize, weight: .medium))
                .foregroundStyle(.primary)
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
                    .foregroundStyle(overviewBlue)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(countdown.unit)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 48)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.title)
                        .font(.system(size: bodySize, weight: .medium))
                        .foregroundStyle(.primary)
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
                    .foregroundStyle(.secondary)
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

    private var widgetBackground: some View {
        // NSWidgetBackgroundColorName 指向的原生颜色资源：浅色为纯白，深色为纯黑。
        Color("WidgetBackgroundColor")
    }
}

struct AdviceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AIAdviceCache.widgetKind, provider: AdviceWidgetProvider()) { entry in
            AdviceWidgetEntryView(entry: entry, mode: .advice)
        }
        .configurationDisplayName("日程建议")
        .description("显示最重要、最紧急的 AI 建议；大号还会列出截止事项倒计时。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct DeadlineWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AIAdviceCache.deadlineWidgetKind,
                            provider: AdviceWidgetProvider()) { entry in
            AdviceWidgetEntryView(entry: entry, mode: .deadlines)
        }
        .configurationDisplayName("倒计时")
        .description("专门显示截止事项倒计时，最多 3 条。")
        .supportedFamilies([.systemMedium])
    }
}

@main
struct AdviceWidgets: WidgetBundle {
    var body: some Widget {
        AdviceWidget()
        DeadlineWidget()
    }
}
