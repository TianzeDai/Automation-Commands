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
    static let advice = CardPalette.teal.color
    static let overview = CardPalette.blue.color
    static let matter = CardPalette.red.color
    static let pending = CardPalette.orange.color
    static let voluntary = CardPalette.purple.color
    static let run = CardPalette.indigo.color

    static func tint(for category: String) -> Color {
        switch category {
        case "advice": return advice
        case "matter": return matter
        case "pending": return pending
        case "voluntary": return voluntary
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
        VStack(alignment: .leading, spacing: 12) {
            field(String(localized: "日历")) {
                Picker("", selection: Binding(
                    get: { model.scheduleDraftCategory(item) },
                    set: { model.setScheduleDraftCategory(item, $0) }
                )) {
                    Text("课程与考试").tag("课程与考试")
                    Text("作业").tag("作业")
                    Text("个人").tag("个人")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            if item.hasTimeSpan {
                field(String(localized: "开始")) {
                    DatePicker("", selection: Binding(
                        get: { model.scheduleDraftDate(item) },
                        set: { model.setScheduleDraftDate(item, $0) }
                    ), displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.field)
                }
                field(String(localized: "结束")) {
                    DatePicker("", selection: Binding(
                        get: { model.scheduleDraftEndDate(item) },
                        set: { model.setScheduleDraftEndDate(item, $0) }
                    ), displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.field)
                }
            } else {
                field(item.isDeadlineLike ? String(localized: "截止时间") : String(localized: "时刻")) {
                    DatePicker("", selection: Binding(
                        get: { model.scheduleDraftDate(item) },
                        set: { model.setScheduleDraftDate(item, $0) }
                    ), displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.field)
                }
            }
        }
    }

    @ViewBuilder
    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.sectionCaption)
                .foregroundStyle(.secondary)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct PendingScheduleInlineRow: View {
    @EnvironmentObject private var model: AppModel
    let item: ScheduleEntry

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SchedulePaneIcon(symbol: "exclamationmark.circle.fill", tint: ScheduleBoardTheme.pending)
            VStack(alignment: .leading, spacing: 8) {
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
        .padding(14)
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
            VStack(alignment: .leading, spacing: 8) {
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
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

struct AIAdvicePane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard

            if let advice = model.adviceContent {
                AdviceSectionCard(icon: "calendar.badge.clock", title: String(localized: "日程规划"),
                                  text: advice.schedule)
                AdviceSectionCard(icon: "heart.text.square.fill", title: String(localized: "心理调适"),
                                  text: advice.mind)
                AdviceSectionCard(icon: "figure.walk", title: String(localized: "生活节奏"),
                                  text: advice.rhythm)
            } else if model.adviceLoading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在分析近期日历…")
                        .font(.sectionCaption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ContentUnavailableView("还没有 AI 建议", systemImage: "sparkles",
                                       description: Text("点击“开始 AI 分析”，结合近期系统日历生成建议。"))
                    .frame(maxWidth: .infinity, minHeight: 180)
            }
        }
    }

    private var settingsCard: some View {
        HStack(alignment: .top, spacing: 12) {
            SchedulePaneIcon(symbol: "sparkles", tint: ScheduleBoardTheme.advice)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("定时接收AI建议")
                            .font(.glassCardTitle)
                        Text("开启后按所选频率把 AI 分析推送到系统通知")
                            .font(.sectionCaption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { model.adviceEnabled },
                        set: { model.setAdviceEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                // 系统设置式原生行：grouped Form 负责绘制“文字 + 右侧圆形上下按钮”，
                // 不套任何自定义外框。
                Form {
                    Picker("频率", selection: Binding(
                        get: { model.adviceFrequency },
                        set: { model.setAdviceFrequency($0) }
                    )) {
                        ForEach(AIAdviceFrequency.allCases) { frequency in
                            Text(frequency.title).tag(frequency)
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, -12)

                let spanDays = model.adviceFrequency.spanDays
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: String(localized: "分析跨度：未来 %lld 天"), spanDays))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    if let generatedSpan = model.adviceContent?.spanDays,
                       generatedSpan != spanDays {
                        Text(String(format: String(localized: "当前建议基于未来 %lld 天生成"), generatedSpan))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                HStack(spacing: 10) {
                    Button(model.adviceContent == nil ? String(localized: "开始 AI 分析") : String(localized: "重新分析")) {
                        model.requestAIAdvice()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.adviceLoading)

                    if model.adviceLoading {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                    if let advice = model.adviceContent,
                       let generated = HumanDate.parse(advice.generatedAt) {
                        Text(String(format: String(localized: "生成于 %@"), HumanDate.time(generated)))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                if model.adviceEnabled, let next = model.adviceNextFire {
                    Text(String(format: String(localized: "下次推送：%@"), HumanDate.time(next)))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                if let error = model.adviceError, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

struct AdviceSectionCard: View {
    let icon: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SchedulePaneIcon(symbol: icon, tint: ScheduleBoardTheme.advice)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.glassCardTitle)
                    Spacer(minLength: 8)
                    SchedulePaneBadge(text: String(localized: "AI 建议"))
                }
                Text(text)
                    .font(.system(size: 15))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

struct ScheduleReportSearchModifier: ViewModifier {
    let enabled: Bool
    @Binding var text: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, placement: .toolbar, prompt: "搜索")
        } else {
            content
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
    var onEdit: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil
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
            VStack(alignment: .leading, spacing: 10) {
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
                            Text(row.title)
                                .font(.glassCardTitle)
                                .lineLimit(2)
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
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

struct MatterCountdownCard: View {
    let matters: [UpcomingExam]

    private func countdown(for matter: UpcomingExam) -> (value: String, unit: String) {
        guard let start = matter.startDate else { return ("—", "") }
        let now = Date()
        if start <= now { return (String(localized: "今天"), String(localized: "开考")) }
        let calendar = Calendar.current
        if calendar.isDateInToday(start) { return (String(localized: "今天"), String(localized: "开考")) }
        if calendar.isDateInTomorrow(start) { return (String(localized: "明天"), String(localized: "开考")) }
        // Truncate: 30 hours is 1 day, not 2.
        let days = Int(start.timeIntervalSince(now) / 86_400)
        return ("\(max(0, days))", String(localized: "天后"))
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

/// 概览：today's all-day rows first, then every non-DDL schedule with its
/// countdown.  Each row carries the same 更改/移除 actions as the old detail
/// cards; DDL rows are intentionally absent (they live in the card below).
struct OverviewCard: View {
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

    var body: some View {
        CountdownCard(headerIcon: "square.grid.2x2.fill", title: String(localized: "概览"),
                      badge: String(format: String(localized: "共 %lld 项"), entries.count), tint: ScheduleBoardTheme.overview,
                      rows: entries.map { item in
                          let now = Date()
                          let countdown: (value: String, unit: String)
                          if isTodayAllDay(item) {
                              countdown = (String(localized: "今天"), String(localized: "全天"))
                          } else if let start = item.startDate, start <= now,
                                    let end = item.endDate, end > now {
                              countdown = (String(localized: "现在"), String(localized: "进行中"))
                          } else {
                              countdown = CountdownText.relative(to: item.startDate ?? now, now: now)
                          }
                          let location = item.suggestedLocation
                          return CountdownCardRow(
                              id: item.id,
                              value: countdown.value,
                              unit: countdown.unit,
                              icon: ScheduleCategoryRule.symbol(for: item.calendar ?? "个人"),
                              iconTint: ScheduleBoardTheme.overview,
                              title: item.title,
                              subtitle: HumanDate.range(start: item.start, end: item.end),
                              location: location.isEmpty ? nil : location,
                              badge: item.calendar ?? String(localized: "日程"),
                              onEdit: { model.beginEditSchedule(item) },
                              onRemove: { model.removeSchedule(item) })
                      })
    }
}

private func ddlDisplayTitle(_ title: String) -> String {
    for separator in ["｜", "|"] {
        if let range = title.range(of: separator) {
            let value = title[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
    }
    return title
}

struct DDLCountdownCard: View {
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
                              title: ddlDisplayTitle(item.title),
                              subtitle: HumanDate.range(start: item.start, end: item.end),
                              location: nil,
                              badge: item.calendar ?? String(localized: "日程"))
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
            VStack(alignment: .leading, spacing: 4) {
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
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

// MARK: - Separate schedule review windows

// MARK: - Status screen
