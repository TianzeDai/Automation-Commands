import AppKit
import Combine
import SwiftUI

// MARK: - Settings colors

private extension Color {
    /// System Settings uses a slightly tinted window in light mode and a very
    /// dark neutral window in dark mode.
    static let settingsBackground = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.118, alpha: 1)
            : NSColor(srgbRed: 0.949, green: 0.949, blue: 0.969, alpha: 1)
    })

    /// Cards are one step lighter than the window in dark mode and white in
    /// light mode.
    static let settingsCard = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.173, green: 0.173, blue: 0.180, alpha: 1)
            : .white
    })
}

// MARK: - Root

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case automation
    case ai
    case permissions
    case advanced

    var id: String { rawValue }
}

/// 设置窗口所有分页切换（包括「去配置」跳转）共用同一个窗口缩放动画。
let settingsWindowResizeAnimation = Animation.easeInOut(duration: 0.18)

struct SettingsView: View {
    /// 当前分区由 `AppModel` 持有：没有密钥时的「去配置」可以直接切到 AI 页。
    @EnvironmentObject private var model: AppModel

    private let windowWidth: CGFloat = 760
    /// 「自动化项目」是唯一不按内容自动调整的分页：它按已安装项目拼接，
    /// 内容最长，固定高度后在 grouped Form 里滚动。
    private let automationTabHeight: CGFloat = 620

    var body: some View {
        Group {
            if model.settingsTab == .automation {
                // 这一页不参与内容自适应：固定高度，Form 保持原生滚动。
                tabs
                    .frame(width: windowWidth, height: automationTabHeight)
            } else {
                // 其余分页按当前内容收紧窗口；内容变化时窗口也会跟着贴合。
                tabs
                    .frame(width: windowWidth)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .windowResizeAnchor(.top)
        .background(Color.settingsBackground)
    }

    /// 手动切换分页和「去配置」跳转都走同一个动画事务，
    /// 由 SwiftUI 在 macOS 27 里把内容尺寸变化与窗口缩放同步起来。
    private var tabSelection: Binding<SettingsTab> {
        Binding(
            get: { model.settingsTab },
            set: { tab in
                withAnimation(settingsWindowResizeAnimation) { model.settingsTab = tab }
            }
        )
    }

    private var tabs: some View {
        TabView(selection: tabSelection) {
            pane(.general, title: String(localized: "通用"), icon: "gearshape") {
                GeneralSettingsPane()
            }
            pane(.automation, title: String(localized: "自动化项目"), icon: "gearshape.2") {
                AutomationSettingsPane()
            }
            pane(.ai, title: String(localized: "AI"), icon: "sparkles") {
                AISettingsPane()
            }
            pane(.permissions, title: String(localized: "权限"), icon: "lock.shield") {
                PermissionsSettingsPane()
            }
            pane(.advanced, title: String(localized: "高级"), icon: "slider.horizontal.3") {
                AdvancedSettingsPane()
            }
        }
    }

    private func pane<Content: View>(_ tab: SettingsTab,
                                     title: String,
                                     icon: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        Form {
            content()
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground)
        .tag(tab)
        .tabItem { Label(title, systemImage: icon) }
    }
}

// MARK: - Building blocks

struct SettingsSection<Content: View>: View {
    let title: String?
    let footer: String?
    let content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        Section {
            content
        } header: {
            if let title, !title.isEmpty {
                Text(title)
            }
        } footer: {
            if let footer, !footer.isEmpty {
                Text(footer)
            }
        }
    }
}

struct SettingsRow<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let trailing: Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        LabeledContent {
            trailing
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct SettingsActionRow<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 8) {
            content
        }
    }
}

struct SettingsNoteRow: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        HStack(alignment: .top) {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

struct SettingsDivider: View {
    var body: some View {
        EmptyView()
    }
}

struct PermissionStatus: View {
    let allowed: Bool?

    var body: some View {
        Text(allowed == true
             ? String(localized: "已允许")
             : (allowed == false ? String(localized: "未允许") : String(localized: "未确定")))
            .font(.system(size: 12))
            .foregroundStyle(allowed == true ? Color.green : (allowed == false ? Color.orange : Color.secondary))
    }
}

// MARK: - 通用

struct GeneralSettingsPane: View {
    @EnvironmentObject private var model: AppModel

