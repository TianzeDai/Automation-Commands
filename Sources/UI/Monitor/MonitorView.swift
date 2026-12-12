// 自动化指令 · MonitorView

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct StatusScreen: View {
    @EnvironmentObject private var model: AppModel

    private var status: EngineStatus? { model.status }
    private var connected: Bool { status?.connected == true }
    private var running: Bool { status?.running == true && !(status?.stale == true) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                StatusHero(
                    status: status,
                    connected: connected,
                    running: running,
                    scheduleRunning: model.scheduleRunning,
                    courseImportRunning: model.courseImportRunning,
                    discoveryRunning: model.discoveryRunning,
                    scheduleDelayPending: model.isScheduleDelayPending,
                    schedulePhaseTitle: model.schedulePhaseTitle,
                    taskNote: taskNote,
                    progress: heroProgress,
                    progressLabel: heroProgressLabel
                )
                .padding(.horizontal, rightPageMargin)
                // 货架自己只加左侧页边距，内容可滚到窗口右边缘，
                // 和自动化中心「已安装 / 可添加」完全同一套布局。
                AutomationOverview()
                ActivityCard()
                    .padding(.horizontal, rightPageMargin)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, rightPageMargin)
        }
        .defaultScrollAnchor(.top)
        .task { model.reloadScheduleReport() }
    }

    private var taskNote: String {
        if model.discoveryRunning { return "\(model.discoverySite.title) · \(model.discoveryMessage)" }
        if model.courseImportRunning { return model.courseImportContentSummary }
        if model.scheduleRunning { return model.schedulePhaseDetail }
        if model.isScheduleDelayPending {
            return model.scheduleDelayText
        }
        guard connected else { return String(localized: "等待后台引擎连接") }
        if let title = status?.detail?.title, !title.isEmpty {
            let site = status?.site == "yuketang"
                ? String(localized: "长江雨课堂")
                : (status?.site == "mooc" ? String(localized: "中国大学MOOC") : String(localized: "自动化"))
            return "\(site) · \(statusLabel(status?.state ?? ""))"
        }
        return running ? statusLabel(status?.state ?? "") : String(localized: "后台引擎已连接")
    }

    private var heroProgress: Double? {
        model.currentTopBarProgress?.value
    }

    private var heroProgressLabel: String? {
        if model.discoveryRunning { return nil }
        return model.currentTopBarProgress?.label
    }

}

struct RadarOrb: View {
    let active: Bool
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle()
                    .fill(color.opacity(0.12))
                    .frame(width: 48, height: 48)
                if active {
                    ForEach(0..<3, id: \.self) { i in
                        let phase = (t * 0.7 + Double(i) / 3.0).truncatingRemainder(dividingBy: 1)
                        Circle()
                            .stroke(color.opacity(0.42 * (1 - phase)), lineWidth: 1.2)
                            .frame(width: 16 + phase * 34, height: 16 + phase * 34)
                    }
                    Circle()
                        .trim(from: 0, to: 0.23)
                        .stroke(
                            AngularGradient(colors: [color.opacity(0), color.opacity(0.9)], center: .center),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round)
                        )
                        .frame(width: 42, height: 42)
                        .rotationEffect(.degrees(t * 110))
                }
                Circle()
                    .fill(color)
                    .frame(width: 13, height: 13)
            }
            .frame(width: 48, height: 48)
        }
    }
}

struct AutomationOverview: View {
    @EnvironmentObject private var model: AppModel
    @State private var hoveredAutomation: String?

    private var engineSite: Site? {
        guard let s = model.status?.site else { return nil }
        return s == "yuketang" ? .yuketang : (s == "mooc" ? .mooc : nil)
    }
    private var engineRunning: Bool { model.isRunning }

    private var courseImportOptionSummary: String {
        model.courseImportContentSummary
    }

