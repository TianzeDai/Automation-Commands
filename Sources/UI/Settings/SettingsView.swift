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

struct SettingsPaneHeightKey: PreferenceKey {
    static var defaultValue: [SettingsTab: CGFloat] = [:]

    static func reduce(value: inout [SettingsTab: CGFloat],
                       nextValue: () -> [SettingsTab: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

struct SettingsView: View {
    @State private var selectedTab: SettingsTab = .general
    @State private var paneHeights: [SettingsTab: CGFloat] = [:]

    private let windowWidth: CGFloat = 760
    private let maximumHeight: CGFloat = 620
    private let minimumHeight: CGFloat = 160
    private let heightBuffer: CGFloat = 8

    var body: some View {
        TabView(selection: $selectedTab) {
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
        .frame(width: windowWidth, height: windowHeight)
        .background(Color.settingsBackground)
        .animation(.easeInOut(duration: 0.18), value: windowHeight)
    }

    private var windowHeight: CGFloat {
        let measured = paneHeights[selectedTab] ?? fallbackHeight
        return min(max(measured + heightBuffer, minimumHeight), maximumHeight)
    }

    private var fallbackHeight: CGFloat {
        switch selectedTab {
        case .general: return 300
        case .automation: return maximumHeight
        case .ai: return 470
        case .permissions: return 280
        case .advanced: return 180
        }
    }

    private func pane<Content: View>(_ tab: SettingsTab,
                                     title: String,
                                     icon: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 26)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: SettingsPaneHeightKey.self,
                            value: [tab: proxy.size.height]
                        )
                    }
                )
        }
        .onPreferenceChange(SettingsPaneHeightKey.self) { heights in
            paneHeights.merge(heights) { _, new in new }
        }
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
        VStack(alignment: .leading, spacing: 7) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 2)
            }
            VStack(spacing: 0) {
                content
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.settingsCard)
            )
            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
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
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 42)
    }
}

/// 输入框类设置项：标题在上、控件占满整张卡片宽度，
/// 避免被挤成右侧一条窄框。
struct SettingsFieldRow<Content: View>: View {
    let title: String
    let subtitle: String?
    let content: Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 13))
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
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
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.065))
            .frame(height: 0.5)
            .padding(.leading, 14)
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
        VStack(alignment: .leading, spacing: 20) {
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
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 自动化项目

struct AutomationSettingsPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(model.installedBuiltinOrder, id: \.self) { id in
                section(for: id)
            }
            Text(String(localized: "登录会话只保存在本机；账号和密码只在登录窗口中输入。"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                SettingsFieldRow(String(localized: "讨论区显示名"),
                                 subtitle: String(localized: "用于判断你是否已经回复过某个主题。只保存在本机；留空则只按本机记录去重。")) {
                    TextField("你的名字", text: $model.discussionDisplayName)
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private var schedulePanes: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsSection(String(localized: "聊天日程提取"),
                            footer: String(localized: "企业微信只读取“消息”会话。")) {
                SettingsFieldRow(String(localized: "不读取的群聊关键词"),
                                 subtitle: String(localized: "用逗号分隔。")) {
                    TextField("年级交流群", text: $model.chatFilterKeywords)
                        .textFieldStyle(.roundedBorder)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                Text(String(localized: "日程类别"))
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 2)
                VStack(spacing: 0) {
                    ForEach(Array(ScheduleCategoryRule.categoryOrder.enumerated()), id: \.element) { index, category in
                        ScheduleCategorySettingsRow(category: category)
                        if index < ScheduleCategoryRule.categoryOrder.count - 1 {
                            SettingsDivider()
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.settingsCard)
                )
                Text(String(localized: "每个类别最多 3 个提醒。修改会立即保存，并用于下一次日程提取。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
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
            SettingsFieldRow(String(localized: "课表页面网址")) {
                TextField("https://…", text: $model.courseImportURL)
                    .textFieldStyle(.roundedBorder)
            }
            SettingsDivider()
            SettingsFieldRow(String(localized: "考试页面网址"),
                             subtitle: String(localized: "AI 识别开启时，勾选“录入考试”会读取这个页面；留空则和课表页共用。")) {
                TextField("https://…", text: $model.courseImportExamURL)
                    .textFieldStyle(.roundedBorder)
            }
            SettingsDivider()
            SettingsRow(String(localized: "AI 识别网页"),
                        subtitle: String(localized: "用隐藏浏览器读取页面，再由 AI 提取任意格式的课表；关闭则走教务系统接口。")) {
                Toggle("", isOn: $model.courseImportUseAI)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingsDivider()
            SettingsFieldRow(String(localized: "开学第一周周一"),
                             subtitle: String(localized: "可选，格式 2026-08-31。网页没有写周次起点时使用。")) {
                TextField("2026-08-31", text: $model.courseImportWeekStart)
                    .textFieldStyle(.roundedBorder)
            }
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: ScheduleCategoryRule.symbol(for: category))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                Text(LocalizedStringKey(category))
                    .font(.system(size: 13, weight: .medium))
                Spacer(minLength: 8)
                Menu {
                    ForEach(model.scheduleCalendarOptions(for: rule), id: \.self) { name in
                        Button {
                            model.setScheduleCategoryCalendar(category, calendar: name)
                        } label: {
                            Text(LocalizedStringKey(name))
                        }
                    }
                } label: {
                    (Text(LocalizedStringKey(rule.calendar))
                     + Text(" ")
                     + Text(Image(systemName: "chevron.up.chevron.down"))
                        .font(.system(size: 9, weight: .semibold)))
                        .font(.system(size: 13))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            HStack(spacing: 6) {
                Text(String(localized: "提醒"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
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
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

// MARK: - AI

struct AISettingsPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsSection(String(localized: "API 密钥"),
                            footer: String(localized: "仅保存在本机钥匙串。")) {
                SettingsFieldRow(String(localized: "DeepSeek API 密钥")) {
                    SecureField(model.hasDeepSeekKey
                                ? String(localized: "已保存，输入可替换")
                                : "sk-…",
                                text: $model.deepSeekKeyDraft)
                        .textFieldStyle(.roundedBorder)
                }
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { model.refreshAIStats() }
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
        VStack(alignment: .leading, spacing: 20) {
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { model.refreshAccessibilityStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccessibilityStatus()
        }
    }
}

// MARK: - 高级

struct AdvancedSettingsPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
