// 自动化指令 · RootView

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    /// 日程看板中栏（`NavigationSplitView` 的 content 列）的理想宽度。
    /// 右栏不存宽度，永远只占剩下的空间。
    @AppStorage(SplitWidth.boardMiddleKey) private var boardMiddleIdeal: Double = 340
    /// 左侧导航栏宽度：原生可调，切换页面时共用同一个值，不会被中栏调整带着走。
    @AppStorage(SplitWidth.sidebarKey) private var sidebarIdeal: Double = 240
    @StateObject private var widthRecorder = SplitWidthRecorder()
    @StateObject private var sidebarRecorder = SplitWidthRecorder()
    /// 「所有自动化」分组的展开状态；收起/展开交给系统 Section 自己处理。
    @State private var automationsExpanded = true
    /// 「课程平台」收纳组的展开状态；用 SwiftUI 原生 DisclosureGroup 管理。
    @State private var coursePlatformsExpanded = false
    var body: some View {
        // 全部是原生 `NavigationSplitView`：
        // 日程看板是 sidebar + content + detail 三列；
        // 其它页面是 sidebar + detail 两列。选中、折叠按钮、列宽拖动都由系统提供。
        Group {
            if model.selection == .scheduleReport {
                boardSplit
            } else {
                pageSplit
            }
        }
        // 画廊需要的最小窗口：再窄侧栏和卡片就会开始互相挤。
        .frame(minWidth: 980, minHeight: 620)
        // 登记 SwiftUI 的 openSettings 动作，供“未配置 API 密钥”弹窗的
        // 「去配置」从模型层直接打开设置窗口。
        .background { SettingsLaunchBridge() }
        .sheet(isPresented: $model.showCustomCourse) {
            CustomCourseSheet(draft: model.customDraft)
                .environmentObject(model)
        }
        .sheet(item: $model.editingSchedule) { item in
            ScheduleEditSheet(item: item)
                .environmentObject(model)
        }
    }

    /// 日程看板：原生三列，content 列就是分类栏，宽度用 @AppStorage 里的 ideal。
    private var boardSplit: some View {
        NavigationSplitView {
            sidebar
        } content: {
            boardMiddleColumn
        } detail: {
            scheduleReportDetail
                .navigationTitle(model.pageTitle)
        }
    }

    /// 其它页面：原生两列，detail 铺满。
    private var pageSplit: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            DetailView()
                .toolbar { standardToolbar }
                .navigationTitle(model.pageTitle)
        }
    }

    /// 系统侧栏：和原生 App 一样用 `List(selection:)` + `Section`，
    /// 行内容只有 `Label`，选中高亮、键盘上下键、可折叠的侧栏按钮都是系统默认行为。
    private var sidebar: some View {
        List(selection: $model.selection) {
            // 自动化中心：单列一行，不属于任何分组，也不会被收起。
            Label("自动化中心", systemImage: "square.grid.2x2")
                .tag(Page.automationCenter)

            // 「所有自动化」用系统原生的可折叠 Section（macOS 右侧三角在 hover
            // 时出现，点它收起/展开），行不缩进，和其它分组对齐。
            // 行顺序由用户拖动决定，冷启动也从这个顺序里取第一个自动化。
            Section(isExpanded: $automationsExpanded) {
                ForEach(model.sidebarTopLevelAutomations) { item in
                    switch item {
                    case .single(let entry):
                        sidebarRow(entry)
                    case .coursePlatforms(let entries):
                        DisclosureGroup(isExpanded: $coursePlatformsExpanded) {
                            ForEach(entries) { entry in
                                sidebarRow(entry)
                            }
                        } label: {
                            Label("课程平台", systemImage: "graduationcap.fill")
                        }
                    }
                }
                .onMove { source, destination in
                    model.moveSidebarAutomations(fromOffsets: source, toOffset: destination)
                }
            } header: {
                Text("所有自动化")
            }

            Section {
                Label("日程看板",
                      systemImage: "calendar")
                    .tag(Page.scheduleReport)
                Label("课程讨论看板",
                      systemImage: "bubble.left.and.bubble.right")
                    .tag(Page.report)
                Label("监视器",
                      systemImage: "speedometer")
                    .tag(Page.status)
            } header: {
                Text("资料库")
            }
        }
        .listStyle(.sidebar)
        // 去掉 List 自己的滚动背景，避免侧栏顶部出现一条与内容区不一致的黑线。
        .scrollContentBackground(.hidden)
        // 左侧导航栏用 SwiftUI 原生列宽（可拖 210...320）；拖中栏分隔线时系统只改
        // content/detail 两列，侧栏宽度不动。两套 NavigationSplitView 共用同一个 ideal。
        .readColumnWidth { width in
            sidebarRecorder.record(width) { committed in
                sidebarIdeal = Double(committed)
            }
        }
        .navigationSplitViewColumnWidth(min: 210,
                                        ideal: CGFloat(min(max(sidebarIdeal, 210), 320)),
                                        max: 320)
        .onAppear {
            if case .site = model.selection { coursePlatformsExpanded = true }
        }
        .onChange(of: model.selection) { _, selection in
            if case .site = selection { coursePlatformsExpanded = true }
        }
    }

    /// 「所有自动化」分组里的行：已安装的内置自动化 + 已添加的外部自动化包。
    /// 统一用 SwiftUI 原生 `Label`，标题始终是系统侧栏字体，不会跟着图标变化；
    /// 拖动行即可调整顺序（`onMove` 由系统侧栏原生支持）。
    @ViewBuilder
    private func sidebarRow(_ entry: SidebarAutomation) -> some View {
        switch entry.kind {
        case .builtin(let id):
            if let page = model.page(for: id) {
                Label(model.automationName(id), systemImage: model.automationIcon(id))
                    .tag(page)
            }
        case .package(let package):
            Label(package.name, systemImage: package.symbol)
                .tag(Page.externalAutomation(package.id))
        }
    }

    /// 中栏：系统 `NavigationSplitView` 的 content 列，宽度交给系统，
    /// 理想宽度存在 `@AppStorage`，用户真拖过分隔线时才写回。
    private var boardMiddleColumn: some View {
        ScheduleReportMiddle()
            .readColumnWidth { width in
                widthRecorder.record(width) { committed in
                    boardMiddleIdeal = Double(committed)
                }
            }
            .rightPageTopPadding()
            .toolbar {
                ToolbarSpacer(.flexible)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.manualRefreshScheduleBoard()
                    } label: {
                        Label("刷新日程看板", systemImage: "arrow.clockwise")
                            .labelStyle(.iconOnly)
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .help("刷新日程看板")
                }
            }
            .navigationTitle(model.pageTitle)
            .navigationSplitViewColumnWidth(min: 300,
                                            ideal: CGFloat(boardMiddleIdeal),
                                            max: 560)
    }

    /// 日程看板右栏：系统搜索框和工具栏分隔线都由 SwiftUI 原生绘制。
    private var scheduleReportDetail: some View {
        Group {
            if model.scheduleReport != nil || !model.liveScheduleEntries.isEmpty {
                ScheduleReportContent()
            } else {
                ContentUnavailableView(
                    "暂无日程",
                    systemImage: "calendar.badge.clock",
                    description: Text("在“聊天日程提取”中运行后，日程会显示在这里。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, rightPageMargin)
                .padding(.bottom, rightPageMargin)
            }
        }
        .rightPageTopPadding()
        .toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) {
                ScheduleReportSearchField(text: $model.searchText)
            }
            // 完成键放在搜索框右侧，只有勾选了逾期条目才出现。
            if model.hasPendingOverdueCompletions {
                ToolbarSpacer(.fixed)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.commitPendingOverdueCompletions()
                    } label: {
                        Label("完成逾期处理", systemImage: "checkmark")
                            .labelStyle(.iconOnly)
                    }
                    .help("完成选中的逾期日程")
                }
            }
        }
        .task {
            model.refreshScheduleBoard()
        }
    }

    /// 监视器和自动化页共用的原生工具栏按钮，不带自定义尺寸或样式。
    private var stopButton: some View {
        Button {
            model.stopEverything()
        } label: {
            Label("停止", systemImage: "stop.fill")
                .labelStyle(.iconOnly)
        }
        .help("停止")
    }

    private var refreshStatusButton: some View {
        Button {
            model.refreshStatus()
        } label: {
            Label("刷新监视器", systemImage: "arrow.clockwise")
                .labelStyle(.iconOnly)
        }
        .help("刷新监视器")
    }

    @ToolbarContentBuilder
    private var standardToolbar: some ToolbarContent {
        ToolbarSpacer(.flexible)
        if model.selection == .status {
            if model.isBusy || model.isScheduleDelayPending {
                ToolbarItem(placement: .primaryAction) { stopButton }
            }
            ToolbarItem(placement: .primaryAction) { refreshStatusButton }
        } else if model.activeSite != nil || model.selection == .schedule || model.selection == .courseImport {
            if model.isRunning || model.scheduleRunning || model.courseImportRunning || model.discoveryRunning {
                ToolbarItem(placement: .primaryAction) { stopButton }
                if model.isRunning {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            model.togglePause()
                        } label: {
                            Label(model.status?.paused == true ? String(localized: "继续") : String(localized: "暂停"),
                                  systemImage: model.status?.paused == true ? "play.fill" : "pause.fill")
                                .labelStyle(.iconOnly)
                        }
                        .help(model.status?.paused == true ? String(localized: "继续") : String(localized: "暂停"))
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.start() } label: {
                    Label("运行", systemImage: "play.fill")
                        .labelStyle(.iconOnly)
                }
                .disabled(model.isBusy)
                .help("运行当前自动化")
            }
        }
        // 从右往左：搜索框（.searchable）→ 添加文件夹 → 刷新。
        if model.selection == .automationCenter {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.reloadAutomationPackages()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .help("刷新")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.addAutomationFolder()
                } label: {
                    Label("添加文件夹", systemImage: "folder.badge.plus")
                        .labelStyle(.iconOnly)
                }
                .help("添加文件夹")
            }
        }
        if model.selection == .report {
            ToolbarItem(placement: .primaryAction) {
                Button { model.reloadReport() } label: {
                    Label("刷新课程讨论看板", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .help("刷新课程讨论看板")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.openDiscussionReport() } label: {
                    Label("打开课程讨论看板原文件", systemImage: "doc.text")
                        .labelStyle(.iconOnly)
                }
                .help("打开课程讨论看板原文件")
            }
        }
        if model.activeSite != nil || model.selection == .schedule || model.selection == .courseImport {
            ToolbarItem(placement: .primaryAction) {
                Picker("查看方式", selection: $model.layoutMode) {
                    Image(systemName: "square.grid.2x2").tag(TaskLayout.grid)
                    Image(systemName: "list.bullet").tag(TaskLayout.list)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("切换查看方式")
            }
        }
    }
}

struct DetailView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if let site = model.activeSite {
                PlatformView(site: site)
            } else if model.selection == .schedule {
                ScheduleView()
            } else if model.selection == .courseImport {
                CourseImportView()
            } else if model.selection == .report {
                CourseReportView()
            } else if model.selection == .automationCenter {
                AutomationCenterView()
            } else if case .externalAutomation(let name)? = model.selection {
                ExternalAutomationView(folderName: name)
            } else {
                StatusScreen()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .rightPageTopPadding()
    }
}


// MARK: - Platform screen