    private var courseImportRunningDetail: String {
        let message = model.courseImportMessage
        if message.hasPrefix("失败") || message.contains("Failed")
            || message.contains("已停止") || message.contains("Stopped") {
            return message
        }
        if model.courseImportPhase == "calendar" {
            return String(localized: "写入日历")
        }
        return model.courseImportFetchStageLabel
    }

    private var courseImportOptionDetail: String {
        if !model.courseImportScheduleEnabled && !model.courseImportExamEnabled {
            return String(localized: "请选择课程或考试")
        }
        if model.courseImportAutoEnabled {
            return String(format: String(localized: "每%@ %@ 自动运行"),
                          model.courseImportWeekdayName,
                          HumanDate.clock(model.courseImportTime))
        }
        switch (model.courseImportScheduleEnabled, model.courseImportExamEnabled) {
        case (true, true): return String(localized: "手动运行 · 课程和考试")
        case (true, false): return String(localized: "手动运行 · 课程")
        case (false, true): return String(localized: "手动运行 · 考试")
        case (false, false): return ""
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let id = runningAutomationID {
                // 运行中不显示货架：只保留当前自动化，并铺满页面宽度。
                runningCard(id)
                    .padding(.horizontal, rightPageMargin)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            } else {
                AutomationShelf {
                    ForEach(model.visibleAutomationOrder, id: \.self) { id in
                        automationCard(id, hovering: hoveredAutomation == id)
                            .frame(width: monitorShelfCardWidth,
                                   height: monitorCardHeight,
                                   alignment: .topLeading)
                            .onHover { inside in
                                if inside {
                                    hoveredAutomation = id
                                } else if hoveredAutomation == id {
                                    hoveredAutomation = nil
                                }
                            }
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // SwiftUI 原生过渡：货架淡出，运行卡片从顶部轻微放大并淡入。
        .animation(.snappy(duration: 0.28), value: runningAutomationID)
    }

    /// 运行中时所有颜色卡片都收成“图标 + 标题 + 状态点/停止键”，
    /// 不显示副标题、详情等小字；空闲时恢复完整信息。
    private var anyAutomationRunning: Bool { runningAutomationID != nil }

    /// 当前正在运行的自动化。优先级和顶部任务条一致：
    /// 课程录入 → 聊天日程提取 → 课程检索 → 课程播放。
    private var runningAutomationID: String? {
        if model.courseImportRunning { return "courseImport" }
        if model.scheduleRunning { return "schedule" }
        if model.discoveryRunning {
            return model.discoverySite == .mooc ? "mooc" : "yuketang"
        }
        if engineRunning, let site = engineSite { return site.rawValue }
        return nil
    }

    private func automationTint(_ id: String) -> Color {
        switch id {
        case "mooc": return CardPalette.blue.color
        case "yuketang": return CardPalette.indigo.color
        case "schedule": return CardPalette.amber.color
        case "courseImport": return CardPalette.blue.color
        default: return CardPalette.gray.color
        }
    }

    private func runningDetail(_ id: String) -> String {
        switch id {
        case "mooc": return moocDetail
        case "yuketang": return yktDetail
        case "courseImport": return courseImportRunningDetail
        case "schedule": return scheduleDetail
        default: return ""
        }
    }

    private func runningProgress(_ id: String) -> TaskCardProgress? {
        if model.discoveryRunning {
            return TaskCardProgress(value: nil, label: nil, indeterminate: true)
        }
        // 规则：只有雨课堂和慕课的卡片显示小进度条（当前视频/文档进度），
        // 进度条旁用 SwiftUI 的 Text 显示时间或页码注解。聊天日程提取、
        // 课程录入等其他自动化即使在运行，也不在卡片上显示进度条。
        switch id {
        case "mooc":
            let (value, label) = progress(for: .mooc)
            return value.map { TaskCardProgress(value: $0, label: label) }
        case "yuketang":
            let (value, label) = progress(for: .yuketang)
            return value.map { TaskCardProgress(value: $0, label: label) }
        default:
            return nil
        }
    }

    /// 运行卡片直接复用自动化专属页「列表」查看方式的 `TaskCard` 代码。
    /// 只有雨课堂/慕课在底部显示视频或文档进度条；其他自动化不显示卡片进度条。
    private func runningCard(_ id: String) -> some View {
        TaskCard(
            icon: model.automationSymbol(id),
            title: model.automationName(id),
            subtitle: runningDetail(id),
            tint: automationTint(id),
            style: .list,
            progress: runningProgress(id),
            accessory: {
                // 和专属页色卡右上角的 32×32 圆形按钮同尺寸、同位置。
                MonitorStopButton { model.stopEverything() }
            },
            footer: { EmptyView() }
        )
        .environment(\.cardNamespace, "monitor")
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func automationCard(_ id: String, hovering: Bool) -> some View {
        switch id {
        case "mooc":
            AutomationStatusCard(
                icon: model.automationSymbol("mooc"),
                title: String(localized: "中国大学MOOC"),
                subtitle: model.activeCourseName(for: .mooc),
                detail: moocDetail,
                tint: automationTint(id),
                active: (engineRunning && engineSite == .mooc) || (model.discoveryRunning && model.discoverySite == .mooc),
                compact: anyAutomationRunning,
                progress: (model.discoveryRunning && model.discoverySite == .mooc) ? nil : progress(for: .mooc).0,
                progressLabel: (model.discoveryRunning && model.discoverySite == .mooc)
                    ? nil
                    : progress(for: .mooc).1,
                indeterminate: model.discoveryRunning && model.discoverySite == .mooc,
                hovering: hovering,
                accessory: { hovering in
                    MonitorRunButton(disabled: model.isBusy, visible: hovering) {
                        model.start(site: .mooc)
                    }
                }
            )
        case "yuketang":
            AutomationStatusCard(
                icon: model.automationSymbol("yuketang"),
                title: String(localized: "长江雨课堂"),
                subtitle: model.activeCourseName(for: .yuketang),
                detail: yktDetail,
                tint: automationTint(id),
                active: (engineRunning && engineSite == .yuketang) || (model.discoveryRunning && model.discoverySite == .yuketang),
                compact: anyAutomationRunning,
                progress: (model.discoveryRunning && model.discoverySite == .yuketang) ? nil : progress(for: .yuketang).0,
                progressLabel: (model.discoveryRunning && model.discoverySite == .yuketang)
                    ? nil
                    : progress(for: .yuketang).1,
                indeterminate: model.discoveryRunning && model.discoverySite == .yuketang,
                hovering: hovering,
                accessory: { hovering in
                    MonitorRunButton(disabled: model.isBusy, visible: hovering) {
                        model.start(site: .yuketang)
                    }
                }
            )
        case "courseImport":
            AutomationStatusCard(
                icon: model.automationSymbol("courseImport"),
                title: String(localized: "课程录入"),
                subtitle: courseImportOptionSummary,
                detail: model.courseImportRunning
                    ? courseImportRunningDetail
                    : courseImportOptionDetail,
                tint: automationTint(id),
                active: model.courseImportRunning,
                compact: anyAutomationRunning,
                progress: nil,
                progressLabel: nil,
                indeterminate: false,
                hovering: hovering,
                accessory: { hovering in
                    MonitorRunButton(disabled: model.isBusy, visible: hovering) {
                        model.startCourseImport()
                    }
                }
            )
        case "schedule":
            AutomationStatusCard(
                icon: model.automationSymbol("schedule"),
                title: String(localized: "聊天日程提取"),
                subtitle: scheduleSubtitle,
                detail: scheduleDetail,
                tint: automationTint(id),
                active: model.scheduleRunning || model.isScheduleDelayPending,
                compact: anyAutomationRunning,
                progress: nil,
                progressLabel: nil,
                indeterminate: false,
                hovering: hovering,
                accessory: { hovering in
                    MonitorRunButton(disabled: model.isBusy, visible: hovering) {
                        model.startScheduleExtraction(skipIdle: true)
                    }
                }
            )
        default:
            EmptyView()
        }
    }

    private func progress(for site: Site) -> (Double?, String?) {
        guard engineRunning, engineSite == site else { return (nil, nil) }
        if let video = model.status?.detail?.video, let duration = video.duration, duration > 0 {
            return (min(max((video.time ?? 0) / duration, 0), 1), "\(formatTime(video.time)) / \(formatTime(duration))")
        }
        if let doc = model.status?.detail?.doc,
           let parsed = documentProgress(doc) {
            return (parsed.0, parsed.1)
        }
        return (nil, nil)
    }

    private func documentProgress(_ doc: String) -> (Double, String)? {
        let numbers = doc.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count >= 2, numbers[1] > 0 else { return nil }
        let current = max(0, min(numbers[0], numbers[1]))
        return (Double(current) / Double(numbers[1]),
                String(format: String(localized: "文档 %lld / %lld"), current, numbers[1]))
    }

    private var moocDetail: String {
        if model.discoveryRunning && model.discoverySite == .mooc {
            return String(format: String(localized: "正在自动检索课程 · %@"), model.discoveryMessage)
        }
        if engineRunning && engineSite == .mooc {
            return String(format: String(localized: "%@ · %@"),
                          statusLabel(model.status?.state ?? ""),
                          speedLabel(model.status?.speed ?? model.moocSpeed))
        }
        return String(format: String(localized: "视频%@ · 文档%@ · %@"),
                      model.moocVideo ? String(localized: "开") : String(localized: "关"),
                      model.moocDoc ? String(localized: "开") : String(localized: "关"),
                      speedLabel(model.moocSpeed))
    }

    private var yktDetail: String {
        if model.discoveryRunning && model.discoverySite == .yuketang {
            return String(format: String(localized: "正在自动检索课程 · %@"), model.discoveryMessage)
        }
        if engineRunning && engineSite == .yuketang {
            return String(format: String(localized: "%@ · %@"),
                          statusLabel(model.status?.state ?? ""),
                          speedLabel(model.status?.speed ?? model.yktSpeed))
        }
        return String(format: String(localized: "视频%@ · %@"),
                      model.yktVideo ? String(localized: "开") : String(localized: "关"),
                      speedLabel(model.yktSpeed))
    }

    private var scheduleLiveAppName: String {
        switch model.scheduleLiveApp {
        case "wechat": return String(localized: "微信")
        case "qq": return "QQ"
        case "wecom": return String(localized: "企业微信")
        default: return ""
        }
    }

    private func chatAppName(_ key: String) -> String {
        switch key {
        case "wechat": return String(localized: "微信")
        case "qq": return "QQ"
        case "wecom": return String(localized: "企业微信")
        default: return key
        }
    }

    private var scheduleSubtitle: String {
        if model.scheduleRunning {
            if model.schedulePhase == .organizing { return String(localized: "整理日程") }
            // 没拿到实时进度时显示本次实际选中的聊天软件，而不是写死“后台提取”。
            if !scheduleLiveAppName.isEmpty { return scheduleLiveAppName }
            if model.scheduleActiveChatApps.isEmpty { return String(localized: "整理日程") }
            return model.scheduleActiveChatApps.map(chatAppName).joined(separator: " · ")
        }
        if model.isScheduleDelayPending { return String(localized: "已排程") }
        if let report = model.scheduleReport {
            return String(format: String(localized: "已写入 %lld · 待确认 %lld"),
                          report.created.count + report.updated.count,
                          report.pending.count)
        }
        return String(localized: "尚未运行")
    }

    private var scheduleDetail: String {
        if model.scheduleRunning {
            if model.schedulePhase == .organizing {
                return String(localized: "写入日历")
            }
            if !model.scheduleLiveChat.isEmpty {
                return model.scheduleLiveChat
            }
            // 显示本次运行的真实模式：无人值守才是“后台提取”，否则是“提取聊天”。
            return model.scheduleActiveUnattended
                ? String(localized: "后台提取")
                : String(localized: "提取聊天")
        }
        if model.isScheduleDelayPending { return model.scheduleDelayText }
        if let report = model.scheduleReport {
            return String(format: String(localized: "上次运行：%@"), HumanDate.dateTime(report.run_start))
        }
        return String(localized: "最近一次日程报告")
    }
}

/// 运行卡片右上角的停止键：与专属页色卡的圆形勾选键同尺寸、同位置。
struct MonitorStopButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "stop.circle.fill")
                .font(.title.weight(.medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: 32, height: 32)
        .help("停止")
        .accessibilityLabel(Text("停止"))
    }
}

/// 监视器色卡右上角的运行键：和原来的圆形勾选键同尺寸、同位置、同白色前景，
/// 使用不带层次渲染的单色 play.circle.fill；所有卡片共用 isBusy 互斥。
/// 运行键平时隐藏，鼠标移到对应整张卡片上时才显示。
struct MonitorRunButton: View {
    let disabled: Bool
    let visible: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.circle.fill")
                .font(.title.weight(.medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: 32, height: 32)
        .disabled(disabled)
        .opacity(visible ? (disabled ? 0.35 : 1) : 0)
        .allowsHitTesting(visible)
        .animation(.easeInOut(duration: 0.12), value: visible)
        .help("运行")
    }
}

struct AutomationStatusCard<Accessory: View>: View {
    @EnvironmentObject private var model: AppModel
    let icon: String
    let title: String
    let subtitle: String
    let detail: String
    let tint: Color
    let active: Bool
    let compact: Bool
    let progress: Double?
    let progressLabel: String?
    let indeterminate: Bool
    let hovering: Bool
    private let accessory: (Bool) -> Accessory

    init(
        icon: String,
        title: String,
        subtitle: String,
        detail: String,
        tint: Color,
        active: Bool,
        compact: Bool,
        progress: Double?,
        progressLabel: String?,
        indeterminate: Bool,
        hovering: Bool,
        @ViewBuilder accessory: @escaping (Bool) -> Accessory
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.tint = tint
        self.active = active
        self.compact = compact
        self.progress = progress
        self.progressLabel = progressLabel
        self.indeterminate = indeterminate
        self.hovering = hovering
        self.accessory = accessory
    }

    private var appearanceKey: String { "monitor.\(title)" }
    private var effectiveIcon: String { model.cardIcon(icon, key: appearanceKey) }
    private var effectiveTint: Color { model.cardTint(tint, key: appearanceKey) }
    private var selectedPalette: CardPalette? {
        model.cardColors[appearanceKey].flatMap(CardPalette.stored)
    }
    private var effectivePalette: CardPalette? {
        selectedPalette ?? CardPalette.matching(tint)
    }
    private var resolvedTint: Color {
        effectivePalette?.color ?? effectiveTint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top) {
                Image(systemName: effectiveIcon)
                    .resizable()
                    .scaledToFit()
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .frame(width: 24, height: 24)
                Spacer(minLength: 8)
                accessory(hovering).frame(minHeight: 32)
            }
            // 文字间距保持原样：标题、副标题、详情之间统一 3pt。
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.glassCardTitle).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.72)
                    Circle().fill(active ? Color.green : Color.white.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
                if !compact {
                    Text(subtitle).font(.sectionCaption).foregroundStyle(.white.opacity(0.82)).lineLimit(1)
                    Text(detail).font(.sectionCaption).foregroundStyle(.white.opacity(active ? 1 : 0.78)).lineLimit(1)
                }
                if active && (indeterminate || progress != nil || progressLabel != nil) {
                    // 进度条和注解共用 SwiftUI 的 HStack：ProgressView 在左、
                    // Text 在右，和运行卡片底部完全同一套组件，没有任何自绘。
                    AutomationProgressRow(value: progress,
                                          label: progressLabel,
                                          indeterminate: indeterminate,
                                          tint: .white,
                                          labelColor: .white.opacity(0.82))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, automationCardVerticalInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shortcutCardSurface(resolved: resolvedTint, palette: effectivePalette)
        // contentShape 必须放在 overlay 前面：放在后面会先吃掉右键，
        // 监视器卡片的右键自定义面板就打不开了。
        .contentShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
        .overlay {
            RightClickCatcher {
                model.cardIconSearch = ""
                model.cardEditorKey = appearanceKey
            }
        }
        .popover(isPresented: Binding(
            get: { model.cardEditorKey == appearanceKey },
            set: { if !$0 && model.cardEditorKey == appearanceKey { model.cardEditorKey = nil } }
        ), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            CardAppearancePopover(defaultIcon: icon, cardKey: appearanceKey,
                                  cardTitle: title, cardSubtitle: subtitle,
                                  resolvedPreviewColor: resolvedTint)
                .environmentObject(model)
        }
    }
}

struct StatusHero: View {
    let status: EngineStatus?
    let connected: Bool
    let running: Bool
    let scheduleRunning: Bool
    let courseImportRunning: Bool
    let discoveryRunning: Bool
    let scheduleDelayPending: Bool
    let schedulePhaseTitle: String
    let taskNote: String
    let progress: Double?
    let progressLabel: String?

    private var title: String {
        if courseImportRunning { return String(localized: "课程录入") }
        if scheduleRunning { return schedulePhaseTitle }
        if discoveryRunning { return String(localized: "检索课程") }
        if scheduleDelayPending { return String(localized: "等待定时运行") }
        if !connected { return String(localized: "后台引擎未连接") }
        if status?.stale == true { return String(localized: "运行状态没有更新") }
        if running {
            if let title = status?.detail?.title, !title.isEmpty {
                return title.replacingOccurrences(of: "（已完成）", with: "")
            }
            return String(localized: "运行中")
        }
        return String(localized: "空闲")
    }

    private var subtitle: String {
        if courseImportRunning || scheduleRunning || discoveryRunning || scheduleDelayPending { return taskNote }
        if !connected { return String(localized: "请确认后台引擎正在运行") }
        if status?.stale == true { return String(localized: "后台可能被系统挂起，请刷新或重新启动") }
        if running {
            let site = status?.site == "yuketang"
                ? String(localized: "长江雨课堂")
                : String(localized: "中国大学MOOC")
            return "\(site) · \(statusLabel(status?.state ?? ""))"
        }
        return String(localized: "后台引擎已连接")
    }

    private var orbColor: Color {
        if scheduleRunning || courseImportRunning || discoveryRunning { return .green }
        if !connected || status?.stale == true { return .orange }
        return running ? .green : .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 13) {
                RadarOrb(active: scheduleRunning || courseImportRunning || discoveryRunning || (running && connected && status?.stale != true), color: orbColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.glassCardTitle).lineLimit(1)
                    Text(subtitle)
                        .font(.sectionCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            if running || scheduleRunning || courseImportRunning || discoveryRunning {
                AutomationProgressRow(value: progress,
                                      label: progressLabel,
                                      indeterminate: progress == nil,
                                      tint: .accentColor,
                                      labelColor: .secondary)
            }
        }
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassCard()
    }
}

struct ActivityCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("活动记录").font(.sectionCaption).foregroundStyle(.secondary)
                Spacer()
            }
            if model.events.isEmpty {
                Text("暂无活动").font(.sectionCaption).foregroundStyle(.secondary)
            } else {
                ForEach(model.events.prefix(8)) { event in
                    HStack(alignment: .top, spacing: 9) {
                        Text(HumanDate.time(event.date))
                            .font(.sectionCaption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: 92, alignment: .leading)
                        Text(event.text)
                            .font(.sectionCaption)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}

// MARK: - Custom course
