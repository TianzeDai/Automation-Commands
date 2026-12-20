// 自动化指令 · ScheduleBoard

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

private func scheduleReportMatches(_ item: ScheduleEntry, query: String) -> Bool {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return true }
    let haystack = [item.title, item.calendar ?? "", item.start ?? "", item.end ?? "",
                    item.reason ?? "", item.source ?? "", item.alarm_note ?? "",
                    item.requirements ?? "", item.evidence ?? ""].joined(separator: " ")
    return haystack.localizedCaseInsensitiveContains(text)
}

/// Every future report entry, sorted; no 19:00 today/tomorrow switch.
private func overviewScheduleEntries(all: [ScheduleEntry], query: String) -> [ScheduleEntry] {
    let now = Date()
    var seen = Set<String>()
    return all.filter { item in
        guard scheduleReportMatches(item, query: query),
              let start = item.startDate else { return false }
        let end = item.endDate ?? start
        guard end >= now else { return false }
        return seen.insert(item.dayDedupKey).inserted
    }.sorted { lhs, rhs in
        let l = lhs.startDate ?? .distantFuture
        let r = rhs.startDate ?? .distantFuture
        if l == r { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
        return l < r
    }
}

private func isTodayAllDaySchedule(_ item: ScheduleEntry, now: Date = Date()) -> Bool {
    guard item.isAllDay, let start = item.startDate else { return false }
    let cal = Calendar.current
    let todayStart = cal.startOfDay(for: now)
    guard let todayEnd = cal.date(byAdding: .day, value: 1, to: todayStart) else { return false }
    let end = item.endDate ?? start
    return start < todayEnd && end >= todayStart
}

/// 概览 rows: every today all-day schedule first, then exactly the next three
/// timed, non-DDL schedules.  DDL rows are deliberately excluded; they live in
/// the deadline countdown card below.
private let overviewTimedLimit = 3

private func overviewPresentationEntries(_ entries: [ScheduleEntry]) -> [ScheduleEntry] {
    let nonDDL = entries.filter { !$0.isDeadlineSchedule }
    let sort: (ScheduleEntry, ScheduleEntry) -> Bool = { lhs, rhs in
        let l = lhs.startDate ?? .distantFuture
        let r = rhs.startDate ?? .distantFuture
        if l == r { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
        return l < r
    }
    let todayAllDay = nonDDL.filter { isTodayAllDaySchedule($0) }.sorted(by: sort)
    let now = Date()
    let timed = nonDDL.filter { item in
        guard !item.isAllDay, item.hasSpecificClockTime,
              let start = item.startDate else { return false }
        return start >= now
    }.sorted(by: sort)
    return todayAllDay + Array(timed.prefix(overviewTimedLimit))
}

/// Deadline-style rows due in the next three days.  A row can be included even
/// when its start is already past, as long as the deadline itself is ahead.
private func deadlineScheduleEntries(all: [ScheduleEntry], query: String) -> [ScheduleEntry] {
    let now = Date()
    let limit = now.addingTimeInterval(3 * 24 * 3600)
    var seen = Set<String>()
    return all.compactMap { item -> ScheduleEntry? in
        guard scheduleReportMatches(item, query: query) else { return nil }
        guard item.isDeadlineSchedule, let deadline = item.endDate ?? item.startDate,
              deadline >= now, deadline <= limit else { return nil }
        guard seen.insert(item.dayDedupKey).inserted else { return nil }
        return item
    }.sorted {
        ($0.endDate ?? $0.startDate ?? .distantFuture)
            < ($1.endDate ?? $1.startDate ?? .distantFuture)
    }
}

/// 「接下来」卡片实际展示的条目：今日全天在前，再接 3 个接下来的有时间日程。
/// 看板和桌面小组件大号布局共用这一份选择逻辑，保证两边顺序一致。
func scheduleNextUpEntries(from entries: [ScheduleEntry], query: String = "") -> [ScheduleEntry] {
    overviewPresentationEntries(overviewScheduleEntries(all: entries, query: query))
}

/// 「截止事项倒计时」卡片实际展示的条目（3 天内未到期的 DDL）。
func scheduleDeadlineEntries(from entries: [ScheduleEntry], query: String = "") -> [ScheduleEntry] {
    deadlineScheduleEntries(all: entries, query: query)
}

/// 「接下来」保留原来的概览逻辑：今日全天日程在前，再接 3 个接下来的有时间日程；
/// DDL 仍由下面的「截止事项倒计时」单独展示。
@MainActor
private func nextUpDisplayEntries(model: AppModel, query: String) -> [ScheduleEntry] {
    scheduleNextUpEntries(from: model.scheduleBoardEntries, query: query)
}

/// 「完结标记」主卡片只列未来 DDL；日历里已标成「⚠️ 已逾期」的不再混进来。
@MainActor
private func completionMarkEntries(model: AppModel, query: String) -> [ScheduleEntry] {
    let now = Date()
    return model.scheduleBoardEntries.filter { item in
        guard item.isDeadlineSchedule,
              let deadline = item.endDate ?? item.startDate,
              deadline >= now,
              !item.isCalendarOverdueMarked,
              scheduleReportMatches(item, query: query) else { return false }
        return true
    }.sorted { lhs, rhs in
        let l = lhs.endDate ?? lhs.startDate ?? .distantFuture
        let r = rhs.endDate ?? rhs.startDate ?? .distantFuture
        if l == r { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
        return l < r
    }
}

/// 「逾期处理」卡片只收系统日历中已标成「⚠️ 已逾期｜…」的 DDL。
/// 勾选只在本地暂存，点工具栏的完成键后才写入完成标记；
/// 写入后该条从卡片消失，日历标题同步改成「✅ 已完成｜…」。
@MainActor
private func overdueMarkEntries(model: AppModel, query: String) -> [ScheduleEntry] {
    return model.scheduleBoardEntries.filter { item in
        guard item.isCalendarOverdueMarked,
              item.isDeadlineSchedule,
              !model.isScheduleCompleted(item),
              !model.isOverdueCompletionSubmitting(item),
              scheduleReportMatches(item, query: query) else { return false }
        return true
    }.sorted { lhs, rhs in
        let l = lhs.endDate ?? lhs.startDate ?? .distantFuture
        let r = rhs.endDate ?? rhs.startDate ?? .distantFuture
        if l == r { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
        return l < r
    }
}

struct ScheduleReportMiddle: View {
    @EnvironmentObject private var model: AppModel

    private var query: String {
        model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matches(_ item: ScheduleEntry) -> Bool {
        scheduleReportMatches(item, query: query)
    }

    private var nextUpEntries: [ScheduleEntry] {
        nextUpDisplayEntries(model: model, query: query)
    }

    private var ddlEntries: [ScheduleEntry] {
        deadlineScheduleEntries(all: model.scheduleBoardEntries, query: query)
    }

    private var completionEntries: [ScheduleEntry] {
        completionMarkEntries(model: model, query: query)
    }

    private var overdueEntries: [ScheduleEntry] {
        overdueMarkEntries(model: model, query: query)
    }

    private var completionSummaryEntries: [ScheduleEntry] {
        completionEntries + overdueEntries
    }

    private var completionValue: String? {
        guard !completionSummaryEntries.isEmpty else { return nil }
        let completed = completionSummaryEntries.filter { model.isScheduleCompleted($0) }.count
        return "\(completed)/\(completionSummaryEntries.count)"
    }

    private var pending: [ScheduleEntry] {
        (model.scheduleReport?.pending ?? []).filter(matches)
    }

    private var voluntary: [ScheduleEntry] {
        (model.scheduleReport?.skipped ?? []).filter { matches($0) && $0.isVoluntaryEntry }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)],
                          alignment: .leading, spacing: 14) {
                    ScheduleCategoryCard(icon: "square.grid.2x2.fill", title: String(localized: "概述"), value: String(nextUpEntries.count + ddlEntries.count), tint: ScheduleBoardTheme.overview,
                                         selected: model.scheduleReportCategory == "overview") {
                        model.scheduleReportCategory = "overview"
                    }
                    ScheduleCategoryCard(icon: "star.fill", title: String(localized: "重要事项"), value: String(model.upcomingExams.count), tint: ScheduleBoardTheme.matter,
                                         selected: model.scheduleReportCategory == "matter") {
                        model.scheduleReportCategory = "matter"
                        model.reloadUpcomingExams()
                    }
                    ScheduleCategoryCard(icon: "exclamationmark.circle", title: String(localized: "待确认"), value: String(pending.count), tint: ScheduleBoardTheme.pending,
                                         selected: model.scheduleReportCategory == "pending") {
                        model.scheduleReportCategory = "pending"
                    }
                    ScheduleCategoryCard(icon: "person.crop.circle.badge.checkmark", title: String(localized: "需报名"), value: String(voluntary.count), tint: ScheduleBoardTheme.voluntary,
                                         selected: model.scheduleReportCategory == "voluntary") {
                        model.scheduleReportCategory = "voluntary"
                    }
                    ScheduleCategoryCard(icon: "checkmark.seal.fill", title: String(localized: "完结标记"), value: completionValue, tint: ScheduleBoardTheme.completed,
                                         selected: model.scheduleReportCategory == "completed") {
                        model.scheduleReportCategory = "completed"
                    }
                    ScheduleCategoryCard(icon: "clock.arrow.circlepath", title: String(localized: "运行记录"),
                                         value: model.scheduleReport.map { HumanDate.dateTime($0.run_start) },
                                         tint: ScheduleBoardTheme.run,
                                         selected: model.scheduleReportCategory == "run") {
                        model.scheduleReportCategory = "run"
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, rightPageMargin)
            .padding(.bottom, rightPageMargin)
        }
        .defaultScrollAnchor(.top)
    }
}

struct ScheduleReportContent: View {
    @EnvironmentObject private var model: AppModel

    private var query: String {
        model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matches(_ item: ScheduleEntry) -> Bool {
        scheduleReportMatches(item, query: query)
    }

    private var nextUpEntries: [ScheduleEntry] {
        nextUpDisplayEntries(model: model, query: query)
    }

    private var ddlEntries: [ScheduleEntry] {
        deadlineScheduleEntries(all: model.scheduleBoardEntries, query: query)
    }

    private var completionEntries: [ScheduleEntry] {
        completionMarkEntries(model: model, query: query)
    }

    private var overdueEntries: [ScheduleEntry] {
        overdueMarkEntries(model: model, query: query)
    }

    private var pending: [ScheduleEntry] {
        (model.scheduleReport?.pending ?? []).filter(matches)
    }

    private var voluntary: [ScheduleEntry] {
        (model.scheduleReport?.skipped ?? []).filter { matches($0) && $0.isVoluntaryEntry }
    }

    private var visibleMatters: [UpcomingExam] {
        guard !query.isEmpty else { return model.upcomingExams }
        return model.upcomingExams.filter { matter in
            [matter.title, matter.calendar, matter.start, matter.end, matter.kind.title]
                .joined(separator: " ")
                .localizedCaseInsensitiveContains(query)
        }
    }

    /// 未来 14 天内（含今天尚未结束）的重要事项，用于页面顶部的倒计时卡片。
    private var fourteenDayMatters: [UpcomingExam] {
        let now = Date()
        guard let limit = Calendar.current.date(byAdding: .day, value: 14, to: now) else { return [] }
        return visibleMatters.filter { matter in
            guard let start = matter.startDate else { return false }
            let end = matter.endDate ?? start
            return end >= now && start < limit
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 再审核的结果/失败原因原来只写进 @Published 字段、界面上没人读，
                // 点完按钮像是什么都没发生。所有面板顶部都显示这条消息。
                if !model.aiLookupNotice.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.sectionCaption)
                            .foregroundStyle(.secondary)
                        Text(model.aiLookupNotice)
                            .font(.sectionCaption)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button {
                            model.aiLookupNotice = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                }
                switch model.scheduleReportCategory {
                case "pending":
                    if pending.isEmpty {
                        ContentUnavailableView("没有待确认", systemImage: "checkmark.seal", description: Text("当前没有需要确认的项目。"))
                            .frame(maxWidth: .infinity, minHeight: 180)
                    } else {
                        ForEach(pending) { item in PendingScheduleInlineRow(item: item) }
                    }
                case "voluntary":
                    if voluntary.isEmpty {
                        ContentUnavailableView("没有需报名", systemImage: "person.crop.circle.badge.checkmark", description: Text("当前没有可重新加入的活动。"))
                            .frame(maxWidth: .infinity, minHeight: 180)
                    } else {
                        ForEach(voluntary) { item in VoluntaryScheduleInlineRow(item: item) }
                    }
                case "completed":
                    if completionEntries.isEmpty && overdueEntries.isEmpty {
                        ContentUnavailableView("没有完结标记", systemImage: "checkmark.seal",
                                               description: Text("没有需要标记的 DDL 任务。"))
                            .frame(maxWidth: .infinity, minHeight: 180)
                    } else {
                        if !completionEntries.isEmpty {
                            CompletionMarksCard(entries: completionEntries)
                        }
                        if !overdueEntries.isEmpty {
                            OverdueHandlingCard(entries: overdueEntries)
                        }
                    }
                case "run":
                    if let report = model.scheduleReport {
                        RunRecordPane(report: report)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ContentUnavailableView("还没有运行记录", systemImage: "clock.arrow.circlepath",
                                               description: Text("运行一次聊天日程提取后，这里会显示上次运行的时间窗口和新增日程。"))
                            .frame(maxWidth: .infinity, minHeight: 180)
                    }
                case "matter":
                    if !fourteenDayMatters.isEmpty {
                        MatterCountdownCard(matters: fourteenDayMatters)
                    }
                    if model.upcomingExamsLoading && model.upcomingExams.isEmpty {
                        ProgressView("正在读取未来三周的重要事项…")
                            .frame(maxWidth: .infinity, minHeight: 180)
                    } else if let error = model.upcomingExamsError, model.upcomingExams.isEmpty {
                        ContentUnavailableView("无法读取重要事项", systemImage: "star.fill",
                                               description: Text(error))
                            .frame(maxWidth: .infinity, minHeight: 180)
                    } else if visibleMatters.isEmpty {
                        ContentUnavailableView("未来三周没有重要事项", systemImage: "star.fill",
                                               description: Text(query.isEmpty ? String(localized: "未来 21 天内没有检索到考试、会议或行程。") : String(localized: "没有匹配的重要事项。")))
                            .frame(maxWidth: .infinity, minHeight: 180)
                    } else {
                        ForEach(visibleMatters) { matter in ImportantMatterRow(matter: matter) }
                    }
                default:
                    // 概述：AI 的具体行动建议 → 原来的概览「接下来」 → 截止事项倒计时。
                    if !model.aiDisabled {
                        SuggestionCard(suggestions: model.adviceContent?.suggestions ?? [],
                                       loading: model.adviceLoading,
                                       error: model.adviceError)
                    }
                    if !nextUpEntries.isEmpty {
                        NextUpCard(entries: nextUpEntries)
                    }
                    if !ddlEntries.isEmpty {
                        DDLCountdownCard(entries: ddlEntries)
                    }
                    if nextUpEntries.isEmpty && ddlEntries.isEmpty {
                        ContentUnavailableView("没有即将到来的日程", systemImage: "calendar",
                                               description: Text(query.isEmpty ? String(localized: "日程报告里还没有未来的日程。") : String(localized: "没有匹配的日程内容。")))
                            .frame(maxWidth: .infinity, minHeight: 180)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, rightPageMargin)
            .padding(.bottom, rightPageMargin)
        }
        .defaultScrollAnchor(.top)
        .id(model.scheduleReportCategory)
    }
}

// MARK: - 运行记录

/// 右栏卡片的统一外壳：32pt 图标列、14pt 内边距、22pt 连续圆角平面卡，
/// 与看板其余右栏卡片保持同一套格式。
struct ScheduleDetailCard<Accessory: View, Content: View>: View {
    let icon: String
    let title: String
    let tint: Color
    let accessory: Accessory
    let content: Content

    init(icon: String,
         title: String,
         tint: Color,
         @ViewBuilder accessory: () -> Accessory,
         @ViewBuilder content: () -> Content) {
        self.icon = icon
        self.title = title
        self.tint = tint
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SchedulePaneIcon(symbol: icon, tint: tint)
            VStack(alignment: .leading, spacing: SchedulePaneMetrics.titleToContentSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.glassCardTitle)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    accessory
                }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(SchedulePaneMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

/// 「完结标记」右栏主卡片：只显示未来的 DDL，用 macOS 原生复选框保存完成状态。
struct CompletionMarksCard: View {
    @EnvironmentObject private var model: AppModel
    let entries: [ScheduleEntry]

    private var completedCount: Int {
        entries.filter { model.isScheduleCompleted($0) }.count
    }

    private func completionBinding(for item: ScheduleEntry) -> Binding<Bool> {
        Binding(get: { model.isScheduleCompleted(item) },
                set: { model.setScheduleCompleted(item, $0) })
    }

    var body: some View {
        ScheduleDetailCard(icon: "checkmark.seal.fill",
                           title: String(localized: "完结标记"),
                           tint: ScheduleBoardTheme.completed) {
            SchedulePaneBadge(text: String(format: String(localized: "已完成 %lld / %lld"),
                                           completedCount, entries.count))
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.scheduleKey) { index, item in
                    DDLSelectionRow(item: item, isOn: completionBinding(for: item))
                        .padding(.top, index == 0 ? 0 : 9)
                        .padding(.bottom, index == entries.count - 1 ? 0 : 9)
                    if index < entries.count - 1 {
                        Divider()
                    }
                }
            }
        }
    }
}

/// 「逾期处理」右栏卡片：只列日历中已标为「⚠️ 已逾期」的 DDL。
/// 勾选只暂存，点工具栏原生的完成键后才会真正写入完成标记。
struct OverdueHandlingCard: View {
    @EnvironmentObject private var model: AppModel
    let entries: [ScheduleEntry]

    private var pendingCount: Int {
        entries.filter { !model.isScheduleCompleted($0) }.count
    }

    private func selectionBinding(for item: ScheduleEntry) -> Binding<Bool> {
        Binding(get: { model.isOverdueCompletionSelected(item) },
                set: { model.setOverdueCompletionSelected(item, $0) })
    }

    var body: some View {
        ScheduleDetailCard(icon: "clock.badge.exclamationmark",
                           title: String(localized: "逾期处理"),
                           tint: ScheduleBoardTheme.completed) {
            SchedulePaneBadge(text: String(format: String(localized: "待处理 %lld"), pendingCount))
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.scheduleKey) { index, item in
                    DDLSelectionRow(item: item, isOn: selectionBinding(for: item))
                        .padding(.top, index == 0 ? 0 : 9)
                        .padding(.bottom, index == entries.count - 1 ? 0 : 9)
                    if index < entries.count - 1 {
                        Divider()
                    }
                }
            }
        }
    }
}

/// 完结标记和逾期处理共用的原生复选框行。
/// 只显示竖线后的具体内容，不再把「⚠️ 已逾期｜」这类日历标记画到卡片里。
private struct DDLSelectionRow: View {
    let item: ScheduleEntry
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.deadlineDisplayTitle)
                        .font(.glassCardTitle)
                        .lineLimit(2)
                    Text(HumanDate.range(start: item.start, end: item.end))
                        .font(.sectionCaption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 8)
            SchedulePaneBadge(text: item.calendar ?? String(localized: "日程"))
        }
    }
}