    private var folders: [String] {
        [model.builtinAutomationFolder] + model.automationFolderPaths
    }

    private func title(for folder: String) -> String {
        if folder == model.builtinAutomationFolder {
            return String(localized: "App 内置目录")
        }
        let name = (folder as NSString).lastPathComponent
        return name.isEmpty ? folder : name
    }

    var body: some View {
        SettingsSection(String(localized: "自动化资源"),
                        footer: String(localized: "自动化指令会在这些文件夹里查找自动化项目。")) {
                ForEach(Array(folders.enumerated()), id: \.element) { _, folder in
                    SettingsRow(title(for: folder), subtitle: folder) {
                        if folder != model.builtinAutomationFolder {
                            Button {
                                model.removeAutomationFolder(folder)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .help(String(localized: "移除"))
                        }
                    }
                    SettingsDivider()
                }
                SettingsRow(String(localized: "添加文件夹…")) {
                    Button(String(localized: "选择…")) {
                        model.addAutomationFolder()
                    }
                    .buttonStyle(.bordered)
                }
            }
    }
}

// MARK: - 自动化项目

struct AutomationSettingsPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            ForEach(model.installedBuiltinOrder, id: \.self) { id in
                section(for: id)
            }
        }
        .task { model.refreshScheduleCalendars() }
    }

    @ViewBuilder
    private func section(for id: String) -> some View {
        switch id {
        case "mooc":
            accountPane(site: .mooc)
        case "yuketang":
            accountPane(site: .yuketang)
        case "schedule":
            schedulePanes
        case "courseImport":
            courseImportPane
        default:
            EmptyView()
        }
    }

    private func accountPane(site: Site) -> some View {
        SettingsSection(model.automationName(site.rawValue),
                        footer: String(localized: "账号和密码只在登录窗口中输入，不再保存在设置里。")) {
            SettingsRow(String(localized: "登录")) {
                Button("打开登录窗口…") {
                    model.openLoginWindow(for: site)
                }
                .buttonStyle(.bordered)
            }
            if site == .mooc {
                SettingsDivider()
                TextField("讨论区显示名", text: $model.discussionDisplayName, prompt: Text("你的名字"))
                    .help(String(localized: "用于判断你是否已经回复过某个主题。只保存在本机；留空则只按本机记录去重。"))
            }
        }
    }

    private var schedulePanes: some View {
        Group {
            SettingsSection(String(localized: "聊天日程提取"),
                            footer: String(localized: "用逗号分隔。企业微信只读取“消息”会话。")) {
                TextField("不读取的群聊关键词", text: $model.chatFilterKeywords, prompt: Text("年级交流群"))
            }

            SettingsSection(String(localized: "日程类别"),
                            footer: String(localized: "每个类别最多 3 个提醒。修改会立即保存，并用于下一次日程提取。")) {
                ForEach(ScheduleCategoryRule.categoryOrder, id: \.self) { category in
                    ScheduleCategorySettingsRow(category: category)
                }
            }

            SettingsSection(String(localized: "系统日历"),
                            footer: String(localized: "日历权限未开启时，日程无法写入。")) {
                SettingsRow(String(localized: "可写入的日历"),
                            subtitle: String(localized: "日程类别可以从这些系统日历中选择。")) {
                    HStack(spacing: 8) {
                        Text(model.scheduleCalendarTitles.isEmpty
                             ? "—"
                             : String(format: String(localized: "%lld 个"),
                                      model.scheduleCalendarTitles.count))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Button("刷新") {
                            model.refreshScheduleCalendars()
                        }
                        .buttonStyle(.bordered)
                        Button("打开日历设置…") {
                            model.openCalendarPrivacySettings()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                if !model.scheduleCalendarAccessMessage.isEmpty {
                    SettingsDivider()
                    SettingsNoteRow(text: model.scheduleCalendarAccessMessage, tint: .orange)
                }
                SettingsDivider()
                SettingsRow(String(localized: "恢复默认设置"),
                            subtitle: String(localized: "恢复三个类别的默认日历和提醒。")) {
                    Button("恢复…") {
                        model.resetScheduleCategoryRules()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private var courseImportPane: some View {
        SettingsSection(String(localized: "课程录入"),
                        footer: String(localized: "网址请填写你所在学校的课表页面。AI 识别会把网页文字发送给 DeepSeek；账号和密码仍只在登录窗口中输入。")) {
            TextField("课表页面网址", text: $model.courseImportURL, prompt: Text("https://…"))
            TextField("考试页面网址", text: $model.courseImportExamURL, prompt: Text("https://…"))
                .help(String(localized: "AI 识别开启时，勾选“录入考试”会读取这个页面；留空则和课表页共用。"))
            SettingsDivider()
            SettingsRow(String(localized: "AI 识别网页"),
                        subtitle: String(localized: "用隐藏浏览器读取页面，再由 AI 提取任意格式的课表；关闭则走教务系统接口。")) {
                Toggle("", isOn: Binding(
                    get: { model.courseImportUseAI },
                    set: { model.setCourseImportUseAI($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(model.aiDisabled)
            }
            SettingsDivider()
            TextField("开学第一周周一", text: $model.courseImportWeekStart, prompt: Text("2026-08-31"))
                .help(String(localized: "可选，格式 2026-08-31。网页没有写周次起点时使用。"))
            SettingsDivider()
            SettingsRow(String(localized: "登录"),
                        subtitle: model.courseImportLoggedIn
                            ? String(localized: "登录窗口会话已保存")
                            : String(localized: "尚未登录，请打开登录窗口完成登录")) {
                HStack(spacing: 8) {
                    Text(model.courseImportLoggedIn
                         ? String(localized: "会话已保存")
                         : String(localized: "未登录"))
                        .font(.system(size: 12))
                        .foregroundStyle(model.courseImportLoggedIn ? Color.green : Color.orange)
                    if model.courseImportLoggedIn {
                        Button("清除会话", role: .destructive) {
                            model.clearCourseImportSession()
                        }
                        .buttonStyle(.bordered)
                    }
                    Button("打开登录窗口…") {
                        model.openCourseImportLoginWindow()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

}

struct ScheduleCategorySettingsRow: View {
    @EnvironmentObject private var model: AppModel
    let category: String

    private var rule: ScheduleCategoryRule { model.scheduleCategoryRule(category) }
    private var reminderChips: [Int] { rule.reminders.sorted() }

    private var calendarMissing: Bool {
        !model.scheduleCalendarTitles.isEmpty
            && !model.scheduleCalendarTitles.contains(rule.calendar)
    }

    var body: some View {
        Group {
            // 放进 grouped Form 后，SwiftUI 会把日历选择器画成系统设置里的
            // “文字 + 右侧圆形上下按钮”，不套任何自绘外框。
            Picker(selection: Binding(
                get: { rule.calendar },
                set: { model.setScheduleCategoryCalendar(category, calendar: $0) }
            )) {
                ForEach(model.scheduleCalendarOptions(for: rule), id: \.self) { name in
                    // 选项是真实的日历名（数据），内置的几个在英文下显示译文，自建的原样显示。
                    Text(LocalizedStringKey(name)).tag(name)
                }
            } label: {
                Label {
                    // 分类名是数据键，但内置的几个（课程与考试/作业/个人）在英文下走一遍
                    // key 查找就能显示译文；用户自建的分类查不到会原样显示。
                    Text(LocalizedStringKey(category))
                        .font(.system(size: 13, weight: .medium))
                } icon: {
                    Image(systemName: ScheduleCategoryRule.symbol(for: category))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                }
            }
            .pickerStyle(.menu)

            HStack(spacing: 6) {
                Text(String(localized: "提醒"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    // 英文 “Reminder” 比中文宽，固定 40pt 会被折成两行。
                    .fixedSize()
                    .frame(minWidth: 40, alignment: .leading)
                if reminderChips.isEmpty {
                    Text(String(localized: "不提醒"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(reminderChips, id: \.self) { minutes in
                        HStack(spacing: 4) {
                            Text(ScheduleReminderPreset.title(for: minutes))
                            Button {
                                model.removeScheduleCategoryReminder(category, minutes: minutes)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 9))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tertiary)
                        }
                        .font(.system(size: 11))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.065)))
                    }
                }
                Menu {
                    ForEach(ScheduleReminderPreset.all.filter { !rule.reminders.contains($0.minutes) },
                            id: \.minutes) { preset in
                        Button(preset.title) {
                            model.addScheduleCategoryReminder(category, minutes: preset.minutes)
                        }
                    }
                    if !rule.reminders.isEmpty {
                        Divider()
                        Button(String(localized: "不提醒"), role: .destructive) {
                            model.clearScheduleCategoryReminders(category)
                        }
                    }
                } label: {
                    Image(systemName: "plus.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(rule.reminders.count >= 3)
                .help(rule.reminders.count >= 3
                      ? String(localized: "每个类别最多 3 个提醒")
                      : String(localized: "添加提醒"))
                Spacer(minLength: 0)
            }

            if calendarMissing {
                Label(String(format: String(localized: "系统日历中没有“%@”，写入会失败；请重新选择或刷新日历。"),
                             rule.calendar),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - AI

struct AISettingsPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            SettingsSection(String(localized: "API 密钥"),
                            footer: model.aiDisabled ? nil : String(localized: "仅保存在本机钥匙串。")) {
                SettingsRow(String(localized: "启用 AI 调用")) {
                    Toggle("", isOn: Binding(
                        get: { !model.aiDisabled },
                        set: { model.aiDisabled = !$0 }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                if !model.aiDisabled {
                    SettingsDivider()
                    SecureField("DeepSeek API 密钥", text: $model.deepSeekKeyDraft, prompt: Text("sk-…"))
                    SettingsDivider()
                    SettingsActionRow {
                        if model.hasDeepSeekKey {
                            Button("移除密钥", role: .destructive) {
                                model.removeDeepSeekKey()
                            }
                            .buttonStyle(.bordered)
                        }
                        Button("测试连接") {
                            model.testDeepSeekKey()
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.aiTesting)
                        if model.aiTesting {
                            ProgressView().controlSize(.small)
                        }
                        Spacer()
                        Button("保存") {
                            model.saveDeepSeekKey()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if !model.aiTestMessage.isEmpty {
                        SettingsDivider()
                        SettingsNoteRow(text: model.aiTestMessage)
                    }
                }
            }

            if !model.aiDisabled {
                SettingsSection(String(localized: "用量与余额"),
                                footer: String(localized: "用量按本机调用记录统计；余额来自 DeepSeek 官方接口。")) {
                    SettingsRow(String(localized: "今日用量")) {
                        usageValue
                    }
                    SettingsDivider()
                    SettingsRow(String(localized: "今日消耗")) {
                        costValue
                    }
                    SettingsDivider()
                    SettingsRow(String(localized: "账户余额")) {
                        balanceValue
                    }
                    if let balance = model.aiBalance, !balance.available {
                        SettingsDivider()
                        SettingsNoteRow(text: String(localized: "账户余额不足，AI 调用可能失败。"), tint: .orange)
                    }
                    SettingsDivider()
                    SettingsActionRow {
                        if let at = model.aiStatsRefreshedAt {
                            Text(String(format: String(localized: "更新于 %@"),
                                        at.formatted(date: .omitted, time: .shortened)))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button("刷新") {
                            model.refreshAIStats()
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.aiStatsLoading)
                        Button("充值…") {
                            model.openDeepSeekTopUp()
                        }
                        .buttonStyle(.bordered)
                    }
                    if !model.aiStatsError.isEmpty {
                        SettingsDivider()
                        SettingsNoteRow(text: model.aiStatsError, tint: .orange)
                    }
                }

                SettingsSection(String(localized: "限额"),
                                footer: String(localized: "到达每日消耗上限后，日程建议不再自动更新；运行需要 AI 的自动化或手动刷新日程建议时会先确认。")) {
                    SettingsRow(String(localized: "设置每日限额")) {
                        Toggle("", isOn: $model.aiDailyLimitEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    if model.aiDailyLimitEnabled {
                        SettingsDivider()
                        SettingsRow(String(localized: "每日消耗上限"),
                                    subtitle: String(format: String(localized: "今日已消耗 %@；每天 0 点重置。"),
                                                     AIUsageFormat.cost(model.aiUsage.costCNY))) {
                            HStack(spacing: 4) {
                                Text("¥")
                                    .foregroundStyle(.secondary)
                                TextField("1.00", value: $model.aiDailyCostLimit,
                                          format: .number.precision(.fractionLength(2)))
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 96)
                                    .accessibilityLabel(String(localized: "每日消耗上限"))
                            }
                        }
                    }
                    SettingsDivider()
                    SettingsRow(String(localized: "降低 AI 调用次数"),
                                subtitle: String(localized: "开启后，日程建议每 3 小时最多更新一次（仅联网且唤醒时）；聊天日程提取的“AI分析”不可勾选。")) {
                        Toggle("", isOn: $model.aiReducedFrequency)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
            }
        }
        .task(id: model.aiDisabled) {
            if !model.aiDisabled { model.refreshAIStats() }
        }
    }

    @ViewBuilder
    private var usageValue: some View {
        if model.aiUsage.isEmpty {
            Text("—")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        } else {
            Text("\(model.aiUsage.totalText) tokens")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
        }
    }

    @ViewBuilder
    private var costValue: some View {
        if model.aiUsage.isEmpty {
            Text("—")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        } else {
            Text(model.aiUsage.costText)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .help(String(localized: "按 DeepSeek 官方 token 单价与高峰/空闲时段估算"))
        }
    }

    @ViewBuilder
    private var balanceValue: some View {
        if model.aiStatsLoading {
            ProgressView().controlSize(.small)
        } else if let primary = model.aiBalance?.primary {
            Text(primary.totalText)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
        } else {
            Text(model.hasDeepSeekKey ? "—" : String(localized: "未配置 key"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 权限

struct PermissionsSettingsPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            SettingsSection(String(localized: "系统通知"),
                            footer: String(localized: "用于自动化运行状态、完成提醒和错误通知。")) {
                SettingsRow(String(localized: "通知权限")) {
                    HStack(spacing: 8) {
                        PermissionStatus(allowed: model.notificationsAuthorized)
                        Button("请求") {
                            model.requestNotificationPermission()
                        }
                        .buttonStyle(.bordered)
                        Button("打开设置…") {
                            model.openNotificationSettings()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            SettingsSection(String(localized: "辅助功能"),
                            footer: String(localized: "用于点击和滚动微信、QQ、企业微信；未授权时聊天提取无法运行。")) {
                SettingsRow(String(localized: "聊天提取")) {
                    HStack(spacing: 8) {
                        PermissionStatus(allowed: model.accessibilityTrusted)
                        Button("请求") {
                            AccessibilityPermission.request()
                        }
                        .buttonStyle(.bordered)
                        Button("打开设置…") {
                            AccessibilityPermission.openSettings()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .onAppear { model.refreshAccessibilityStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccessibilityStatus()
        }
    }
}

// MARK: - 高级

struct AdvancedSettingsPane: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingChatLogCleanupWarning = false

    var body: some View {
        Group {
            SettingsSection(String(localized: "缓存"),
                            footer: String(localized: "不会删除报告、账号、密码或设置。")) {
                SettingsRow(String(localized: "清理缓存"),
                            subtitle: String(localized: "清理日志、临时截图和网络缓存。")) {
                    Button("清理…") {
                        model.clearCaches()
                    }
                    .buttonStyle(.bordered)
                }
                if !model.cacheMessage.isEmpty {
                    SettingsDivider()
                    SettingsNoteRow(text: model.cacheMessage)
                }
            }

            SettingsSection(String(localized: "聊天记录"),
                            footer: String(localized: "清理后无法单独运行“整理写入的记录”，需要重新提取聊天记录后才能整理写入。已写入日历的日程不受影响。")) {
                SettingsRow(String(localized: "清理聊天记录文件"),
                            subtitle: String(localized: "清理上次提取保存的全部聊天记录文件（含记录文本、截图和导出报告）。")) {
                    Button("清理…") {
                        showingChatLogCleanupWarning = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.scheduleRunning)
                }
                if model.scheduleRunning {
                    SettingsDivider()
                    SettingsNoteRow(text: String(localized: "聊天日程提取正在运行，暂时无法清理。"), tint: .orange)
                }
                if !model.chatLogCleanupMessage.isEmpty {
                    SettingsDivider()
                    SettingsNoteRow(text: model.chatLogCleanupMessage)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alert(String(localized: "清理聊天记录文件？"), isPresented: $showingChatLogCleanupWarning) {
            Button("取消", role: .cancel) { }
            Button("清理聊天记录文件", role: .destructive) {
                model.clearScheduleChatLogFiles()
            }
        } message: {
            Text("将删除上次提取保存的全部聊天记录文件（含记录文本、截图和导出报告）。清理后无法单独运行“整理写入的记录”，需要重新提取聊天记录；此操作无法撤销。")
        }
    }
}
