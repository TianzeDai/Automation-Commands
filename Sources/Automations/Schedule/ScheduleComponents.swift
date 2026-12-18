// 自动化指令 · ScheduleComponents

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

/// 日程看板唯一的主题色来源。中栏分类卡和右栏卡片图标都必须从这里取色：
/// 每个右栏图标与它所属分类的中栏卡片主题色完全相同。
enum ScheduleBoardTheme {
    static let overview = CardPalette.blue.color
    static let matter = CardPalette.red.color
    static let pending = CardPalette.orange.color
    static let voluntary = CardPalette.purple.color
    static let completed = CardPalette.green.color
    static let run = CardPalette.indigo.color

    static func tint(for category: String) -> Color {
        switch category {
        case "matter": return matter
        case "pending": return pending
        case "voluntary": return voluntary
        case "completed": return completed
        case "run": return run
        default: return overview
        }
    }
}

struct ScheduleRequirementsBlock: View {
    let lines: [String]
    let hasEvidence: Bool
    var emptyHint: String? = nil

    init(item: ScheduleEntry) {
        self.lines = item.requirementLines
        self.hasEvidence = !(item.evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(lines: [String], hasEvidence: Bool, emptyHint: String? = nil) {
        self.lines = lines
        self.hasEvidence = hasEvidence
        self.emptyHint = emptyHint
    }

    private var emptyText: String {
        if let emptyHint { return emptyHint }
        return hasEvidence
            ? String(localized: "暂未提取，点“再审核”从原文整理详细要求。")
            : String(localized: "点“再审核”从原始聊天记录提取详细要求。")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "checklist")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("详细要求")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !lines.isEmpty {
                    Text("AI 提取")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            if lines.isEmpty {
                Text(emptyText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(.primary.opacity(0.86))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

/// 待确认 / 需报名里的调整行：用 grouped Form 让 SwiftUI 自己绘制
/// 系统设置里那种“文字 + 右侧圆形上下按钮”的原生样式。
struct ScheduleAdjustmentForm: View {
    @EnvironmentObject private var model: AppModel
    let item: ScheduleEntry

    var body: some View {
        Form {
            Picker("日历", selection: Binding(
                get: { model.scheduleDraftCategory(item) },
                set: { model.setScheduleDraftCategory(item, $0) }
            )) {
                Text("课程与考试").tag("课程与考试")
                Text("作业").tag("作业")
                Text("个人").tag("个人")
            }

            if item.hasTimeSpan {
                DatePicker("开始", selection: Binding(
                    get: { model.scheduleDraftDate(item) },
                    set: { model.setScheduleDraftDate(item, $0) }
                ), displayedComponents: [.date, .hourAndMinute])
                DatePicker("结束", selection: Binding(
                    get: { model.scheduleDraftEndDate(item) },
                    set: { model.setScheduleDraftEndDate(item, $0) }
                ), displayedComponents: [.date, .hourAndMinute])
            } else {
                DatePicker(item.isDeadlineLike ? String(localized: "截止时间") : String(localized: "时刻"), selection: Binding(
                    get: { model.scheduleDraftDate(item) },
                    set: { model.setScheduleDraftDate(item, $0) }
                ), displayedComponents: [.date, .hourAndMinute])
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, -14)
    }
}

struct PendingScheduleInlineRow: View {
    @EnvironmentObject private var model: AppModel
    let item: ScheduleEntry

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SchedulePaneIcon(symbol: "exclamationmark.circle.fill", tint: ScheduleBoardTheme.pending)
            VStack(alignment: .leading, spacing: SchedulePaneMetrics.titleToContentSpacing) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.glassCardTitle).lineLimit(2)
                        if let reason = item.reason, !reason.isEmpty {
                            Text(reason).font(.sectionCaption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    SchedulePaneBadge(text: item.isDeadlineLike ? String(localized: "单一时点") : String(localized: "时间段"))
                }
                if let direction = item.ai_direction, !direction.isEmpty {
                    Text(String(format: String(localized: "AI 查找方向：%@"), direction)).font(.sectionCaption).foregroundStyle(.orange)
                }
                if let note = item.ai_note, !note.isEmpty {
                    Text(note).font(.sectionCaption).foregroundStyle(.secondary)
                }
                ScheduleAdjustmentForm(item: item)
                HStack(spacing: 8) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.sectionCaption)
                        .foregroundStyle(.secondary)
                    TextField("地点（可编辑）", text: Binding(
                        get: { model.scheduleDraftLocation(item) },
                        set: { model.setScheduleDraftLocation(item, $0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                }
                ScheduleRequirementsBlock(item: item)
                HStack(spacing: 8) {
                    if model.aiLookupItemID == item.id {
                        ProgressView().controlSize(.small)
                        Text("AI 再审核中…").font(.sectionCaption).foregroundStyle(.secondary)
                    } else {
                        Button("再审核") { model.startAILookup(item) }
                            .buttonStyle(.bordered)
                            .help("重新核对时间、地点，并从原始聊天记录提取详细要求")
                            .disabled(model.scheduleRunning || model.aiLookupItemID != nil)
                    }
                    Spacer()
                    Button("移除", role: .destructive) { model.removePendingSchedule(item) }
                        .buttonStyle(.bordered)
                        .disabled(model.scheduleRunning)
                    Button("确认加入") {
                        let end = item.hasTimeSpan ? model.scheduleDraftEndDate(item) : model.scheduleDraftDate(item)
                        model.confirmScheduleItem(item, deadline: item.isDeadlineLike,
                                                  endDate: item.isDeadlineLike ? nil : end)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.scheduleRunning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(SchedulePaneMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

struct VoluntaryScheduleInlineRow: View {
    @EnvironmentObject private var model: AppModel
    let item: ScheduleEntry

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SchedulePaneIcon(symbol: "person.crop.circle.badge.checkmark", tint: ScheduleBoardTheme.voluntary)
            VStack(alignment: .leading, spacing: SchedulePaneMetrics.titleToContentSpacing) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.glassCardTitle).lineLimit(2)
                        if let reason = item.reason, !reason.isEmpty {
                            Text(reason).font(.sectionCaption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    SchedulePaneBadge(text: String(localized: "需报名"))
                }
                if let direction = item.ai_direction, !direction.isEmpty {
                    Text(String(format: String(localized: "AI 查找方向：%@"), direction)).font(.sectionCaption).foregroundStyle(.orange)
                }
                if let note = item.ai_note, !note.isEmpty {
                    Text(note).font(.sectionCaption).foregroundStyle(.secondary)
                }
                ScheduleAdjustmentForm(item: item)
                HStack(spacing: 8) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.sectionCaption)
                        .foregroundStyle(.secondary)
                    TextField("地点（可编辑）", text: Binding(
                        get: { model.scheduleDraftLocation(item) },
                        set: { model.setScheduleDraftLocation(item, $0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                }
                ScheduleRequirementsBlock(item: item)
                HStack(spacing: 8) {
                    if model.aiLookupItemID == item.id {
                        ProgressView().controlSize(.small)
                        Text("AI 再审核中…").font(.sectionCaption).foregroundStyle(.secondary)
                    } else {
                        Button("再审核") { model.startAILookup(item) }
                            .buttonStyle(.bordered)
                            .help("重新核对时间、地点，并从原始聊天记录提取详细要求")
                            .disabled(model.scheduleRunning || model.aiLookupItemID != nil)
                    }
                    Spacer()
                    Button("重新加入") {
                        let end = item.hasTimeSpan ? model.scheduleDraftEndDate(item) : model.scheduleDraftDate(item)
                        model.confirmScheduleItem(item, deadline: item.isDeadlineLike,
                                                  endDate: item.isDeadlineLike ? nil : end)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.scheduleRunning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(SchedulePaneMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

/// 日程看板的工具栏搜索框。用原生 `NSSearchField` 放在独立工具栏项里，
/// 这样「完成逾期处理」按钮可以紧跟其右；`NSSearchField` 的外观仍由系统绘制。
struct ScheduleReportSearchField: NSViewRepresentable {
    @Binding var text: String

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: ScheduleReportSearchField

        init(_ parent: ScheduleReportSearchField) {
            self.parent = parent
        }

        @objc func changed(_ sender: NSSearchField) {
            parent.text = sender.stringValue
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = String(localized: "搜索")
        field.controlSize = .large
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.setAccessibilityLabel(String(localized: "搜索"))
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        return field
    }

    func updateNSView(_ nsView: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }
}

struct ScheduleEditSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let item: ScheduleEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("更改日程").font(.title2.weight(.semibold))
            TextField("标题", text: $model.scheduleEditTitle)
            DatePicker("开始", selection: $model.scheduleEditStart)
                .datePickerStyle(.compact)
            DatePicker("结束", selection: $model.scheduleEditEnd)
                .datePickerStyle(.compact)
            TextField("地点", text: $model.scheduleEditLocation)
            Picker("日历", selection: $model.scheduleEditCategory) {
                Text("课程与考试").tag("课程与考试")
                Text("作业").tag("作业")
                Text("个人").tag("个人")
            }
            .pickerStyle(.menu)
            HStack {
                Button("移除", role: .destructive) {
                    model.removeSchedule(item)
                    dismiss()
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("取消") { dismiss() }
                .buttonStyle(.bordered)
                Button("保存") {
                    model.saveScheduleEdit()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

struct SchedulePaneIcon: View {
    let symbol: String
    let tint: Color

    private let columnWidth: CGFloat = 32
    private let lineHeight: CGFloat = 24

    var body: some View {
        let metrics = SymbolOptics.metrics(for: symbol,
                                           targetHeight: SymbolOptics.rightPaneTargetHeight,
                                           weight: .regular)
        Image(systemName: symbol)
            .font(.system(size: metrics.pointSize, weight: .regular))
            .foregroundStyle(tint)
            .frame(width: columnWidth, height: lineHeight)
            .offset(metrics.offset)
    }
}

struct SchedulePaneBadge: View {
    let text: String

    var body: some View {
        // 徽章里可能是本地化后的文案，也可能是引擎写入的日程分类名：
        // 走一次 key 查找，内置分类（课程与考试/作业/个人…）在英文下能显示译文，
        // 用户自建的分类名查不到就原样显示。
        Text(LocalizedStringKey(text))
            .font(.sectionCaption)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.3)))
    }
}

/// 已完成 DDL 的绿色原生 Liquid Glass 胶囊。
struct ScheduleCompletedBadge: View {
    var body: some View {
        Text("已完成")
            .font(.sectionCaption)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .liquidGlassPill(tint: Color.green, fill: Color.green.opacity(0.8))
            .fixedSize()
    }
}

struct CountdownCardRow: Identifiable {
    let id: String
    let value: String
    let unit: String
    let icon: String?
    let iconTint: Color
    let title: String
    let subtitle: String
    let location: String?
    let badge: String
    var isCompleted: Bool = false
    var onEdit: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil
}

/// 右栏所有卡片共用的纵向节奏，基准是「概述 › 接下来」卡：
/// 标题 HStack 到正文第一行 10pt，正文最后一行到卡片底边 14pt。
/// 卡片内部不再给首行 / 末行加额外垂直 padding。
enum SchedulePaneMetrics {
    static let cardPadding: CGFloat = 14
    /// 标题与正文之间（与正文各行之间）的距离。
    static let titleToContentSpacing: CGFloat = 10
}

/// Same visual contract as every right-pane card: 22pt continuous corners,
/// 14pt padding, a 32pt icon column and one countdown block per row.
struct CountdownCard: View {
    let headerIcon: String
    let title: String
    let badge: String
    let tint: Color
    let rows: [CountdownCardRow]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SchedulePaneIcon(symbol: headerIcon, tint: tint)
            VStack(alignment: .leading, spacing: SchedulePaneMetrics.titleToContentSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.glassCardTitle)
                    Spacer(minLength: 8)
                    SchedulePaneBadge(text: badge)
                }
                ForEach(rows) { row in
                    HStack(alignment: .center, spacing: 12) {
                        VStack(spacing: 0) {
                            Text(row.value)
                                .font(.system(size: 24, weight: .semibold, design: .rounded))
                                .foregroundStyle(tint)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Text(row.unit)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 52)
                        if let icon = row.icon {
                            SchedulePaneIcon(symbol: icon, tint: row.iconTint)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(row.title)
                                    .font(.glassCardTitle)
                                    .lineLimit(2)
                                if row.isCompleted {
                                    ScheduleCompletedBadge()
                                }
                            }
                            Text(row.subtitle)
                                .font(.sectionCaption)
                                .foregroundStyle(.secondary)
                            if let location = row.location, !location.isEmpty {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Image(systemName: "mappin.and.ellipse")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(location)
                                        .font(.sectionCaption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 6) {
                            SchedulePaneBadge(text: row.badge)
                            if let onEdit = row.onEdit {
                                Button("更改") { onEdit() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                            if let onRemove = row.onRemove {
                                Button("移除") { onRemove() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(SchedulePaneMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

struct MatterCountdownCard: View {
    let matters: [UpcomingExam]

    private func countdown(for matter: UpcomingExam) -> (value: String, unit: String) {
        guard let start = matter.startDate else { return ("—", "") }
        let now = Date()
        // 已经开始但还没结束：显示进行中，而不是把“今天”当作倒计时。
        if start <= now {
            if let end = matter.endDate, end > now {
                return (String(localized: "现在"), String(localized: "进行中"))
            }
            return ("—", "")
        }
        return CountdownText.importantMatter(to: start, now: now)
    }

    var body: some View {
        CountdownCard(headerIcon: "timer", title: String(localized: "倒计时"),
                      badge: String(localized: "未来 14 天"), tint: ScheduleBoardTheme.matter,
                      rows: matters.map { matter in
                          let countdown = countdown(for: matter)
                          return CountdownCardRow(
                              id: matter.id,
                              value: countdown.value,
                              unit: countdown.unit,
                              icon: matter.kind.symbol,
                              iconTint: ScheduleBoardTheme.matter,
                              title: matter.title,
                              subtitle: HumanDate.range(start: matter.start, end: matter.end),
                              location: nil,
                              badge: matter.calendar)
                      })
    }
}

/// 「建议」：AI 结合过去 7 天到未来 7 天的日程和当前具体时刻给出的三件具体行动。
/// 每行前面是 AI 从 500 个常用 SF Symbols 中按语义选出的原生图标。
struct SuggestionCard: View {
    let suggestions: [AIAdviceSuggestion]
    let loading: Bool
    let error: String?

    private var hasSuggestions: Bool { !suggestions.isEmpty }

    var body: some View {
        ScheduleDetailCard(icon: "sparkles",
                           title: String(localized: "建议"),
                           tint: ScheduleBoardTheme.overview) {
            if hasSuggestions {
                SchedulePaneBadge(text: String(format: String(localized: "共 %lld 项"),
                                               suggestions.count))
            } else if loading {
                ProgressView().controlSize(.small)
            }
        } content: {
            if hasSuggestions {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(suggestions.enumerated()), id: \.offset) { _, suggestion in
                        // 与看板其它右栏卡片共用 SchedulePaneIcon 的 32pt 图标列、
                        // 23pt 可见高度和 alpha 质心校正；这里按行居中，图标中心
                        // 和文字块中心对齐，而不是贴到第一行文字顶部。
                        HStack(alignment: .center, spacing: 12) {
                            SchedulePaneIcon(symbol: suggestion.symbol,
                                             tint: ScheduleBoardTheme.overview)
                            Text(suggestion.text)
                                .font(.glassCardTitle)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                }
            } else {
                Text(placeholderText)
                    .font(.sectionCaption)
                    .foregroundStyle(error?.isEmpty == false && !loading ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private var placeholderText: String {
        if loading {
            return String(localized: "正在结合当前时间和日程生成建议…")
        }
        if let error, !error.isEmpty {
            return error
        }
        return String(localized: "暂无 AI 建议")
    }
}

/// 「接下来」：沿用原来的概览逻辑（今日全天在前、跳过 DDL、再接 3 个有时间日程）。
/// 每一行沿用概览卡的倒计时、图标和更改/移除操作。
struct NextUpCard: View {
    @EnvironmentObject private var model: AppModel
    let entries: [ScheduleEntry]

    private func isTodayAllDay(_ item: ScheduleEntry) -> Bool {
        guard item.isAllDay, let start = item.startDate else { return false }
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        guard let todayEnd = cal.date(byAdding: .day, value: 1, to: todayStart) else { return false }
        let end = item.endDate ?? start
        return start < todayEnd && end >= todayStart
    }

    private func countdown(for item: ScheduleEntry, now: Date) -> (value: String, unit: String) {
        if isTodayAllDay(item) {
            return (String(localized: "今天"), String(localized: "全天"))
        }
        let start = item.startDate ?? now
        let end = item.endDate ?? start
        if start <= now, end > now {
            return (String(localized: "现在"), String(localized: "进行中"))
        }
        if end < now {
            if item.isDeadlineSchedule {
                return CountdownText.overdue(to: end, now: now)
            }
            return (String(localized: "已结束"), "")
        }
        return CountdownText.relative(to: start, now: now)
    }

    var body: some View {
        CountdownCard(headerIcon: "square.grid.2x2.fill", title: String(localized: "接下来"),
                      badge: String(format: String(localized: "共 %lld 项"), entries.count),
                      tint: ScheduleBoardTheme.overview,
                      rows: entries.map { item in
                          let countdown = countdown(for: item, now: Date())
                          let location = item.suggestedLocation
                          return CountdownCardRow(
                              id: item.id,
                              value: countdown.value,
                              unit: countdown.unit,
                              icon: ScheduleCategoryRule.symbol(for: item.calendar ?? "个人"),
                              iconTint: ScheduleBoardTheme.overview,
                              title: item.isDeadlineSchedule ? item.deadlineDisplayTitle : item.title,
                              subtitle: HumanDate.range(start: item.start, end: item.end),
                              location: location.isEmpty ? nil : location,
                              badge: item.calendar ?? String(localized: "日程"),
                              onEdit: { model.beginEditSchedule(item) },
                              onRemove: { model.removeSchedule(item) })
                      })
    }
}

struct DDLCountdownCard: View {
    @EnvironmentObject private var model: AppModel
    let entries: [ScheduleEntry]

    var body: some View {
        CountdownCard(headerIcon: "timer", title: String(localized: "截止事项倒计时"),
                      badge: String(localized: "3 天内"), tint: ScheduleBoardTheme.overview,
                      rows: entries.map { item in
                          let deadline = item.endDate ?? item.startDate ?? Date()
                          let countdown = CountdownText.deadline(to: deadline)
                          return CountdownCardRow(
                              id: item.id,
                              value: countdown.value,
                              unit: countdown.unit,
                              icon: nil,
                              iconTint: .clear,
                              title: item.deadlineDisplayTitle,
                              subtitle: HumanDate.range(start: item.start, end: item.end),
                              location: nil,
                              badge: item.calendar ?? String(localized: "日程"),
                              isCompleted: model.isScheduleCompleted(item))
                      })
    }
}

struct ImportantMatterRow: View {
    @EnvironmentObject private var model: AppModel
    let matter: UpcomingExam

    private var lookupKey: String { "exam:\(matter.id)" }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SchedulePaneIcon(symbol: matter.kind.symbol,
                             tint: ScheduleBoardTheme.matter)
            VStack(alignment: .leading, spacing: SchedulePaneMetrics.titleToContentSpacing) {
                Text(matter.title)
                    .font(.glassCardTitle)
                    .lineLimit(2)
                Text(HumanDate.range(start: matter.start, end: matter.end))
                    .font(.sectionCaption)
                    .foregroundStyle(.secondary)
                if !matter.location.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(matter.location)
                            .font(.sectionCaption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                if let message = model.examAILookupMessages[matter.id], !message.isEmpty {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !matter.requirements.isEmpty {
                    ScheduleRequirementsBlock(lines: matter.requirements, hasEvidence: true)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                SchedulePaneBadge(text: matter.calendar)
                if model.aiLookupItemID == lookupKey {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("再审核") { model.startExamAILookup(matter) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(model.scheduleRunning || model.aiLookupItemID != nil)
                }
            }
        }
        .padding(SchedulePaneMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

// MARK: - Separate schedule review windows

// MARK: - Status screen