/// 中栏“运行记录”对应的右栏内容：上次运行时间、时间窗口、
/// 以及上次运行实际写入日历的全部日程。
struct RunRecordPane: View {
    @EnvironmentObject private var model: AppModel
    let report: ScheduleReport

    private var tint: Color { ScheduleBoardTheme.run }

    private var lastRunDate: Date? { HumanDate.parse(report.run_start) }

    /// 和其余右栏卡片一样，在标题右侧用徽标显示这条记录的上下文。
    private var lastRunBadge: String {
        guard let lastRunDate else { return String(localized: "时间未知") }
        let seconds = max(0, Date().timeIntervalSince(lastRunDate))
        if seconds < 60 { return String(localized: "刚刚") }
        if seconds < 3600 { return String(format: String(localized: "%lld 分钟前"), Int(seconds / 60)) }
        if seconds < 86_400 { return String(format: String(localized: "%lld 小时前"), Int(seconds / 3600)) }
        return String(format: String(localized: "%lld 天前"), Int(seconds / 86_400))
    }

    private var addedEntries: [ScheduleEntry] {
        let query = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return report.created }
        return report.created.filter { scheduleReportMatches($0, query: query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScheduleDetailCard(icon: "clock.arrow.circlepath", title: String(localized: "上次运行时间"), tint: tint) {
                SchedulePaneBadge(text: lastRunBadge)
            } content: {
                Text(HumanDate.dateTime(report.run_start))
                    .font(.sectionCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScheduleDetailCard(icon: "calendar.badge.clock", title: String(localized: "时间窗口"), tint: tint) {
                SchedulePaneBadge(text: String(localized: "24 小时"))
            } content: {
                Text(HumanDate.window(report.window))
                    .font(.sectionCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScheduleDetailCard(icon: "calendar.badge.plus", title: String(localized: "上次运行添加的日程"), tint: tint) {
                SchedulePaneBadge(text: String(format: String(localized: "共 %lld 项"), report.created.count))
            } content: {
                if report.created.isEmpty {
                    Text("上次运行没有添加新的日程。")
                        .font(.sectionCaption)
                        .foregroundStyle(.secondary)
                } else if addedEntries.isEmpty {
                    Text("没有匹配的日程。")
                        .font(.sectionCaption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(addedEntries) { item in
                            RunRecordAddedRow(item: item, tint: tint)
                        }
                    }
                }
            }
        }
    }
}

private struct RunRecordAddedRow: View {
    let item: ScheduleEntry
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SchedulePaneIcon(symbol: ScheduleCategoryRule.symbol(for: item.calendar ?? "个人"),
                             tint: tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.glassCardTitle)
                    .lineLimit(2)
                Text(HumanDate.range(start: item.start, end: item.end))
                    .font(.sectionCaption)
                    .foregroundStyle(.secondary)
                if !item.suggestedLocation.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(item.suggestedLocation)
                            .font(.sectionCaption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                SchedulePaneBadge(text: item.calendar ?? String(localized: "日程"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
