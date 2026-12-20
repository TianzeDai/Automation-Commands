// 自动化指令 · AppModel

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Network
import Security
import SwiftUI
import UserNotifications
import WidgetKit

@MainActor
final class AppModel: ObservableObject {
    /// 唯一实例：SwiftUI 主窗口、菜单栏和 Siri App Intents 共用同一份运行状态。
    static let shared = AppModel()

    static let scheduleCategoryConfigURL = URL(
        fileURLWithPath: AppPaths.dataDirectory + "/schedule_category_settings.json")

    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var dailyTimer: Timer?
    private var dailyInquiryKey: String?
    private var dailyInquiryWorkItem: DispatchWorkItem?
    private var dockTimer: Timer?
    private var dailyActivity: NSObjectProtocol?
    private var statusTask: URLSessionDataTask?
    private var isFetching = false
    private var lastStatusKey = ""
    private var lastIncompleteKey = ""
    private var lastLoginKey = ""
    private var engineWasRunning = false
    private var courseWindowStatePath: String?
    let scheduleProcessBox = AutomationProcessBox()
    let courseImportProcessBox = AutomationProcessBox()
    private var noteCleanupProcess: Process?
    private var notesCleanupRunning = false

    @Published var selection: Page? = .site(.mooc) {
        didSet {
            guard selection != oldValue else { return }
            if selection == .scheduleReport { scheduleReportCategory = "overview" }
            handleSelectionChange(selection)
        }
    }
    @Published var selectedPlatform: Site = .mooc
    @Published var moocVideo: Bool = true { didSet { save(moocVideo, "native_moocVideo") } }
    @Published var moocDoc: Bool = true { didSet { save(moocDoc, "native_moocDoc") } }
    @Published var yktVideo: Bool = true { didSet { save(yktVideo, "native_yktVideo") } }
    @Published var moocSpeed: Double = 1.5 { didSet { save(moocSpeed, "native_moocSpeed") } }
    @Published var yktSpeed: Double = 1 { didSet { save(yktSpeed, "native_yktSpeed") } }
    @Published var moocUseSafari = true { didSet { save(moocUseSafari, "native_moocUseSafari") } }
    @Published var yktUseSafari = true { didSet { save(yktUseSafari, "native_yktUseSafari") } }
    @Published var moocDiscover = false
    @Published var yktDiscover = false
    @Published var hiddenMoocVideo = false
    @Published var hiddenMoocDoc = false
    @Published var hiddenYktVideo = false
    @Published var hiddenMoocUseSafari = true
    @Published var hiddenYktUseSafari = true
    @Published var discoveryMessage = ""
    @Published var discoveryRunning = false
    @Published var discoverySite: Site = .mooc
    @Published var directMode = false
    /// 应用内浏览器执行 AI 讨论（不打开 Safari）
    @Published var discussionMode = false
    private var discussionRunner: DiscussionInAppRunner?
    private var directRunner: DirectWebRunner?
    @Published var discoveredMoocCourses: [Course] = []
    @Published var discoveredYktCourses: [Course] = []
    private var discoveryRunner: CourseDiscovery?
    @Published var selectedCourseURLs: [String: String] = [:] { didSet { defaults.set(selectedCourseURLs, forKey: "native_courseURLs") } }
    @Published var customCourses: [Course] = [] { didSet { saveCourses() } }
    @Published var status: EngineStatus?
    @Published var events: [StatusEvent] = []
    @Published var showCustomCourse = false
    @Published var deepSeekKeyDraft = ""
    @Published var hasDeepSeekKey = false
    @Published var aiTestMessage = ""
    @Published var aiTesting = false
    @Published var aiUsage = AIUsageSummary.empty
    @Published var aiBalance: AIBalanceSnapshot?
    @Published var aiStatsLoading = false
    @Published var aiStatsError = ""
    @Published var aiStatsRefreshedAt: Date?
    /// AI 设置最上方「API 密钥」分区的第一项「启用 AI 调用」。
    /// 关闭后彻底不再请求 DeepSeek，AI 设置页也只保留这个开关。
    @Published var aiDisabled = false {
        didSet {
            save(aiDisabled, "native_aiDisabled")
            if aiDisabled, scheduleAIAnalysis { scheduleAIAnalysis = false }
            if aiDisabled, courseImportUseAI { courseImportUseAI = false }
            syncWidgetAIControl()
        }
    }
    /// 「限额」里的「设置每日限额」开关；关闭时不设限。
    @Published var aiDailyLimitEnabled = false {
        didSet {
            save(aiDailyLimitEnabled, "native_aiDailyLimitEnabled")
            syncWidgetAIControl()
        }
    }
    /// 每日消耗上限（人民币，按本机用量台账估算）。只有打开
    /// `aiDailyLimitEnabled` 后才参与判断；0 也是一个真实的上限。
    @Published var aiDailyCostLimit = 1.0 {
        didSet {
            if aiDailyCostLimit < 0 { aiDailyCostLimit = 0; return }
            save(aiDailyCostLimit, "native_aiDailyCostLimit")
            syncWidgetAIControl()
        }
    }
    /// 「降低 AI 调用次数」：日程建议每 3 小时最多更新一次，
    /// 聊天日程提取的「AI分析」卡片不可勾选。
    @Published var aiReducedFrequency = false {
        didSet {
            save(aiReducedFrequency, "native_aiReducedFrequency")
            if aiReducedFrequency, scheduleAIAnalysis { scheduleAIAnalysis = false }
            syncWidgetAIControl()
        }
    }
    @Published var cacheMessage = ""
    @Published var chatLogCleanupMessage = ""
    /// 是否还有上次提取留下的聊天文本；没有时不能单独运行「整理写入的记录」。
    @Published private(set) var scheduleChatLogsAvailable = false
    @Published var runningCourseName: String?
    @Published var reportText = ""
    @Published var reportSelectedCourse = ""
    @Published var scheduleReport: ScheduleReport?
    /// 直接从系统日历读到的日程快照（今天到未来 60 天，必要时更长）。
    /// 看板「概述」以这份数据为准，报告只用来兜底和补极远的条目。
    @Published var liveScheduleEntries: [ScheduleEntry] = []
    @Published private(set) var liveScheduleUpdatedAt: Date?
    @Published var liveScheduleError: String?
    private var liveScheduleLoading = false
    private var liveScheduleWindowEnd: Date?
    private var scheduleLiveTimer: Timer?
    private var scheduleActivationObserver: NSObjectProtocol?
    private var lastScheduleReportData: Data?
    @Published var upcomingExams: [UpcomingExam] = []
    @Published var upcomingExamsLoading = false
    @Published var upcomingExamsError: String?
    @Published var adviceContent: AIAdviceContent?
    @Published var adviceLoading = false
    @Published var adviceError: String?
    /// 自动分析失败后，避免看板每分钟刷新时反复请求同一批日程。
    private var adviceFailedSignature: String?
    private var adviceFailedAt: Date?
    /// 没有配置 key 时避免反复自动尝试；钥匙串弹出授权框由后台读取控制。
    private var adviceKeyRetryAfter: Date?
    private var adviceNetworkMonitor: NWPathMonitor?
    private var adviceNetworkWasSatisfied: Bool?
    private var adviceWakeObservers: [NSObjectProtocol] = []
    /// 每个进程最多自动弹一次钥匙串授权框；之后只读内存缓存/静默读取。
    private var didPromptForKeychainForAdvice = false
    /// 已经写给桌面小组件的日程上下文指纹，避免每分钟重复写同一份快照。
    private var widgetAdviceInputSignature: String?
    /// 本次运行是否已经尝试把 API key 交给小组件，避免反复弹钥匙串授权。
    private var widgetKeyHandoffAttempted = false
    /// 等待一次建议生成的调用方（Siri 工具需要在本次 `perform` 里拿到结果）。
    private var adviceCompletionWaiters: [(AIAdviceContent?, String?) -> Void] = []
    /// 等待日历快照刷新完成的调用方；同一时间只读一次日历。
    private var liveScheduleWaiters: [CheckedContinuation<Void, Never>] = []
    /// 下一个截止时刻的精确检查定时器，以及当前已排期的通知签名。
    private var deadlineCheckTimer: Timer?
    private var deadlineNotificationSignature: String?
    private var deadlineNotificationGeneration = 0
    @Published var scheduleRunning = false
    @Published var scheduleCancelled = false
    @Published var notificationsAuthorized: Bool?
    @Published var accessibilityTrusted = AccessibilityPermission.trusted
    @Published var schedulePhase: SchedulePhase = .idle
    @Published var scheduleStageIndex = 0
    @Published var scheduleStageStartedAt: Date?
    @Published var progressClock = Date()
    @Published var progressFinishing = false
    private var progressFinishStartValue: Double = 0
    private var progressFinishStartedAt: Date?
    @Published var courseImportRunning = false
    @Published var courseImportPhase = "fetch"
    @Published var courseImportStageStartedAt: Date?
    @Published var courseImportMessage = ""
    @Published var aiLookupItemID: String?
    @Published var aiLookupMessage = ""
    /// 只在出错或不能开始时给看板顶部的提示；成功结果直接体现在卡片里。
    @Published var aiLookupNotice = ""
    @Published var examAILookupMessages: [String: String] = [:]
    /// 课表页面网址由用户填写；代码里不预置任何学校的地址。
    @Published var courseImportURL = "" {
        didSet { defaults.set(courseImportURL, forKey: "native_courseImportURL") }
    }
    @Published var courseImportLoggedIn = false
    private var courseImportCookieHeader = ""
    @Published var courseImportScheduleEnabled = true { didSet { save(courseImportScheduleEnabled, "native_courseImportScheduleEnabled") } }
    @Published var courseImportExamEnabled = true { didSet { save(courseImportExamEnabled, "native_courseImportExamEnabled") } }
    @Published var courseImportScope: CourseImportScope = .threeWeeks {
        didSet { defaults.set(courseImportScope.rawValue, forKey: "native_courseImportScope") }
    }
    @Published var courseImportAutoEnabled = false { didSet { save(courseImportAutoEnabled, "native_courseImportAutoEnabled") } }
    @Published var courseImportWeekday = 2 { didSet { defaults.set(courseImportWeekday, forKey: "native_courseImportWeekday") } }
    @Published var courseImportTime: Date = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date()) ?? Date() {
        didSet { defaults.set(courseImportTime.timeIntervalSince1970, forKey: "native_courseImportTime") }
    }
    /// 用隐藏浏览器读取任意课表网页，再交给 DeepSeek 提取；关闭时走教务系统接口。
    @Published var courseImportUseAI = true {
        didSet { save(courseImportUseAI, "native_courseImportUseAI") }
    }
    /// 可选：第一周周一的日期（yyyy-MM-dd）。网页没有写周次起点时使用。
    @Published var courseImportWeekStart = "" {
        didSet { defaults.set(courseImportWeekStart, forKey: "native_courseImportWeekStart") }
    }
    /// 勾选“录入考试”时读取的考试页；留空则和课表页共用。
    @Published var courseImportExamURL = "" {
        didSet { defaults.set(courseImportExamURL, forKey: "native_courseImportExamURL") }
    }
    @Published var courseImportTaskOrder: [String] = ["schedule", "exam", "auto", "time"] {
        didSet { defaults.set(courseImportTaskOrder, forKey: "native_courseImportTaskOrder") }
    }
    // 开始运行时冻结的课程录入选项。监视器始终显示本次运行真正使用的选项，
    // 运行中再改卡片不会让长条文案与实际执行内容不一致。
    @Published private(set) var courseImportRunScope: CourseImportScope?
    @Published private(set) var courseImportRunScheduleEnabled = true
    @Published private(set) var courseImportRunExamEnabled = true
    @Published private(set) var courseImportRunUseAI = true
    private var courseImportCancelled = false
    private var coursePageReader: CoursePageReader?
    private var courseImportTimer: Timer?
    private var courseImportProgressTimer: Timer?
    private var aiLookupProcess: Process?
    private var courseImportLastWeek = ""
    @Published var scheduleLiveApp = ""
    @Published var scheduleLiveChat = ""
    @Published var scheduleLiveState = ""
    @Published var scheduleLiveRemaining = 0
    @Published var scheduleLiveMessage = ""
    private let chatLoginTimeout = 120
    /// 无人值守运行前用户正在用的 App；只有登录窗口真正抢过前台时，
    /// 停止/结束时才把它还回去；后台点击和滚动不会改变前台。
    private var scheduleResumeApplication: NSRunningApplication?
    private var scheduleProgressTimer: Timer?
    private var dailyRunKeyInProgress: String?
    private var delayedScheduleWorkItem: DispatchWorkItem?
    private var scheduleDelayTimer: Timer?
    @Published var scheduleDelayedRunDate: Date?
    @Published var scheduleDelayRemainingMinutes = 0
    @Published var scheduleMessage = "" {
        didSet {
            let text = scheduleMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            // No page banner anywhere: route the message to Notification Center.
            // 消息正文本身已经是本地化后的语言，所以这里要拿同一语言的词去匹配。
            let eventWord = String(localized: "日程")
            let calendarWord = String(localized: "日历")
            let lowered = text.lowercased()
            let title = (lowered.contains(eventWord.lowercased())
                         || lowered.contains(calendarWord.lowercased()))
                ? eventWord
                : String(localized: "聊天日程提取")
            AutomationNotifier.shared.showNotice(title: title, body: text)
            scheduleMessage = ""
        }
    }
    @Published var scheduleExtractChats = true {
        didSet {
            if scheduleExtractChats && !scheduleOrganizeRecords {
                scheduleOrganizeRecords = true
            }
            // 「无人值守」依附于「提取聊天记录」：母卡取消勾选时子卡必须回到未勾选。
            if !scheduleExtractChats {
                scheduleUnattended = false
                // 聊天记录文件被清理后，没有可单独整理的原文，不能保留悬空的勾选。
                if !scheduleChatLogsAvailable && scheduleOrganizeRecords {
                    scheduleOrganizeRecords = false
                }
            }
        }
    }
    /// 聊天窗口在后台提取：截图、点击、滚动都不激活聊天 App，也不改变前台窗口。
    /// 只有勾选「提取聊天记录」时才允许勾选。
    @Published var scheduleUnattended = false {
        didSet {
            if scheduleUnattended && !scheduleExtractChats {
                scheduleUnattended = false
                return
            }
            save(scheduleUnattended, "native_scheduleUnattended")
        }
    }
    @Published var extractWechat = true { didSet { save(extractWechat, "native_extractWechat") } }
    @Published var extractQQ = true { didSet { save(extractQQ, "native_extractQQ") } }
    @Published var extractWecom = true { didSet { save(extractWecom, "native_extractWecom") } }
    @Published var scheduleOrganizeRecords = true {
        didSet {
            if scheduleExtractChats && !scheduleOrganizeRecords {
                scheduleOrganizeRecords = true
            } else if !scheduleExtractChats && !scheduleChatLogsAvailable && scheduleOrganizeRecords {
                scheduleOrganizeRecords = false
            }
        }
    }
    /// 内置自动化的顺序，由 `sidebarOrder` 同步而来；也是「可添加」货架和
    /// 未安装内置自动化的回退顺序。菜单、监视器、设置页和自动化中心不应
    /// 直接用它拼接已安装列表。
    @Published var automationOrder: [String] = ["mooc", "yuketang", "schedule", "courseImport"] {
        didSet { defaults.set(automationOrder, forKey: "native_automationOrder") }
    }
    /// 用户拖动后的唯一顺序来源：内置自动化（`builtin:<id>`）和外部自动化包
    /// （`package:<id>`）混排。启动时会补全缺失条目并同步 `automationOrder`；
    /// 侧栏、菜单、监视器、设置页和自动化中心「已安装」都从这里派生。
    @Published var sidebarOrder: [String] = [] {
        didSet { defaults.set(sidebarOrder, forKey: "native_sidebarOrder") }
    }
    @Published var enabledAutomations: Set<String> = ["mooc", "yuketang", "schedule", "courseImport"] {
        didSet { defaults.set(Array(enabledAutomations).sorted(), forKey: "native_enabledAutomations") }
    }
    /// 已安装的自动化。未安装的不会出现在侧栏 / 菜单 / 监视器里，脚本文件也会被搬到
    /// ~/Documents/auto-command/Uninstalled 下（重新添加时搬回来）。
    @Published var installedAutomations: Set<String> = AppModel.defaultInstalledAutomations {
        didSet { defaults.set(Array(installedAutomations).sorted(), forKey: "native_installedAutomations") }
    }
    /// 设备文件夹里已经添加进来的外部自动化（~/Documents/auto-command/Automations）。
    @Published var installedPackages: [AutomationPackage] = []
    /// 设备文件夹里还没添加、以及被卸载到 Uninstalled 的外部自动化。
    @Published var availablePackages: [AutomationPackage] = []
    /// 安装 / 卸载的进行中状态与错误提示。
    @Published var automationBusyIDs: Set<String> = []
    @Published var automationInstallMessage = ""
    /// 额外加入的自动化搜索文件夹（App 自带的 Automations 目录始终参与搜索）。
    @Published var automationFolderPaths: [String] = [] {
        didSet { defaults.set(automationFolderPaths, forKey: "native_automationFolders") }
    }
    /// 自动化中心的搜索框内容。
    @Published var automationSearchText = ""
    @Published var scheduleDailyEnabled: Bool = false { didSet { save(scheduleDailyEnabled, "native_scheduleDailyEnabled") } }
    /// 「AI分析」：把本次提取到的全部聊天记录直接交给 AI 提取日程，
    /// 不再由本机规则补充、推断或改写日程。关闭时保持原来的规则辅助流程。
    @Published var scheduleAIAnalysis = false {
        didSet { save(scheduleAIAnalysis, "native_scheduleAIAnalysis") }
    }
    @Published var chatFilterKeywords: String = "" { didSet { save(chatFilterKeywords, "native_chatFilterKeywords") } }
    @Published var scheduleDailyTime: Date = Date() { didSet { defaults.set(scheduleDailyTime.timeIntervalSince1970, forKey: "native_scheduleDailyTime") } }
    @Published var scheduleDraftDates: [String: Date] = [:]
    @Published var scheduleDraftEndDates: [String: Date] = [:]
    @Published var scheduleDraftCategories: [String: String] = [:]
    @Published var scheduleDraftLocations: [String: String] = [:]
    @Published var scheduleCategoryRules: [ScheduleCategoryRule] = ScheduleCategoryRule.defaults
    @Published var scheduleCalendarTitles: [String] = []
    @Published var scheduleCalendarLoading = false
    @Published var scheduleCalendarAccessMessage = ""
    @Published var scheduleReportCategory = "overview" {
        didSet {
            if scheduleReportCategory == "overview" { refreshAIAdviceIfNeeded() }
        }
    }
    /// 用户在「完结标记」中勾选的 DDL，按 EventKit UID（无 UID 时退回条目 id）保存。
    @Published var completedScheduleKeys: Set<String> = [] {
        didSet { defaults.set(Array(completedScheduleKeys).sorted(), forKey: "native_completedScheduleKeys") }
    }
    /// 「逾期处理」卡片里勾选、但尚未点工具栏完成键的条目。只在本次运行内暂存。
    @Published var pendingOverdueCompletionKeys: Set<String> = []
    /// 已提交给系统日历、正在等待标题写入结果的条目；处理期间先从卡片隐藏。
    private var submittingOverdueCompletionKeys: Set<String> = []
    /// 避免启动同步和用户操作重复写同一个日历事件标题。
    private var syncingDDLTitles: Set<String> = []
    @Published var cardColors: [String: String] = [:] {
        didSet { defaults.set(cardColors, forKey: "native_cardColors") }
    }
    @Published var cardIcons: [String: String] = [:] {
        didSet { defaults.set(cardIcons, forKey: "native_cardIcons") }
    }
    @Published var cardIconSearch = ""
    @Published var cardIconCategory: CardSymbolCategory = .communication
    @Published var cardEditorKey: String?
    @Published var editingSchedule: ScheduleEntry?
    @Published var scheduleEditTitle = ""
    @Published var scheduleEditStart = Date()
    @Published var scheduleEditEnd = Date()
    @Published var scheduleEditCategory = "个人"
    @Published var scheduleEditLocation = ""
    @Published var searchText = ""
    @Published var layoutMode: TaskLayout = .grid
    @Published var aiDiscussion = false
    /// 设置窗口当前显示的分区；「去配置」等入口会把它直接切到 AI 页。
    @Published var settingsTab: SettingsTab = .general
    @Published var discussionScope: DiscussionScope = .teacher {
        didSet { defaults.set(discussionScope.rawValue, forKey: "native_discussionScope") }
    }
    /// 讨论区里显示的用户名，只用于判断“我是否已经回复过”。默认留空，
    /// 由用户在自己的设置里填写，不预置任何人的真实姓名。
    @Published var discussionDisplayName: String = "" {
        didSet { defaults.set(discussionDisplayName, forKey: "native_discussionDisplayName") }
    }
    @Published var moocTaskOrder: [String] = ["course", "discover", "video", "doc", "speed", "browser", "ai"] {
        didSet { defaults.set(moocTaskOrder, forKey: "native_moocTaskOrder") }
    }
    @Published var yktTaskOrder: [String] = ["course", "discover", "video", "speed", "browser"] {
        didSet { defaults.set(yktTaskOrder, forKey: "native_yktTaskOrder") }
    }
    @Published var scheduleTaskOrder: [String] = ["extract", "unattended", "wechat", "qq", "wecom", "organize", "ai", "daily", "time"] {
        didSet { defaults.set(scheduleTaskOrder, forKey: "native_scheduleTaskOrder") }
    }
    // 开始运行时冻结的聊天日程选项，供监视器显示本次运行的实际范围。
    @Published private(set) var scheduleRunExtractChats = true
    @Published private(set) var scheduleRunOrganizeRecords = true
    @Published private(set) var scheduleRunUnattended = false
    @Published private(set) var scheduleRunApps: [String] = []
    @Published var alertMessage: String? {
        didSet {
            guard let text = alertMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return }
            // The app has no page alert dialogs; show it as a system notification.
            AutomationNotifier.shared.showNotice(title: String(localized: "自动化指令"), body: text)
            alertMessage = nil
        }
    }
    let customDraft = CustomCourseDraft()

    /// 「自动化中心」的默认安装集合：只预装聊天日程提取和课程录入；
    /// 中国大学MOOC、长江雨课堂要用户在「可添加」里自己安装。
    nonisolated static let defaultInstalledAutomations: Set<String> = ["schedule", "courseImport"]
    /// 旧版本的默认安装集合，只用来判断老用户有没有动过安装状态。
    nonisolated static let legacyDefaultInstalledAutomations: Set<String> = ["mooc", "schedule", "courseImport"]

    static let defaultMoocOrder = ["course", "discover", "video", "doc", "speed", "browser", "ai"]
    static let defaultYktOrder = ["course", "discover", "video", "speed", "browser"]

    private static func normalizeOrder(_ saved: [String]?, fallback: [String]) -> [String] {
        guard let saved else { return fallback }
        var result = saved.filter { fallback.contains($0) }
        for item in fallback where !result.contains(item) { result.append(item) }
        return result
    }

    // 课程列表只来自用户在「自动检索课程」里实时检索到的结果
    // （`native_moocDiscovered` / `native_yktDiscovered`）以及手动添加的课程。
    // 这里刻意不再保留任何内置课程清单。

    init() {
        CalendarService.shared.start()
        // 系统日历一变，看板就自己重读，不需要用户点刷新键。
        CalendarService.shared.onStoreChanged = { [weak self] in
            Task { @MainActor in self?.refreshScheduleBoardLive() }
        }
        AIWebLookupService.shared.start()
        loadScheduleCategoryRules()
        if let saved = defaults.stringArray(forKey: "native_completedScheduleKeys") {
            completedScheduleKeys = Set(saved)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.refreshScheduleCalendars()
        }
        if let v = defaults.object(forKey: "native_moocVideo") as? Bool { moocVideo = v }
        if let v = defaults.object(forKey: "native_moocDoc") as? Bool { moocDoc = v }
        if let v = defaults.object(forKey: "native_yktVideo") as? Bool { yktVideo = v }
        if let v = defaults.object(forKey: "native_moocUseSafari") as? Bool { moocUseSafari = v }
        if let raw = defaults.string(forKey: "native_discussionScope"),
           let scope = DiscussionScope(rawValue: raw) { discussionScope = scope }
        discussionDisplayName = defaults.string(forKey: "native_discussionDisplayName") ?? ""
        if let v = defaults.object(forKey: "native_yktUseSafari") as? Bool { yktUseSafari = v }
        if let v = defaults.object(forKey: "native_moocSpeed") as? Double { moocSpeed = v }
        if let v = defaults.object(forKey: "native_yktSpeed") as? Double {
            yktSpeed = [1.0, 1.25, 1.5, 2.0].contains(v) ? v : 1
        }
        if let d = defaults.dictionary(forKey: "native_courseURLs") as? [String: String] {
            selectedCourseURLs = d
        }
        // 旧版本在检索失败时会把内置课程清单写进偏好设置，界面上看起来像是
        // “已经检索过”。升级后一次性清掉这份种子数据，之后只认实时检索结果。
        if defaults.integer(forKey: "native_courseDiscoverySchema") < 2 {
            defaults.removeObject(forKey: "native_moocDiscovered")
            defaults.removeObject(forKey: "native_yktDiscovered")
            defaults.set(2, forKey: "native_courseDiscoverySchema")
        }
        if let data = defaults.data(forKey: "native_moocDiscovered"),
           let decoded = try? JSONDecoder().decode([Course].self, from: data) { discoveredMoocCourses = decoded }
        if let data = defaults.data(forKey: "native_yktDiscovered"),
           let decoded = try? JSONDecoder().decode([Course].self, from: data) { discoveredYktCourses = decoded }
        if discoveredMoocCourses.isEmpty && discoveredYktCourses.isEmpty {
            discoveryMessage = String(localized: "课程列表已改为实时检索，请先运行“自动检索课程”。")
        }
        if let data = defaults.data(forKey: "native_customCourses"),
           let decoded = try? JSONDecoder().decode([Course].self, from: data) {
            customCourses = decoded
        }
        hasDeepSeekKey = defaults.bool(forKey: "native_hasDeepSeekKey")
        aiUsage = AIUsageLedger.today()
        syncWidgetAIControl()
        aiDisabled = defaults.bool(forKey: "native_aiDisabled")
        aiDailyLimitEnabled = defaults.bool(forKey: "native_aiDailyLimitEnabled")
        aiDailyCostLimit = max(0, defaults.object(forKey: "native_aiDailyCostLimit") as? Double ?? 1.0)
        defaults.removeObject(forKey: "native_aiDailyTokenLimit")
        aiReducedFrequency = defaults.bool(forKey: "native_aiReducedFrequency")
        syncWidgetAIControl()
        scheduleDailyEnabled = defaults.bool(forKey: "native_scheduleDailyEnabled")
        automationOrder = Self.normalizeOrder(defaults.stringArray(forKey: "native_automationOrder"), fallback: ["mooc", "yuketang", "schedule", "courseImport"])
        sidebarOrder = defaults.stringArray(forKey: "native_sidebarOrder") ?? []
        if let savedEnabled = defaults.stringArray(forKey: "native_enabledAutomations") {
            enabledAutomations = Set(savedEnabled.filter { ["mooc", "yuketang", "schedule", "courseImport"].contains($0) })
        }
        if let savedFolders = defaults.stringArray(forKey: "native_automationFolders") {
            automationFolderPaths = savedFolders
        }
        if let savedInstalled = defaults.stringArray(forKey: "native_installedAutomations") {
            var installed = Set(savedInstalled.filter { ["mooc", "yuketang", "schedule", "courseImport"].contains($0) })
            // 慕课 / 雨课堂不再预装。只迁移从未动过安装状态的旧用户
            // （保存的集合还是旧默认值）；自己装过或删过的选择保持不变。
            if !defaults.bool(forKey: "native_automationDefaultsV2") {
                defaults.set(true, forKey: "native_automationDefaultsV2")
                if installed == Self.legacyDefaultInstalledAutomations {
                    installed = Self.defaultInstalledAutomations
                }
            }
            installedAutomations = installed
        } else {
            // 首次使用「自动化中心」：慕课和雨课堂都留作「可添加」，不预装。
            defaults.set(true, forKey: "native_automationDefaultsV2")
            installedAutomations = Self.defaultInstalledAutomations
        }
        if !defaults.bool(forKey: "native_courseImportSeeded") {
            enabledAutomations.insert("courseImport")
            defaults.set(true, forKey: "native_courseImportSeeded")
        }
        chatFilterKeywords = defaults.string(forKey: "native_chatFilterKeywords") ?? ""
        if let v = defaults.object(forKey: "native_extractWechat") as? Bool { extractWechat = v }
        if let v = defaults.object(forKey: "native_extractQQ") as? Bool { extractQQ = v }
        if let v = defaults.object(forKey: "native_extractWecom") as? Bool { extractWecom = v }
        if defaults.object(forKey: "native_scheduleUnattended") as? Bool == true { scheduleUnattended = true }
        if defaults.object(forKey: "native_scheduleAIAnalysis") as? Bool == true { scheduleAIAnalysis = true }
        if (aiDisabled || aiReducedFrequency) && scheduleAIAnalysis {
            scheduleAIAnalysis = false
        }
        if let t = defaults.object(forKey: "native_scheduleDailyTime") as? Double {
            scheduleDailyTime = Date(timeIntervalSince1970: t)
        }
        if let saved = defaults.dictionary(forKey: "native_cardColors") as? [String: String] {
            cardColors = saved
        }
        if let saved = defaults.dictionary(forKey: "native_cardIcons") as? [String: String] {
            cardIcons = saved
        }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            DispatchQueue.main.async {
                self.defaults.set(settings.authorizationStatus.rawValue, forKey: "native_notificationAuth")
                self.notificationsAuthorized = allowed
            }
        }
        moocTaskOrder = Self.normalizeOrder(defaults.stringArray(forKey: "native_moocTaskOrder"), fallback: Self.defaultMoocOrder)
        yktTaskOrder = Self.normalizeOrder(defaults.stringArray(forKey: "native_yktTaskOrder"), fallback: Self.defaultYktOrder)
        if !moocTaskOrder.contains("course") { moocTaskOrder.insert("course", at: 0) }
        if !yktTaskOrder.contains("course") { yktTaskOrder.insert("course", at: 0) }
        let savedScheduleOrder = defaults.stringArray(forKey: "native_scheduleTaskOrder")
        scheduleTaskOrder = Self.normalizeOrder(savedScheduleOrder, fallback: ["extract", "unattended", "wechat", "qq", "wecom", "organize", "ai", "daily", "time"])
        // 旧版本没有「无人值守」：首次升级时把它放在「提取聊天记录」后面，
        // 而不是排到整列末尾。只迁移一次，之后完全尊重用户的拖动顺序。
        if !defaults.bool(forKey: "native_scheduleUnattendedOrderMigrated") {
            if let extractIndex = scheduleTaskOrder.firstIndex(of: "extract") {
                scheduleTaskOrder.removeAll { $0 == "unattended" }
                scheduleTaskOrder.insert("unattended", at: min(extractIndex + 1, scheduleTaskOrder.count))
            }
            defaults.set(true, forKey: "native_scheduleUnattendedOrderMigrated")
        }
        // 「AI分析」原来在设置页，后来移到卡片列表：首次升级时放到
        // 「整理写入的记录」后面，之后完全尊重用户的拖动顺序。
        if !defaults.bool(forKey: "native_scheduleAIAnalysisOrderMigrated") {
            if let organizeIndex = scheduleTaskOrder.firstIndex(of: "organize") {
                scheduleTaskOrder.removeAll { $0 == "ai" }
                scheduleTaskOrder.insert("ai", at: min(organizeIndex + 1, scheduleTaskOrder.count))
            }
            defaults.set(true, forKey: "native_scheduleAIAnalysisOrderMigrated")
        }
        refreshScheduleChatLogAvailability()
        if let savedURL = defaults.string(forKey: "native_courseImportURL"), !savedURL.isEmpty { courseImportURL = savedURL }
        // 钥匙串在 ad-hoc 重签后可能弹授权框；放到后台读，避免卡住启动。
        // 旧版本留下的账号/密码只清理一次，不再每次启动都访问钥匙串。
        let needsLegacyKeychainCleanup = !defaults.bool(forKey: "native_legacyKeychainCleaned")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // 启动是后台行为：读不到就静默处理，不弹钥匙串授权框。
            let cookie = CourseImportSessionKeychain.readSilently() ?? ""
            if needsLegacyKeychainCleanup {
                PlatformCredentialKeychain.deleteSilently("mooc")
                PlatformCredentialKeychain.deleteSilently("yuketang")
                CourseImportKeychain.deleteSilently()
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if needsLegacyKeychainCleanup {
                    self.defaults.set(true, forKey: "native_legacyKeychainCleaned")
                    self.defaults.removeObject(forKey: "native_moocAccount")
                    self.defaults.removeObject(forKey: "native_yktAccount")
                    self.defaults.removeObject(forKey: "native_courseImportAccount")
                }
                self.courseImportCookieHeader = cookie
                self.courseImportLoggedIn = !cookie.isEmpty
            }
        }
        if defaults.object(forKey: "native_courseImportScheduleEnabled") != nil { courseImportScheduleEnabled = defaults.bool(forKey: "native_courseImportScheduleEnabled") }
        if defaults.object(forKey: "native_courseImportExamEnabled") != nil { courseImportExamEnabled = defaults.bool(forKey: "native_courseImportExamEnabled") }
        if let raw = defaults.string(forKey: "native_courseImportScope"), let scope = CourseImportScope(rawValue: raw) {
            courseImportScope = scope
        }
        courseImportAutoEnabled = defaults.bool(forKey: "native_courseImportAutoEnabled")
        if defaults.object(forKey: "native_courseImportWeekday") != nil { courseImportWeekday = defaults.integer(forKey: "native_courseImportWeekday") }
        if let t = defaults.object(forKey: "native_courseImportTime") as? Double { courseImportTime = Date(timeIntervalSince1970: t) }
        if defaults.object(forKey: "native_courseImportUseAI") != nil {
            courseImportUseAI = defaults.bool(forKey: "native_courseImportUseAI")
        }
        if aiDisabled && courseImportUseAI { courseImportUseAI = false }
        courseImportWeekStart = defaults.string(forKey: "native_courseImportWeekStart") ?? ""
        courseImportExamURL = defaults.string(forKey: "native_courseImportExamURL") ?? ""
        courseImportLastWeek = defaults.string(forKey: "native_courseImportLastWeek") ?? ""
        courseImportTaskOrder = Self.normalizeOrder(
            defaults.stringArray(forKey: "native_courseImportTaskOrder"),
            fallback: ["schedule", "exam", "auto", "time"])
        defaults.set(courseImportTaskOrder, forKey: "native_courseImportTaskOrder")
        loadAdviceCache()
        for site in Site.allCases {
            let valid = courses(for: site).contains { $0.url == selectedCourseURLs[site.rawValue] }
            if !valid, let first = courses(for: site).first {
                selectedCourseURLs[site.rawValue] = first.url
            }
        }
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let dockTimer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.scheduleRunning || self.courseImportRunning {
                    self.progressClock = Date()
                }
                DockProgressController.shared.update(self.currentTopBarProgress?.value)
            }
        }
        dockTimer.tolerance = 0.15
        RunLoop.main.add(dockTimer, forMode: .common)
        self.dockTimer = dockTimer
        startDailyTimer()
        startCourseImportTimer()
        startScheduleLiveRefresh()
        // 外部包要先读进内存，侧栏顺序和冷启动默认页才能包含它们。
        reloadAutomationPackages()
        // 冷启动默认进入侧栏里用户排序后的第一个自动化。
        if let first = sidebarAutomations.first, let page = page(for: first) {
            selection = page
        }
        normalizeSelection()
        syncAutomationFiles()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshStatus()
            self?.refreshSiriAutomationShortcuts()
            // 截止提醒需要在任何页面都保持最新，不能等用户打开日程看板。
            self?.refreshScheduleBoardLive()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            self?.handOffWidgetAPIKeyIfNeeded()
        }
    }

    /// 桌面小组件要在 App 退出后自己更新，必须有一份小组件可读的 key。
    /// 首次启用这段能力时，App 启动后主动做一次用户授权；授权一次后
    /// 就由 `widget_api_key.txt` 长期接手，不再需要打开 App。
    private func handOffWidgetAPIKeyIfNeeded() {
        guard hasDeepSeekKey,
              !widgetKeyHandoffAttempted,
              AIAdviceCache.loadWidgetKey() == nil else { return }
        widgetKeyHandoffAttempted = true
        DispatchQueue.global(qos: .utility).async {
            if KeychainStore.read() != nil {
                DispatchQueue.main.async {
                    WidgetCenter.shared.reloadTimelines(ofKind: AIAdviceCache.widgetKind)
                }
            }
        }
    }

    /// 让 App Shortcut 里「运行 <自动化>」的动态选项与当前安装状态同步。
    func refreshSiriAutomationShortcuts() {
        if #available(macOS 27.3, *) {
            SiriShortcutUpdater.refresh()
        }
    }

    deinit {
        timer?.invalidate()
        dockTimer?.invalidate()
        dailyTimer?.invalidate()
        scheduleProgressTimer?.invalidate()
        courseImportTimer?.invalidate()
        courseImportProgressTimer?.invalidate()
        scheduleLiveTimer?.invalidate()
        deadlineCheckTimer?.invalidate()
        if let scheduleActivationObserver {
            NotificationCenter.default.removeObserver(scheduleActivationObserver)
        }
        adviceNetworkMonitor?.cancel()
        for observer in adviceWakeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let dailyActivity { ProcessInfo.processInfo.endActivity(dailyActivity) }
    }

    /// 已安装的全部自动化（内置 + 外部包），严格按用户拖动后的侧栏顺序。
    /// 监控卡片、自动化中心「已安装」、设置页和菜单都必须从这里取顺序，
    /// 不能各自用 `automationOrder` + `installedPackages` 拼接，否则外部包
    /// 和内置自动化的相对顺序会跟用户拖动的不一致。
    var installedAutomationEntries: [SidebarAutomation] {
        let builtins = automationOrder
            .filter { installedAutomations.contains($0) }
            .map { SidebarAutomation(kind: .builtin($0)) }
        let packages = installedPackages.map { SidebarAutomation(kind: .package($0)) }
        let available = builtins + packages
        let byID = Dictionary(available.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered = sidebarOrder.compactMap { byID[$0] }
        for entry in available where !ordered.contains(where: { $0.id == entry.id }) {
            if case .builtin = entry.kind,
               let firstPackage = ordered.firstIndex(where: {
                   if case .package = $0.kind { return true }
                   return false
               }) {
                ordered.insert(entry, at: firstPackage)
            } else {
                ordered.append(entry)
            }
        }
        return ordered
    }

    /// 侧栏「所有自动化」：在完整顺序上只显示启用的内置自动化；外部包全部显示。
    var sidebarAutomations: [SidebarAutomation] {
        installedAutomationEntries.filter { entry in
            switch entry.kind {
            case .builtin(let id): return enabledAutomations.contains(id)
            case .package: return true
            }
        }
    }

    /// 侧栏「所有自动化」实际渲染的顶层项：中国大学 MOOC 与长江雨课堂
    /// 收进同一个可折叠的“课程平台”组，组的位置取两者在侧栏顺序中最早的一项。
    var sidebarTopLevelAutomations: [SidebarTopLevelAutomation] {
        let entries = sidebarAutomations
        let platformEntries = entries.filter {
            guard let id = $0.builtinID else { return false }
            return id == "mooc" || id == "yuketang"
        }
        guard !platformEntries.isEmpty else {
            return entries.map { .single($0) }
        }
        var result: [SidebarTopLevelAutomation] = []
        var insertedPlatformGroup = false
        for entry in entries {
            guard let id = entry.builtinID, id == "mooc" || id == "yuketang" else {
                result.append(.single(entry))
                continue
            }
            if !insertedPlatformGroup {
                result.append(.coursePlatforms(platformEntries))
                insertedPlatformGroup = true
            }
        }
        return result
    }

    /// 菜单和监视器使用的内置自动化顺序。直接继承侧栏顺序，保证三处一致。
    var visibleAutomationOrder: [String] {
        sidebarAutomations.compactMap { entry -> String? in
            guard case .builtin(let id) = entry.kind else { return nil }
            return id
        }
    }

    /// 设置页「自动化项目」使用的已安装内置顺序（包含已禁用项）。
    var installedBuiltinOrder: [String] {
        installedAutomationEntries.compactMap { entry -> String? in
            guard case .builtin(let id) = entry.kind else { return nil }
            return id
        }
    }

    /// 没安装的内置自动化（自动化中心「可添加」用）。
    var uninstalledBuiltinOrder: [String] {
        automationOrder.filter { !installedAutomations.contains($0) }
    }

    /// 把已安装条目的顺序固化成完整列表，并把内置相对顺序同步回
    /// `automationOrder`。启动、安装、卸载和拖动后都调用，避免某处只保存
    /// 了部分条目（例如旧的 sidebarOrder 缺少 MOOC）造成各页面顺序分叉。
    func normalizeAutomationOrder() {
        let complete = installedAutomationEntries.map(\.id)
        if sidebarOrder != complete {
            sidebarOrder = complete
        }
        let builtinIDs = installedAutomationEntries.compactMap { entry -> String? in
            guard case .builtin(let id) = entry.kind else { return nil }
            return id
        }
        let installed = Set(installedAutomations)
        var iterator = builtinIDs.makeIterator()
        automationOrder = automationOrder.map { id in
            installed.contains(id) ? (iterator.next() ?? id) : id
        }
    }

    /// 拖动排序后写回侧栏顺序；“课程平台”组作为整体移动，再展开回底层
    /// 的扁平 sidebarOrder，菜单、监视器和设置页继续共用这份顺序。
    func moveSidebarAutomations(fromOffsets source: IndexSet, toOffset destination: Int) {
        var items = sidebarTopLevelAutomations
        items.move(fromOffsets: source, toOffset: destination)
        sidebarOrder = items.flatMap(\.automations).map(\.id)
        normalizeAutomationOrder()
    }

    /// 侧栏条目对应的页面：内置自动化走 `page(for:)`，外部包走自己的说明页。
    func page(for entry: SidebarAutomation) -> Page? {
        switch entry.kind {
        case .builtin(let id): return page(for: id)
        case .package(let package): return .externalAutomation(package.id)
        }
    }

    func isInstalled(_ id: String) -> Bool { installedAutomations.contains(id) }

    /// 侧栏 / 菜单 / 监视器统一用这个图标：默认是自动化自己的符号，
    /// 用户在监视器卡片里改过之后，三处会一起变。
    func automationIcon(_ id: String) -> String {
        cardIcon(automationSymbol(id), key: "monitor.\(automationName(id))")
    }

    func automationSubtitle(_ id: String) -> String {
        switch id {
        case "mooc": return String(localized: "慕课视频、文档与讨论")
        case "yuketang": return String(localized: "雨课堂视频与文档")
        case "schedule": return String(localized: "从聊天记录里提取日程")
        case "courseImport": return String(localized: "把课表与考试写进日历")
        default: return ""
        }
    }

    // MARK: - 安装 / 卸载

    func installAutomation(_ id: String) {
        guard !automationBusyIDs.contains(id) else { return }
        automationBusyIDs.insert(id)
        automationInstallMessage = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let error = AutomationInstallStore.installBuiltin(id)
            DispatchQueue.main.async {
                self.automationBusyIDs.remove(id)
                if let error {
                    self.automationInstallMessage = error
                    return
                }
                self.installedAutomations.insert(id)
                self.enabledAutomations.insert(id)
                self.normalizeAutomationOrder()
                self.normalizeSelection()
                self.refreshSiriAutomationShortcuts()
            }
        }
    }

    func uninstallAutomation(_ id: String) {
        guard !automationBusyIDs.contains(id) else { return }
        if case .site(let site)? = selection, site.rawValue == id {
            stopEverything()
        } else if selection == .schedule && id == "schedule" {
            stopEverything()
        } else if selection == .courseImport && id == "courseImport" {
            stopEverything()
        }
        automationBusyIDs.insert(id)
        automationInstallMessage = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let error = AutomationInstallStore.uninstallBuiltin(id)
            DispatchQueue.main.async {
                self.automationBusyIDs.remove(id)
                if let error {
                    self.automationInstallMessage = error
                    return
                }
                self.installedAutomations.remove(id)
                self.enabledAutomations.remove(id)
                self.normalizeAutomationOrder()
                if self.page(for: id) == self.selection {
                    self.selection = .automationCenter
                }
                self.normalizeSelection()
                self.refreshSiriAutomationShortcuts()
            }
        }
    }

    func installPackage(_ package: AutomationPackage) {
        guard !automationBusyIDs.contains(package.id) else { return }
        automationBusyIDs.insert(package.id)
        automationInstallMessage = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let error = AutomationInstallStore.installPackage(package)
            DispatchQueue.main.async {
                self.automationBusyIDs.remove(package.id)
                if let error { self.automationInstallMessage = error }
                self.reloadAutomationPackages()
            }
        }
    }

    func uninstallPackage(_ package: AutomationPackage) {
        guard !automationBusyIDs.contains(package.id) else { return }
        if case .externalAutomation(let name)? = selection, name == package.id {
            self.selection = .automationCenter
        }
        automationBusyIDs.insert(package.id)
        automationInstallMessage = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let error = AutomationInstallStore.uninstallPackage(package)
            DispatchQueue.main.async {
                self.automationBusyIDs.remove(package.id)
                if let error { self.automationInstallMessage = error }
                self.reloadAutomationPackages()
                self.normalizeSelection()
            }
        }
    }

    func reloadAutomationPackages() {
        installedPackages = AutomationInstallStore.scanInstalledPackages()
        let installedIDs = Set(installedPackages.map(\.id))
        availablePackages = AutomationInstallStore
            .scanAvailablePackages(in: automationSearchFolders)
            .filter { !installedIDs.contains($0.id) }
        normalizeAutomationOrder()
    }

    /// 所有参与搜索的文件夹：App 自带目录 + 用户额外添加的目录。
    var automationSearchFolders: [URL] {
        automationFolderPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    var builtinAutomationFolder: String {
        AutomationInstallStore.automationsDirectory.path
    }

    /// 系统原生的文件夹选择面板，用来扩大自动化的搜索范围。
    func addAutomationFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "添加")
        panel.message = String(localized: "选择包含自动化项目的文件夹")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = url.standardizedFileURL.path
            guard path != builtinAutomationFolder,
                  !automationFolderPaths.contains(path) else { continue }
            automationFolderPaths.append(path)
        }
        reloadAutomationPackages()
    }

    func removeAutomationFolder(_ path: String) {
        automationFolderPaths.removeAll { $0 == path }
        reloadAutomationPackages()
    }

    /// 启动时把 App 包里的脚本和「已安装」状态对齐（例如上一次卸载过雨课堂）。
    func syncAutomationFiles() {
        let installed = installedAutomations
        DispatchQueue.global(qos: .utility).async {
            AutomationInstallStore.reconcileBuiltins(installed: installed)
        }
    }

    /// 名称走 String Catalog：中文原文就是 key，英文由 xcstrings 提供译文。
    func automationName(_ id: String) -> String {
        switch id {
        case "mooc": return String(localized: "中国大学MOOC")
        case "yuketang": return String(localized: "长江雨课堂")
        case "schedule": return String(localized: "聊天日程提取")
        case "courseImport": return String(localized: "课程录入")
        default: return id
        }
    }

    /// 只用 macOS 系统符号（SF Symbols），不引入自绘图标。
    func automationSymbol(_ id: String) -> String {
        switch id {
        case "mooc": return "play.rectangle"
        case "yuketang": return "building.columns"
        case "schedule": return "calendar.badge.clock"
        case "courseImport": return "book.closed"
        default: return "gearshape"
        }
    }

    func selectPage(_ newValue: Page?) {
        selection = newValue
    }

    /// 选中副作用统一放在 `selection` 的 `didSet` 里，菜单栏选页只改 `selection`。
    private func handleSelectionChange(_ newValue: Page?) {
        if case .site(let site) = newValue {
            selectedPlatform = site
            if site == .yuketang { aiDiscussion = false }
        }
        if newValue == .report { reloadReport() }
        if newValue == .schedule || newValue == .scheduleReport {
            refreshScheduleBoardLive()
            if newValue == .scheduleReport { reloadUpcomingExams() }
        }
    }

    func page(for automation: String) -> Page? {
        switch automation {
        case "mooc": return .site(.mooc)
        case "yuketang": return .site(.yuketang)
        case "schedule": return .schedule
        case "courseImport": return .courseImport
        default: return nil
        }
    }

    func setAutomationEnabled(_ id: String, _ enabled: Bool) {
        if enabled { enabledAutomations.insert(id) } else { enabledAutomations.remove(id) }
        normalizeSelection()
    }

    func normalizeSelection() {
        guard let current = selection else {
            selection = .status
            return
        }
        if case .site(let site) = current {
            let id = site.rawValue
            if !installedAutomations.contains(id) || !enabledAutomations.contains(id) {
                selection = .automationCenter
            }
            return
        }
        if current == .schedule,
           !installedAutomations.contains("schedule") || !enabledAutomations.contains("schedule") {
            selection = .automationCenter
            return
        }
        if current == .courseImport,
           !installedAutomations.contains("courseImport") || !enabledAutomations.contains("courseImport") {
            selection = .automationCenter
            return
        }
        if case .externalAutomation(let name) = current,
           !installedPackages.contains(where: { $0.id == name }) {
            selection = .automationCenter
            return
        }
        if current == .report,
           !installedAutomations.contains("mooc") && !installedAutomations.contains("yuketang") {
            selection = .automationCenter
        }
    }

    var activeSite: Site? {
        guard let selection else { return nil }
        if case .site(let s) = selection { return s }
        return nil
    }

    var connected: Bool { status?.connected == true }
    var isRunning: Bool { discussionMode || ((status?.running == true) && !(status?.stale == true)) }
    var isBusy: Bool { isRunning || scheduleRunning || courseImportRunning || discoveryRunning }
    var isScheduleDelayPending: Bool { delayedScheduleWorkItem != nil }
    var scheduleDelayText: String {
        if scheduleDelayRemainingMinutes <= 0 { return String(localized: "即将开始运行") }
        return String(format: String(localized: "还有 %lld 分钟开始运行"), scheduleDelayRemainingMinutes)
    }
    var discussionReportURL: URL { URL(fileURLWithPath: AppPaths.reportsDirectory + "/自动化指令-讨论报告.md") }
    var discussionReportExists: Bool { FileManager.default.fileExists(atPath: discussionReportURL.path) }

    /// 本次运行实际使用的聊天日程选项。运行中修改卡片不会改变这里，
    /// 监视器因此不会把“未来要执行”的选项误当成“正在执行”的选项。
    var scheduleActiveExtractChats: Bool { scheduleRunning ? scheduleRunExtractChats : scheduleExtractChats }
    var scheduleActiveOrganizeRecords: Bool { scheduleRunning ? scheduleRunOrganizeRecords : scheduleOrganizeRecords }
    var scheduleActiveUnattended: Bool { scheduleRunning ? scheduleRunUnattended : scheduleUnattended }
    var scheduleActiveChatApps: [String] { scheduleRunning ? scheduleRunApps : selectedChatApps }
    /// 可以勾选微信 / QQ / 企业微信的条件：会重新提取聊天记录，
    /// 或者只整理上一次留下的记录（此时用来筛选要整理的聊天软件）。
    var scheduleCanChooseChatApps: Bool {
        scheduleExtractChats || (scheduleOrganizeRecords && scheduleChatLogsAvailable)
    }

    /// 本次课程录入实际使用的范围与内容。
    var courseImportActiveScope: CourseImportScope {
        courseImportRunning ? (courseImportRunScope ?? courseImportScope) : courseImportScope
    }
    var courseImportActiveScheduleEnabled: Bool {
        courseImportRunning ? courseImportRunScheduleEnabled : courseImportScheduleEnabled
    }
    var courseImportActiveExamEnabled: Bool {
        courseImportRunning ? courseImportRunExamEnabled : courseImportExamEnabled
    }
    var courseImportActiveUseAI: Bool {
        courseImportRunning ? courseImportRunUseAI : courseImportUseAI
    }
    var courseImportContentSummary: String {
        let scope = courseImportActiveScope.title
        switch (courseImportActiveScheduleEnabled, courseImportActiveExamEnabled) {
        case (true, true): return String(format: String(localized: "%@课程 + 考试"), scope)
        case (true, false): return String(format: String(localized: "%@课程"), scope)
        case (false, true): return String(localized: "考试录入")
        case (false, false): return String(localized: "未选择录入内容")
        }
    }
    var courseImportFetchStageLabel: String {
        if courseImportActiveUseAI { return String(localized: "读取网页并用 AI 识别") }
        switch (courseImportActiveScheduleEnabled, courseImportActiveExamEnabled) {
        case (true, true): return String(localized: "获取课表与考试")
        case (true, false): return String(localized: "查询课表")
        case (false, true): return String(localized: "查询考试")
        case (false, false): return String(localized: "获取课表与考试")
        }
    }

    var schedulePhaseTitle: String {
        switch schedulePhase {
        case .waitingForIdle: return String(localized: "等待空闲")
        case .extracting: return scheduleActiveUnattended
            ? String(localized: "后台提取")
            : String(localized: "提取聊天")
        case .organizing: return String(localized: "整理日程")
        case .idle: return String(localized: "空闲")
        }
    }

    var scheduleLiveDetail: String? {
        guard scheduleRunning, schedulePhase == .extracting else { return nil }
        let appName: String
        switch scheduleLiveApp {
        case "wechat": appName = String(localized: "微信")
        case "qq": appName = "QQ"
        case "wecom": appName = String(localized: "企业微信")
        default: appName = ""
        }
        if scheduleLiveState == "login" {
            let wait = scheduleLiveRemaining > 0 ? String(format: String(localized: "，剩余 %lld 秒"), scheduleLiveRemaining) : ""
            return appName.isEmpty ? String(format: String(localized: "后台尝试登录%@"), wait) : String(format: String(localized: "%@ · 后台尝试登录%@"), appName, wait)
        }
        if scheduleLiveState == "login-manual" {
            let wait = scheduleLiveRemaining > 0 ? String(format: String(localized: "，剩余 %lld 秒"), scheduleLiveRemaining) : ""
            return appName.isEmpty ? String(format: String(localized: "等待手动登录%@"), wait) : String(format: String(localized: "%@ · 等待手动登录%@"), appName, wait)
        }
        if scheduleLiveState == "login-failed" {
            return appName.isEmpty ? String(localized: "无法登录，已跳过") : String(format: String(localized: "%@ · 无法登录，已跳过"), appName)
        }
        if !scheduleLiveChat.isEmpty && !appName.isEmpty {
            return String(format: String(localized: "%@ · %@"), appName, scheduleLiveChat)
        }
        if !appName.isEmpty {
            return String(format: String(localized: "%@ · 准备读取"), appName)
        }
        return nil
    }

    var schedulePhaseDetail: String {
        switch schedulePhase {
        case .waitingForIdle: return String(localized: "等待电脑空闲")
        case .extracting:
            return scheduleLiveDetail ?? String(localized: "准备读取聊天")
        case .organizing: return String(localized: "整理并写入日历")
        case .idle: return String(localized: "空闲")
        }
    }

    var pageTitle: String {
        if let site = activeSite { return site.title }
        if selection == .schedule { return String(localized: "聊天日程提取") }
        if selection == .courseImport { return String(localized: "课程录入") }
        if selection == .scheduleReport { return String(localized: "日程看板") }
        if selection == .report { return String(localized: "课程讨论看板") }
        if selection == .automationCenter { return String(localized: "自动化中心") }
        if case .externalAutomation(let name)? = selection {
            return installedPackages.first(where: { $0.id == name })?.name ?? name
        }
        return String(localized: "监视器")
    }

    func courses(for site: Site) -> [Course] {
        let base = site == .mooc ? discoveredMoocCourses : discoveredYktCourses
        return base + customCourses.filter { $0.site == site }
    }

    func course(for site: Site) -> Course? {
        let all = courses(for: site)
        if let url = selectedCourseURLs[site.rawValue],
           let match = all.first(where: { $0.url == url }) {
            return match
        }
        return all.first
    }

    /// 监视器里正在运行的那门课。运行中切换课程选择只影响下一次运行，
    /// 卡片应继续显示本次实际执行的课程。
    func activeCourseName(for site: Site) -> String {
        if isRunning, status?.site == site.rawValue,
           let running = runningCourseName, !running.isEmpty {
            return running
        }
        return course(for: site)?.name ?? String(localized: "未选择课程")
    }

    func selectCourse(_ course: Course) {
        selectedCourseURLs[course.site.rawValue] = course.url
    }

    var selectedChatApps: [String] {
        let enabled = Set([
            extractWechat ? "wechat" : "",
            extractQQ ? "qq" : "",
            extractWecom ? "wecom" : ""
        ].filter { !$0.isEmpty })
        let ordered = scheduleTaskOrder.filter { enabled.contains($0) }
        let remaining = ["wechat", "qq", "wecom"].filter { enabled.contains($0) && !ordered.contains($0) }
        return ordered + remaining
    }

    var scheduleProgressStages: [String] {
        var stages: [String] = []
        if scheduleActiveExtractChats {
            for app in scheduleActiveChatApps {
                stages.append(app == "wechat" ? String(localized: "微信") : app == "qq" ? "QQ" : String(localized: "企业微信"))
            }
        }
        if scheduleActiveOrganizeRecords { stages.append(String(localized: "整理并写入日程")) }
        return stages.isEmpty ? [String(localized: "聊天日程提取")] : stages
    }

    var scheduleStagedProgress: (value: Double, label: String)? {
        guard scheduleRunning, schedulePhase != .waitingForIdle else { return nil }
        let stages = scheduleProgressStages
        guard !stages.isEmpty else { return nil }
        let index = min(max(scheduleStageIndex, 0), stages.count - 1)
        let elapsed = max(0, Date().timeIntervalSince(scheduleStageStartedAt ?? Date()))
        let estimate: Double = stages[index] == String(localized: "整理并写入日程") ? 20 : 55
        let fraction = 1 - exp(-elapsed / estimate)
        let value = min(0.999, (Double(index) + fraction) / Double(stages.count))
        return (value, String(format: "%lld/%lld", index + 1, stages.count))
    }

    var courseImportStagedProgress: (value: Double, label: String)? {
        guard courseImportRunning else { return nil }
        let calendarStage = courseImportPhase == "calendar"
        let index = calendarStage ? 1 : 0
        let elapsed = max(0, Date().timeIntervalSince(courseImportStageStartedAt ?? Date()))
        let estimate: Double = calendarStage ? 5 : 7
        let fraction = 1 - exp(-elapsed / estimate)
        let value = min(0.999, (Double(index) + fraction) / 2.0)
        return (value, String(format: String(localized: "%@ · %lld/2"), calendarStage ? String(localized: "分析并写入日历") : courseImportFetchStageLabel, index + 1))
    }

    var currentTopBarProgress: (value: Double, label: String)? {
        if progressFinishing, let started = progressFinishStartedAt {
            let t = min(1, max(0, Date().timeIntervalSince(started) / 0.9))
            let value = progressFinishStartValue + (1 - progressFinishStartValue) * t
            return (min(value, 0.999), String(localized: "完成"))
        }
        if courseImportRunning { return courseImportStagedProgress }
        if scheduleRunning { return scheduleStagedProgress }
        if discoveryRunning { return nil }
        guard status?.running == true, status?.stale != true else { return nil }
        return courseOverallProgress
    }

    private var courseOverallProgress: (value: Double, label: String)? {
        guard let course = status?.detail?.course else { return nil }
        let done = max(0, course.done ?? 0)
        let total = max(0, course.total ?? 0)
        let explicit = course.explicit == true
        var percent = course.percent ?? (total > 0 ? Double(done) * 100 / Double(total) : 0)
        if !explicit, total > 0 {
            let partial = currentContentProgress ?? 0
            percent = min(100, (Double(done) + partial) * 100 / Double(total))
        }
        percent = min(max(percent, 0), 100)
        let number = percent.rounded() == percent ? String(Int(percent)) : String(format: "%.1f", percent)
        let label = total > 0
            ? String(format: String(localized: "课程总进度 %lld/%lld · %@%%"), done, total, number)
            : String(format: String(localized: "课程总进度 %@%%"), number)
        return (min(max(percent / 100, 0), 1), label)
    }

    private var currentContentProgress: Double? {
        if let video = status?.detail?.video, let duration = video.duration, duration > 0 {
            return min(max((video.time ?? 0) / duration, 0), 1)
        }
        if let doc = status?.detail?.doc, let parsed = parseDocumentProgress(doc) {
            return parsed.0
        }
        return nil
    }

    private func parseDocumentProgress(_ doc: String) -> (Double, String)? {
        let numbers = doc.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count >= 2, numbers[1] > 0 else { return nil }
        let current = max(0, min(numbers[0], numbers[1]))
        return (Double(current) / Double(numbers[1]), String(format: String(localized: "文档 %lld / %lld"), current, numbers[1]))
    }

    func beginProgressFinish(_ completion: @escaping () -> Void) {
        progressFinishStartValue = currentTopBarProgress?.value ?? 0
        progressFinishStartedAt = Date()
        progressFinishing = true
        progressClock = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) { [weak self] in
            guard let self else { return }
            self.progressFinishing = false
            self.progressFinishStartedAt = nil
            completion()
        }
    }

    func taskOrder(for site: Site) -> [String] {
        site == .mooc ? moocTaskOrder : yktTaskOrder
    }

    /// 把 `source` 从顺序里取下，插到 `target` 前面；`target == nil` 表示放到末尾。
    /// 保持其余卡片的相对顺序，松手时由页面用 `withAnimation` 触发换位动画。
    private func moving(_ order: [String], _ source: String, before target: String?) -> [String] {
        guard let from = order.firstIndex(of: source) else { return order }
        var result = order
        let item = result.remove(at: from)
        if let target, let to = result.firstIndex(of: target) {
            result.insert(item, at: to)
        } else {
            result.append(item)
        }
        return result
    }

    func moveTask(_ source: String, before target: String?, for site: Site) {
        let order = moving(taskOrder(for: site), source, before: target)
        if site == .mooc { moocTaskOrder = order } else { yktTaskOrder = order }
    }

    func moveScheduleTask(_ source: String, before target: String?) {
        scheduleTaskOrder = moving(scheduleTaskOrder, source, before: target)
    }

    var moocLocked: Bool { moocDiscover || aiDiscussion }
    /// 「使用Safari浏览器」：自动检索期间锁住；AI 讨论时保留选择权。
    var moocBrowserLocked: Bool { moocDiscover }
    var yktLocked: Bool { yktDiscover }
    /// 任务卡右上角圆形勾选键被禁用时的提示文字；只禁用勾选键，不改变卡片颜色。
    var moocLockedHint: String? {
        if moocDiscover { return String(localized: "需先取消勾选“自动检索课程”") }
        if aiDiscussion { return String(localized: "需先取消勾选“AI 讨论”") }
        return nil
    }
    var yktLockedHint: String? {
        yktDiscover ? String(localized: "需先取消勾选“自动检索课程”") : nil
    }

    func setMoocDiscover(_ enabled: Bool) {
        guard enabled != moocDiscover else { return }
        if enabled {
            hiddenMoocVideo = moocVideo
            hiddenMoocDoc = moocDoc
            hiddenMoocUseSafari = moocUseSafari
            moocVideo = false
            moocDoc = false
            moocUseSafari = false
            aiDiscussion = false
            moocDiscover = true
            discoveryMessage = String(localized: "自动检索已开启，点击顶部运行键开始检索。")
        } else {
            moocDiscover = false
            moocVideo = hiddenMoocVideo
            moocDoc = hiddenMoocDoc
            moocUseSafari = hiddenMoocUseSafari
        }
    }

    func setYktDiscover(_ enabled: Bool) {
        guard enabled != yktDiscover else { return }
        if enabled {
            hiddenYktVideo = yktVideo
            hiddenYktUseSafari = yktUseSafari
            yktVideo = false
            yktUseSafari = false
            yktDiscover = true
            discoveryMessage = String(localized: "自动检索已开启，点击顶部运行键开始检索。")
        } else {
            yktDiscover = false
            yktVideo = hiddenYktVideo
            yktUseSafari = hiddenYktUseSafari
        }
    }

    func setAIDiscussion(_ enabled: Bool, site: Site) {
        guard site == .mooc else { return }
        if enabled {
            guard requireDeepSeekKey(for: String(localized: "AI 讨论")) else { return }
            hiddenMoocVideo = moocVideo
            hiddenMoocDoc = moocDoc
            // 保留用户对「使用Safari浏览器」的选择：勾选走 Safari，
            // 不勾选则用应用内浏览器跑讨论，完全不打开 Safari。
            moocVideo = false
            moocDoc = false
            moocDiscover = false
            aiDiscussion = true
        } else {
            aiDiscussion = false
            moocVideo = hiddenMoocVideo
            moocDoc = hiddenMoocDoc
        }
    }

    func discoverCourses(for site: Site) {
        discoveryRunner?.cancel()
        discoveryMessage = site == .mooc ? String(localized: "正在检索慕课课程…") : String(localized: "正在检索长江雨课堂课程…")
        let runner = CourseDiscovery(site: site) { [weak self] result in
            guard let self else { return }
            self.discoveryRunner = nil
            self.discoveryRunning = false
            switch result {
            case .success(let courses):
                var seen = Set<String>()
                let unique = courses.filter { seen.insert($0.url).inserted }
                guard !unique.isEmpty else {
                    self.discoveryMessage = String(localized: "没有检索到课程，请确认课程列表可以正常打开。")
                    self.logEvent(self.discoveryMessage)
                    self.finishDiscoveryNotification(title: String(localized: "课程检索未完成"),
                                                     site: site,
                                                     body: self.discoveryMessage)
                    return
                }
                if site == .mooc {
                    self.discoveredMoocCourses = unique
                    if let data = try? JSONEncoder().encode(unique) {
                        self.defaults.set(data, forKey: "native_moocDiscovered")
                    }
                    self.discoveryMessage = String(format: String(localized: "已更新 %lld 门慕课。"), unique.count)
                } else {
                    self.discoveredYktCourses = unique
                    if let data = try? JSONEncoder().encode(unique) {
                        self.defaults.set(data, forKey: "native_yktDiscovered")
                    }
                    self.discoveryMessage = String(format: String(localized: "已更新 %lld 门长江雨课堂课程。"), unique.count)
                }
                self.logEvent(self.discoveryMessage)
                let all = self.courses(for: site)
                if !all.contains(where: { $0.url == self.selectedCourseURLs[site.rawValue] }), let first = all.first {
                    self.selectedCourseURLs[site.rawValue] = first.url
                }
                self.finishDiscoveryNotification(
                    title: String(localized: "课程检索完成"),
                    site: site,
                    body: String(format: String(localized: "已更新 %lld 门课程。"), unique.count))
            case .failure(let error):
                if case CourseDiscoveryError.loginRequired = error {
                    self.discoveryMessage = String(localized: "登录已过期，请在登录窗口完成后重新检索。")
                    self.logEvent(String(format: String(localized: "检索%@课程失败：%@"), site.title, error.localizedDescription))
                    self.finishDiscoveryNotification(title: String(localized: "课程检索需要登录"),
                                                     site: site,
                                                     body: self.discoveryMessage)
                    self.openLoginWindow(for: site)
                } else if case CourseDiscoveryError.cancelled = error {
                    // cancelDiscovery 已经写好了“已停止”，这里不覆盖。
                } else {
                    self.discoveryMessage = String(format: String(localized: "检索失败：%@"), error.localizedDescription)
                    self.logEvent(self.discoveryMessage)
                    self.finishDiscoveryNotification(title: String(localized: "课程检索失败"),
                                                     site: site,
                                                     body: self.discoveryMessage)
                }
            }
        }
        discoveryRunner = runner
        runner.start()
    }

    /// 设置页不再保存账号密码，只能通过登录窗口登录。
    func openLoginWindow(for site: Site) {
        EmbeddedLoginWindow.present(site: site)
    }

    func speed(for site: Site) -> Double { site == .mooc ? moocSpeed : yktSpeed }

    func addCustomCourse(name: String, url: String) {
        let site = activeSite ?? selectedPlatform
        guard let parsed = URL(string: url), parsed.scheme == "http" || parsed.scheme == "https" else {
            alertMessage = String(localized: "课程 URL 需要以 http:// 或 https:// 开头。")
            return
        }
        let clean = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if courses(for: site).contains(where: { $0.url == clean }) {
            if let old = courses(for: site).first(where: { $0.url == clean }) { selectCourse(old) }
            return
        }
        let course = Course(site: site, name: title.isEmpty ? String(localized: "自定义课程") : title, url: clean, isCustom: true)
        customCourses.append(course)
        selectCourse(course)
    }

    func matchesSearch(_ title: String, _ subtitle: String = "") -> Bool {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        return (title + " " + subtitle).localizedCaseInsensitiveContains(q)
    }

    func startDiscovery(for site: Site) {
        guard !isBusy else { alertMessage = String(localized: "已有自动化正在运行，请先停止。"); return }
        guard (site == .mooc ? moocDiscover : yktDiscover) else { return }
        discoverySite = site
        discoveryRunning = true
        discoveryMessage = String(localized: "正在检索课程…")
        logEvent(String(format: String(localized: "开始检索%@课程"), site.title))
        AutomationNotifier.shared.begin(
            name: String(localized: "自动检索课程"),
            body: String(format: String(localized: "正在检索%@课程列表，请稍候。"), site.title))
        discoverCourses(for: site)
    }

    func cancelDiscovery() {
        discoveryRunner?.cancel()
        discoveryRunner = nil
        discoveryRunning = false
        discoveryMessage = String(localized: "已停止。")
        AutomationNotifier.shared.end()
    }

    /// 检索结束的“报告”通知：先收掉运行中的通知，再发一条完成/失败摘要。
    private func finishDiscoveryNotification(title: String, site: Site, body: String) {
        AutomationNotifier.shared.end()
        AutomationNotifier.shared.showNotice(title: title, body: site.title + " · " + body)
    }

    func startDirect(site: Site, course: Course, video: Bool, doc: Bool, speed: Double) {
        guard let originalURL = URL(string: course.url) else {
            alertMessage = String(localized: "课程链接无效。")
            return
        }
        let url = originalURL
        directMode = true
        lastIncompleteKey = ""
        lastLoginKey = ""
        runningCourseName = course.name
        updateStatus(EngineStatus(connected: true, running: true, paused: false, site: site.rawValue,
                                  video: video, doc: doc, speed: speed, state: "waiting-login",
                                  updated: Date().timeIntervalSince1970,
                                  detail: EngineDetail(title: String(localized: "等待登录"), video: nil, doc: nil, completion: nil, course: nil), stale: false))
        AutomationNotifier.shared.begin(name: String(format: String(localized: "%@ 自动化"), site.title), body: String(format: String(localized: "内置 WebKit 正在运行%@自动化。"), site.title))
        let runner = DirectWebRunner(site: site, courseURL: url, video: video, doc: doc, speed: speed,
                                     onStatus: { [weak self] snap in
            guard let self else { return }
            self.updateStatus(EngineStatus(connected: true, running: true, paused: self.status?.paused ?? false,
                                           site: site.rawValue, video: video, doc: doc, speed: speed,
                                           state: snap.state,
                                           updated: Date().timeIntervalSince1970,
                                           detail: EngineDetail(title: snap.title, video: snap.video, doc: snap.doc, completion: nil, course: snap.course),
                                           stale: false))
        }, onFinish: { [weak self] message in
            guard let self else { return }
            self.directMode = false
            self.directRunner = nil
            self.runningCourseName = nil
            self.updateStatus(EngineStatus(connected: true, running: false, paused: false, site: site.rawValue,
                                           video: false, doc: false, speed: speed, state: "stopped",
                                           updated: Date().timeIntervalSince1970, detail: nil, stale: false))
            self.logEvent(message)
            AutomationNotifier.shared.end()
            self.refreshStatus()
        })
        directRunner = runner
        runner.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.refreshStatus() }
    }

    func start(site explicitSite: Site? = nil, interactive: Bool = true) {
        // 只有页面工具栏上的通用运行键按“当前页面”决定运行谁；
        // 显式指定平台（监视器卡片、Siri）不能再被当前选中的页面带偏。
        if explicitSite == nil {
            if selection == .schedule {
                startScheduleExtraction(skipIdle: true, interactive: interactive)
                return
            }
            if selection == .courseImport {
                startCourseImport(interactive: interactive)
                return
            }
        }
        guard !scheduleRunning else {
            alertMessage = String(localized: "日程提取正在运行，请等待完成。")
            return
        }
        guard !isRunning else {
            alertMessage = String(localized: "已有任务正在运行，请先停止或等待完成。")
            return
        }
        let site = explicitSite ?? activeSite ?? selectedPlatform
        lastIncompleteKey = ""
        lastLoginKey = ""
        if (site == .mooc && moocDiscover) || (site == .yuketang && yktDiscover) {
            startDiscovery(for: site)
            return
        }
        // 「AI 讨论」是慕课卡片上的选项，只在运行慕课时生效；
        // 显式运行雨课堂（尤其是从监视器或 Siri）不能被它拦住。
        if aiDiscussion && site == .mooc {
            guard requireAIUsagePermit(for: String(localized: "AI 讨论"),
                                       interactive: interactive) else { return }
            startDiscussion()
            return
        }
        guard let course = course(for: site) else {
            alertMessage = String(localized: "请先选择课程。")
            return
        }
        let video = site == .mooc ? moocVideo : yktVideo
        let doc = site == .mooc ? moocDoc : false
        if site == .mooc && !video && !doc {
            alertMessage = String(localized: "至少选择一个自动任务：视频或文档。")
            return
        }
        if site == .yuketang && !video {
            alertMessage = String(localized: "长江雨课堂请先打开“自动播放视频”。")
            return
        }
        let effectiveSpeed = site == .yuketang
            ? ([1.0, 1.25, 1.5, 2.0].contains(speed(for: site)) ? speed(for: site) : 1)
            : speed(for: site)
        if !(site == .mooc ? moocUseSafari : yktUseSafari) {
            startDirect(site: site, course: course, video: video, doc: doc, speed: effectiveSpeed)
            return
        }
        var items = [
            URLQueryItem(name: "site", value: site.rawValue),
            URLQueryItem(name: "video", value: video ? "1" : "0"),
            URLQueryItem(name: "doc", value: doc ? "1" : "0"),
            URLQueryItem(name: "speed", value: String(effectiveSpeed)),
            URLQueryItem(name: "course", value: course.url),
            URLQueryItem(name: "safari", value: (site == .mooc ? moocUseSafari : yktUseSafari) ? "1" : "0")
        ]
        items.append(URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000))))
        captureCourseWindowState()
        runningCourseName = course.name
        AutomationNotifier.shared.begin(name: String(format: String(localized: "%@ 自动化"), site.title), body: String(format: String(localized: "正在执行%@自动化并自动操作电脑。"), site.title))
        send("start", items: items)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.refreshStatus() }
    }

    // MARK: - Siri 工具入口

    /// Siri 只能运行已经安装、且确实有脚本的内置自动化。
    /// 返回 nil 表示启动请求已发出；否则返回给 Siri 的可读原因。
    /// 这里不弹任何应用内对话框或钥匙串授权框，后台调用不会抢前台。
    @discardableResult
    func startAutomationForSiri(_ id: String) -> String? {
        guard ["mooc", "yuketang", "schedule", "courseImport"].contains(id) else {
            return String(localized: "这个自动化还不能通过 Siri 运行。")
        }
        guard installedAutomations.contains(id), AutomationInstallStore.isBuiltinInstalled(id) else {
            return String(localized: "这个自动化还没有安装。请先在“自动化指令”的“自动化中心”里添加它。")
        }
        guard !automationBusyIDs.contains(id) else {
            return String(localized: "这个自动化正在安装或卸载，请稍后再试。")
        }
        guard !isBusy else {
            return String(localized: "已有自动化正在运行。请等它结束，或先在“自动化指令”里停止。")
        }
        switch id {
        case "mooc", "yuketang":
            let site: Site = id == "mooc" ? .mooc : .yuketang
            let discovering = site == .mooc ? moocDiscover : yktDiscover
            if !discovering {
                if site == .mooc && aiDiscussion {
                    guard siriHasDeepSeekKey() else { return siriMissingKeyMessage }
                    if let blocked = aiUsageBlockedMessage() { return blocked }
                }
                guard let course = course(for: site) else {
                    return site == .mooc
                        ? String(localized: "请先选择中国大学MOOC课程。")
                        : String(localized: "请先选择课程。")
                }
                guard let url = URL(string: course.url),
                      url.scheme == "http" || url.scheme == "https" else {
                    return String(localized: "课程链接无效。")
                }
                if !(site == .mooc && aiDiscussion) {
                    if site == .mooc && !moocVideo && !moocDoc {
                        return String(localized: "至少选择一个自动任务：视频或文档。")
                    }
                    if site == .yuketang && !yktVideo {
                        return String(localized: "长江雨课堂请先打开“自动播放视频”。")
                    }
                }
            }
            start(site: site, interactive: false)
            return nil
        case "schedule":
            guard scheduleExtractChats || scheduleOrganizeRecords else {
                return String(localized: "请至少选择一个步骤。")
            }
            if scheduleExtractChats {
                guard AccessibilityPermission.trusted else {
                    return String(localized: "聊天提取需要辅助功能权限。请在“系统设置 → 隐私与安全性 → 辅助功能”中勾选“自动化指令”，然后重新运行。")
                }
            }
            if (scheduleExtractChats || scheduleOrganizeRecords) && selectedChatApps.isEmpty {
                return scheduleExtractChats
                    ? String(localized: "请至少选择一个要提取的聊天软件。")
                    : String(localized: "请至少选择一个要整理写入的聊天软件。")
            }
            guard siriHasDeepSeekKey() else { return siriMissingKeyMessage }
            if let blocked = aiUsageBlockedMessage() { return blocked }
            guard startScheduleExtraction(skipIdle: true, interactive: false) else {
                return String(localized: "没有开始运行。请打开“自动化指令”查看具体原因。")
            }
            return nil
        case "courseImport":
            guard courseImportScheduleEnabled || courseImportExamEnabled else {
                return String(localized: "请至少开启“录入课表”或“录入考试”。")
            }
            if courseImportUseAI {
                guard siriHasDeepSeekKey() else { return siriMissingKeyMessage }
                let configuredURL = courseImportURL.trimmingCharacters(in: .whitespacesAndNewlines)
                let examURLString = courseImportExamURL.trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveExamURL = examURLString.isEmpty ? configuredURL : examURLString
                if courseImportScheduleEnabled {
                    guard let url = URL(string: configuredURL),
                          url.scheme == "http" || url.scheme == "https" else {
                        return String(localized: "请先在设置里填写有效的课表页面网址。")
                    }
                }
                if courseImportExamEnabled {
                    guard let url = URL(string: effectiveExamURL),
                          url.scheme == "http" || url.scheme == "https" else {
                        return String(localized: "请先在设置里填写有效的考试页面网址。")
                    }
                }
                if let blocked = aiUsageBlockedMessage() { return blocked }
            }
            guard PythonRuntime.script("course_importer.py", in: "CourseImport") != nil else {
                return String(localized: "找不到课程录入脚本。")
            }
            startCourseImport(interactive: false)
            guard courseImportRunning else {
                return String(localized: "没有开始运行。请打开“自动化指令”查看具体原因。")
            }
            return nil
        default:
            return String(localized: "这个自动化还不能通过 Siri 运行。")
        }
    }

    private var siriMissingKeyMessage: String {
        String(localized: "请先在“自动化指令”的“设置 → AI”里配置 DeepSeek API Key。")
    }

    /// 后台读取钥匙串，不弹授权框。读不到时由调用方给出可操作的提示。
    private func siriHasDeepSeekKey() -> Bool {
        guard let key = KeychainStore.readSilently()?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return false }
        if !hasDeepSeekKey {
            hasDeepSeekKey = true
            defaults.set(true, forKey: "native_hasDeepSeekKey")
        }
        return true
    }

    func togglePause() {
        if directMode {
            directRunner?.togglePause()
            if var s = status { s.paused.toggle(); status = s }
            return
        }
        send("pause", items: [URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000)))])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refreshStatus() }
    }

    func stop() {
        if discussionMode {
            discussionRunner?.stop()
            discussionRunner = nil
            discussionMode = false
            runningCourseName = nil
            status = EngineStatus(connected: true, running: false, paused: false, state: "stopped",
                                  updated: Date().timeIntervalSince1970, stale: false)
            AutomationNotifier.shared.end()
            return
        }
        if directMode {
            directRunner?.stop()
            directRunner = nil
            directMode = false
            runningCourseName = nil
            status = EngineStatus(connected: true, running: false, paused: false, state: "stopped", updated: Date().timeIntervalSince1970, stale: false)
            AutomationNotifier.shared.end()
            return
        }
        runningCourseName = nil
        AutomationNotifier.shared.end()
        CacheCleaner.cleanupAfterAutomation()
        send("stop", items: [URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000)))])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.refreshStatus() }
    }

    private func send(_ action: String, items: [URLQueryItem]) {
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = 48765
        comps.path = "/" + action
        comps.queryItems = items
        guard let url = comps.url else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request).resume()
    }

    private func windowStateScript() -> URL? {
        PythonRuntime.script("window_state.py", in: "Shared")
    }

    private func captureCourseWindowState() {
        guard let script = windowStateScript() else { return }
        let path = NSTemporaryDirectory() + "al_course_window_state.json"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: PythonRuntime.executable)
        p.arguments = [script.path, "save", path]
        do {
            try p.run(); p.waitUntilExit()
            if p.terminationStatus == 0 { courseWindowStatePath = path }
        } catch {}
    }

    private func restoreCourseWindowState() {
        guard let path = courseWindowStatePath, let script = windowStateScript() else { return }
        courseWindowStatePath = nil
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: PythonRuntime.executable)
            p.arguments = [script.path, "restore", path]
            try? p.run(); p.waitUntilExit()
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    func refreshStatus() {
        if directMode { return }
        defer {
            if isRunning { engineWasRunning = true }
            else if engineWasRunning {
                engineWasRunning = false
                if !scheduleRunning {
                    AutomationNotifier.shared.end()
                    CacheCleaner.cleanupAfterAutomation()
                    restoreCourseWindowState()
                }
            }
        }
        guard !isFetching else { return }
        isFetching = true
        var request = URLRequest(url: URL(string: "http://127.0.0.1:48765/status?_=\(Int(Date().timeIntervalSince1970 * 1000))")!)
        request.timeoutInterval = 2.5
        request.cachePolicy = .reloadIgnoringLocalCacheData
        statusTask?.cancel()
        statusTask = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isFetching = false
                guard error == nil, let data,
                      let text = String(data: data, encoding: .utf8) else {
                    let offline = EngineStatus(connected: false, running: false, state: "engine-down")
                    self.updateStatus(offline)
                    return
                }
                var fields: [String: String] = [:]
                text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).forEach { line in
                    let s = String(line)
                    if let i = s.firstIndex(of: "=") {
                        fields[String(s[..<i])] = String(s[s.index(after: i)...])
                    }
                }
                let updated = Double(fields["updated"] ?? "0") ?? 0
                let running = fields["running"] == "1"
                let paused = fields["paused"] == "1" || fields["paused"] == "true"
                let speed = Double(fields["speed"] ?? "1.5") ?? 1.5
                var detail: EngineDetail?
                if let raw = fields["detail"], let d = raw.data(using: .utf8) {
                    detail = try? JSONDecoder().decode(EngineDetail.self, from: d)
                }
                let stale = running && updated > 0 && Date().timeIntervalSince1970 - updated > 9
                let newStatus = EngineStatus(
                    connected: true,
                    running: running,
                    paused: paused,
                    site: fields["site"] ?? "",
                    video: fields["video"] == "1" || fields["video"] == "true",
                    doc: fields["doc"] == "1" || fields["doc"] == "true",
                    speed: speed,
                    state: fields["state"] ?? "",
                    updated: updated,
                    detail: detail,
                    stale: stale
                )
                self.updateStatus(newStatus)
            }
        }
        statusTask?.resume()
    }

    func logEvent(_ text: String) {
        if events.first?.text == text { return }
        events.insert(StatusEvent(date: Date(), text: text), at: 0)
        if events.count > 12 { events.removeLast(events.count - 12) }
    }

    private func updateStatus(_ newStatus: EngineStatus) {
        // 空闲时状态文件不变，避免每 1.5 秒触发一次全窗口重绘。
        if status != newStatus { status = newStatus }
        notifyLoginRequiredIfNeeded(newStatus)
        if newStatus.state != "login-required" {
            AutomationNotifier.shared.dismissLogin()
            lastLoginKey = ""
        }
        notifyIncompleteIfNeeded(newStatus)
        let title = newStatus.detail?.title ?? ""
        let key = "\(newStatus.connected)|\(newStatus.running)|\(newStatus.site)|\(newStatus.state)|\(title)"
        guard key != lastStatusKey else { return }
        lastStatusKey = key
        let text: String
        if !newStatus.connected {
            text = String(localized: "后台引擎未连接")
        } else if !newStatus.running {
            text = String(localized: "当前没有运行中的任务")
        } else {
            let platform = newStatus.site == "yuketang" ? String(localized: "长江雨课堂") : String(localized: "中国大学MOOC")
            let label = statusLabel(newStatus.state)
            text = title.isEmpty ? String(format: String(localized: "%@ · %@"), platform, label) : String(format: String(localized: "%@ · %@ · %@"), platform, label, title)
        }
        logEvent(text)
    }

    private func notifyLoginRequiredIfNeeded(_ status: EngineStatus) {
        guard status.running, status.state == "login-required" else { return }
        let site = status.site == "yuketang" ? Site.yuketang : (status.site == "mooc" ? Site.mooc : (activeSite ?? selectedPlatform))
        let key = site.rawValue + "|" + (runningCourseName ?? status.detail?.title ?? "")
        guard key != lastLoginKey else { return }
        lastLoginKey = key
        AutomationNotifier.shared.showLoginRequired(site: site.title,
                                                     title: runningCourseName ?? status.detail?.title ?? "",
                                                     allowLoginWindow: directMode)
    }

    func loginCompleted() {
        AutomationNotifier.shared.dismissLogin()
        lastLoginKey = ""
        if directMode {
            directRunner?.loginCompleted()
        } else {
            send("login-done", items: [URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000)))])
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.refreshStatus() }
        }
    }

    func openLoginWindowForCurrent() {
        let site: Site = status?.site == "yuketang" ? .yuketang : (status?.site == "mooc" ? .mooc : (activeSite ?? selectedPlatform))
        EmbeddedLoginWindow.present(site: site)
    }

    private func notifyIncompleteIfNeeded(_ status: EngineStatus) {
        guard status.running,
              ["completion-missing", "video-not-complete"].contains(status.state) else { return }
        let site = status.site == "yuketang" ? Site.yuketang : (status.site == "mooc" ? Site.mooc : nil)
        guard let site else { return }
        let title = runningCourseName ?? status.detail?.title ?? ""
        let key = "\(site.rawValue)|\(title)|\(status.state)"
        guard key != lastIncompleteKey else { return }
        lastIncompleteKey = key
        AutomationNotifier.shared.showCompletionMissing(site: site.title, title: title)
    }

    private func clearOldChatLogs() {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: AppPaths.dataDirectory + "/chatlogs", isDirectory: true)
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
        for item in items {
            guard (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            try? fm.removeItem(at: item)
        }
    }

    private func chatLogsDirectory(for source: String?) -> URL? {
        let root = URL(fileURLWithPath: AppPaths.dataDirectory + "/chatlogs")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let sorted = dirs.filter {
            guard (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
            return $0.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}_"#, options: .regularExpression) != nil
        }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        if let source, !source.isEmpty {
            if let match = sorted.first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent(source).path) }) {
                return match
            }
        }
        return sorted.first
    }

    func cancelAILookup() {
        aiLookupProcess?.terminate()
        aiLookupProcess = nil
        aiLookupItemID = nil
        aiLookupMessage = String(localized: "已停止 AI 再审核。")
        aiLookupNotice = aiLookupMessage
        // 进度文案本身会跟着语言变，前缀也要用当前语言的同一句去比。
        let recheckPrefix = String(localized: "AI 正在重新核对时间、地点与详细要求…")
        for (id, message) in examAILookupMessages where message.hasPrefix(recheckPrefix) {
            examAILookupMessages[id] = String(localized: "已停止 AI 再审核。")
        }
        AutomationNotifier.shared.endAILookup()
    }

    func startAILookup(_ item: ScheduleEntry) {
        guard aiLookupItemID == nil else { return }
        guard requireDeepSeekKey(for: String(localized: "AI 再审核")) else { return }
        guard requireAIUsagePermit(for: String(localized: "AI 再审核")) else { return }
        guard !scheduleRunning else {
            aiLookupMessage = String(localized: "聊天日程提取正在运行，请稍后再试。")
            aiLookupNotice = aiLookupMessage
            return
        }
        let fm = FileManager.default
        guard let script = PythonRuntime.script("schedule_ai_lookup.py", in: "Schedule") else {
            aiLookupMessage = String(localized: "找不到 AI 查找脚本。")
            aiLookupNotice = aiLookupMessage
            return
        }
        // 聊天记录可能在下次提取时被清理；只要条目里还留着原文片段，
        // 就仍然可以从原文重新核对，不要让“再审核”直接失效。
        let logs = chatLogsDirectory(for: item.source)
        let hasEvidence = !(item.evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if logs == nil && !hasEvidence {
            aiLookupMessage = String(localized: "原始聊天记录已清理，这条也没有留存原文；请先重新提取聊天记录。")
            aiLookupNotice = aiLookupMessage
            return
        }
        let summaryPath = NSTemporaryDirectory() + "al_ai_lookup_summary.json"
        try? fm.removeItem(atPath: summaryPath)
        aiLookupItemID = item.id
        aiLookupNotice = ""
        aiLookupMessage = String(localized: "AI 正在重新核对时间、地点与详细要求…")
        logEvent(String(format: String(localized: "AI 再审核日程开始：%@"), item.title))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: PythonRuntime.executable)
        p.arguments = [script.path, "--logs", logs?.path ?? "", "--report", scheduleReportURL.path,
                       "--summary", summaryPath, "--only-title", item.title,
                       "--only-source", item.source ?? "", "--recheck"]
        aiLookupProcess = p
        AutomationNotifier.shared.showAILookupRunning(title: item.title)
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try p.run(); p.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                DispatchQueue.main.async {
                    self.aiLookupItemID = nil
                    self.aiLookupProcess = nil
                    AutomationNotifier.shared.endAILookup()
                    self.reloadScheduleReport()
                    let updated = (self.scheduleReport?.pending.first {
                        $0.title == item.title && ($0.source ?? "") == (item.source ?? "")
                    }) ?? (self.scheduleReport?.skipped.first {
                        $0.title == item.title && ($0.source ?? "") == (item.source ?? "")
                    })
                    if let updated {
                        // The row's id may have changed when the review fixed
                        // the time; copy the confirmed time/place to the new
                        // id (or over the old default when the id is stable).
                        self.applyReviewedScheduleDraft(updated, previousID: item.id)
                    }
                    let hasRequirements = !(updated?.requirements ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let hasExtras = hasRequirements || updated?.suggestedLocation != item.suggestedLocation
                    if let direction = updated?.ai_direction, !direction.isEmpty {
                        self.aiLookupMessage = hasExtras
                            ? String(format: String(localized: "AI 已更新地点/详细要求，但仍未找到具体时间：%@"), direction)
                            : String(format: String(localized: "AI 未找到具体时间：%@"), direction)
                        AutomationNotifier.shared.showScheduleAIDirection(title: item.title, direction: direction)
                    } else if p.terminationStatus == 0 {
                        self.aiLookupMessage = String(localized: "AI 已重新审核时间、地点与详细要求，请确认。")
                    } else {
                        self.aiLookupMessage = String(format: String(localized: "AI 再审核失败：%@"), String(out.suffix(180)))
                        self.aiLookupNotice = self.aiLookupMessage
                    }
                    self.logEvent(self.aiLookupMessage)
                }
            } catch {
                DispatchQueue.main.async {
                    self.aiLookupItemID = nil
                    self.aiLookupProcess = nil
                    AutomationNotifier.shared.endAILookup()
                    self.aiLookupMessage = String(format: String(localized: "AI 再审核失败：%@"), error.localizedDescription)
                    self.aiLookupNotice = self.aiLookupMessage
                }
            }
        }
    }

    private func examLookupKey(_ exam: UpcomingExam) -> String { "exam:\(exam.id)" }

    /// Exam cards come from the calendar, not schedule_report.json.  The same
    /// schedule_ai_lookup.py review is run on a single item JSON, then the
    /// reviewed time/place/requirements are written back to the calendar event.
    func startExamAILookup(_ exam: UpcomingExam) {
        guard aiLookupItemID == nil else { return }
        guard requireDeepSeekKey(for: String(localized: "AI 再审核")) else { return }
        guard requireAIUsagePermit(for: String(localized: "AI 再审核")) else { return }
        guard !scheduleRunning else {
            aiLookupMessage = String(localized: "聊天日程提取正在运行，请稍后再试。")
            return
        }
        guard let script = PythonRuntime.script("schedule_ai_lookup.py", in: "Schedule") else {
            examAILookupMessages[exam.id] = String(localized: "找不到 AI 查找脚本。")
            return
        }
        let logs = chatLogsDirectory(for: nil)
        guard let startDate = exam.startDate, let endDate = exam.endDate, !exam.uid.isEmpty else {
            examAILookupMessages[exam.id] = String(localized: "重要事项缺少时间或日历标识，无法再审核。")
            return
        }

        let fm = FileManager.default
        let itemPath = NSTemporaryDirectory() + "al_exam_lookup_item.json"
        let resultPath = NSTemporaryDirectory() + "al_exam_lookup_result.json"
        let summaryPath = NSTemporaryDirectory() + "al_exam_lookup_summary.json"
        try? fm.removeItem(atPath: resultPath)
        try? fm.removeItem(atPath: summaryPath)

        let row = reportEntry(for: exam)
        var item: [String: Any] = [
            "title": exam.title,
            "calendar": exam.calendar,
            "start": exam.start,
            "end": exam.end,
            "location": exam.location,
            "uid": exam.uid,
            "source": row?.source ?? "",
            "reason": row?.reason ?? "",
            "evidence": row?.evidence ?? "",
            "notes": exam.notes,
            "requirements": exam.requirements.joined(separator: "\n")
        ]
        if exam.location.isEmpty, let known = row?.location ?? nil, !known.isEmpty {
            item["location"] = known
        }
        guard let itemData = try? JSONSerialization.data(withJSONObject: item) else {
            examAILookupMessages[exam.id] = String(localized: "无法构造重要事项再审核请求。")
            return
        }
        try? itemData.write(to: URL(fileURLWithPath: itemPath))

        let p = Process()
        p.executableURL = URL(fileURLWithPath: PythonRuntime.executable)
        p.arguments = [script.path, "--logs", logs?.path ?? "", "--report", scheduleReportURL.path,
                       "--summary", summaryPath, "--item-json", itemPath,
                       "--result-json", resultPath, "--recheck"]
        aiLookupProcess = p
        aiLookupItemID = examLookupKey(exam)
        aiLookupNotice = ""
        let progress = String(localized: "AI 正在重新核对时间、地点与详细要求…")
        aiLookupMessage = progress
        examAILookupMessages[exam.id] = progress
        logEvent(String(format: String(localized: "AI 再审核重要事项开始：%@"), exam.title))
        AutomationNotifier.shared.showAILookupRunning(title: exam.title)

        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try p.run()
                p.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                DispatchQueue.main.async {
                    self.aiLookupItemID = nil
                    self.aiLookupProcess = nil
                    AutomationNotifier.shared.endAILookup()
                    guard p.terminationStatus == 0,
                          let data = try? Data(contentsOf: URL(fileURLWithPath: resultPath)),
                          let updated = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                        let message = String(format: String(localized: "再审核失败：%@"), String(out.suffix(180)))
                        self.examAILookupMessages[exam.id] = message
                        self.aiLookupMessage = message
                        self.aiLookupNotice = message
                        self.logEvent(message)
                        return
                    }
                    self.applyExamLookupResult(updated, exam: exam,
                                               startDate: startDate, endDate: endDate)
                }
            } catch {
                DispatchQueue.main.async {
                    self.aiLookupItemID = nil
                    self.aiLookupProcess = nil
                    AutomationNotifier.shared.endAILookup()
                    let message = String(format: String(localized: "再审核失败：%@"), error.localizedDescription)
                    self.examAILookupMessages[exam.id] = message
                    self.aiLookupMessage = message
                    self.logEvent(message)
                }
            }
        }
    }

    private func applyExamLookupResult(_ updated: [String: Any],
                                       exam: UpcomingExam,
                                       startDate: Date,
                                       endDate: Date) {
        let rawLocation = (updated["location"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let location = rawLocation.isEmpty ? exam.location : rawLocation

        var requirements = exam.requirements
        let rawRequirements = (updated["requirements"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawRequirements.isEmpty {
            requirements = rawRequirements
                .components(separatedBy: .newlines)
                .map { line -> String in
                    var text = line.trimmingCharacters(in: .whitespaces)
                    while text.hasPrefix("•") || text.hasPrefix("-") {
                        text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
                    }
                    return text
                }
                .filter { !$0.isEmpty }
        }
        let direction = (updated["ai_direction"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var newStart = startDate
        var newEnd = endDate
        var timeChanged = false
        let startText = (updated["start"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let endText = (updated["end"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if updated["ai_resolved"] as? Bool == true,
           !startText.isEmpty, !endText.isEmpty,
           let parsedStart = HumanDate.parse(startText),
           let parsedEnd = HumanDate.parse(endText),
           parsedEnd > parsedStart {
            newStart = parsedStart
            newEnd = parsedEnd
            timeChanged = parsedStart != startDate || parsedEnd != endDate
        }

        let locationChanged = location != exam.location
        let requirementsChanged = requirements != exam.requirements
        guard timeChanged || locationChanged || requirementsChanged else {
            let message = direction.isEmpty
                ? String(localized: "AI 没有找到新的时间、地点或详细要求。")
                : String(format: String(localized: "AI 未找到具体时间：%@"), direction)
            examAILookupMessages[exam.id] = message
            aiLookupMessage = message
            logEvent(message)
            return
        }

        let notes = ScheduleNotes.merged(existing: exam.notes,
                                         requirements: requirements)
        CalendarService.shared.updateEvent(uid: exam.uid,
                                           title: exam.title,
                                           start: newStart,
                                           end: newEnd,
                                           location: location,
                                           notes: notes,
                                           allDay: timeChanged ? false : nil) { ok, error in
            if ok {
                let iso = DateFormatter()
                iso.locale = Locale(identifier: "en_US_POSIX")
                iso.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
                self.patchReportForExam(exam,
                                        location: location,
                                        requirements: requirements,
                                        start: timeChanged ? iso.string(from: newStart) : nil,
                                        end: timeChanged ? iso.string(from: newEnd) : nil)
                self.reloadUpcomingExams()
                self.reloadScheduleReport()
                var parts: [String] = []
                if timeChanged { parts.append(String(localized: "时间")) }
                if locationChanged { parts.append(String(localized: "地点")) }
                if requirementsChanged { parts.append(String(localized: "详细要求")) }
                let changedText = parts.isEmpty ? String(localized: "信息") : parts.joined(separator: String(localized: "、"))
                var message = direction.isEmpty
                    ? String(format: String(localized: "AI 已更新%@%@。"), exam.kind.title, changedText)
                    : String(format: String(localized: "AI 已更新%@%@，但仍未找到具体时间：%@"), exam.kind.title, changedText, direction)
                if location.isEmpty {
                    message += String(localized: "未找到地点。")
                }
                self.examAILookupMessages[exam.id] = message
                self.aiLookupMessage = message
                self.logEvent(message)
                AutomationNotifier.shared.showNotice(title: String(localized: "重要事项再审核"), body: message)
            } else {
                let message = String(format: String(localized: "更新日历失败：%@"), error ?? String(localized: "未知错误"))
                self.examAILookupMessages[exam.id] = message
                self.aiLookupMessage = message
                self.logEvent(message)
                AutomationNotifier.shared.showNotice(title: String(localized: "重要事项再审核"), body: message)
            }
        }
    }

    private func reportEntry(for exam: UpcomingExam) -> ScheduleEntry? {
        guard let report = scheduleReport else { return nil }
        let all = report.created + report.updated
            + (report.today ?? []) + (report.tomorrow ?? []) + (report.day_after ?? [])
            + report.pending + report.skipped
        let day = String(exam.start.prefix(10))
        return all.first {
            $0.title == exam.title && String(($0.start ?? "").prefix(10)) == day
        } ?? all.first { $0.title == exam.title }
    }

    private func patchReportForExam(_ exam: UpcomingExam,
                                    location: String,
                                    requirements: [String],
                                    start: String?,
                                    end: String?) {
        guard let data = try? Data(contentsOf: scheduleReportURL),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return
        }
        let lists = ["created", "updated", "pending", "skipped", "today", "tomorrow", "day_after"]
        var found = false
        for key in lists {
            guard var rows = root[key] as? [[String: Any]] else { continue }
            for index in rows.indices {
                guard let title = rows[index]["title"] as? String, title == exam.title else { continue }
                let rowStart = rows[index]["start"] as? String ?? ""
                if !rowStart.isEmpty, !exam.start.isEmpty,
                   String(rowStart.prefix(10)) != String(exam.start.prefix(10)) {
                    continue
                }
                rows[index]["location"] = location
                if !requirements.isEmpty {
                    rows[index]["requirements"] = requirements.joined(separator: "\n")
                }
                if let start { rows[index]["start"] = start }
                if let end { rows[index]["end"] = end }
                found = true
            }
            root[key] = rows
        }
        if !found, let start, let end {
            var rows = root["created"] as? [[String: Any]] ?? []
            var row: [String: Any] = [
                "title": exam.title,
                "calendar": exam.calendar,
                "start": start,
                "end": end,
                "location": location,
                "alarm_note": "AI 再审核"
            ]
            if !requirements.isEmpty {
                row["requirements"] = requirements.joined(separator: "\n")
            }
            rows.append(row)
            root["created"] = rows
        }
        if let out = try? JSONSerialization.data(withJSONObject: root,
                                                 options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: scheduleReportURL, options: .atomic)
        }
    }

    func retryIncompleteAutomation() {
        let site: Site = status?.site == "yuketang" ? .yuketang : (status?.site == "mooc" ? .mooc : (activeSite ?? selectedPlatform))
        AutomationNotifier.shared.dismissIncomplete()
        stopEverything()
        lastIncompleteKey = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.start(site: site)
        }
    }

    func skipIncompleteAutomation() {
        AutomationNotifier.shared.dismissIncomplete()
        lastIncompleteKey = ""
    }

    func startDiscussion() {
        guard requireDeepSeekKey(for: String(localized: "AI 讨论")) else { return }
        if isRunning {
            alertMessage = String(localized: "已有任务正在运行，请先停止或等待完成。")
            return
        }
        guard let course = course(for: .mooc) else {
            alertMessage = String(localized: "请先选择中国大学MOOC课程。")
            return
        }
        captureCourseWindowState()
        runningCourseName = course.name
        if moocUseSafari {
            AutomationNotifier.shared.begin(name: String(localized: "AI 讨论"), body: String(localized: "正在通过 Safari 执行 AI 讨论。"))
            send("discuss", items: [URLQueryItem(name: "course", value: course.url),
                                    URLQueryItem(name: "courseName", value: course.name),
                                    URLQueryItem(name: "scope", value: discussionScope.rawValue),
                                    URLQueryItem(name: "myName", value: discussionDisplayName),
                                    URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000)))])
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.refreshStatus() }
        } else {
            startDiscussionInApp(course)
        }
    }

    /// 应用内浏览器跑讨论：不打开、不激活 Safari。
    private func startDiscussionInApp(_ course: Course) {
        guard let script = discussionScriptURL() else {
            alertMessage = String(localized: "找不到 AI 讨论脚本。")
            return
        }
        discussionMode = true
        AutomationNotifier.shared.begin(name: String(localized: "AI 讨论"),
                                        body: String(localized: "正在应用内浏览器执行讨论，不打开 Safari。"))
        let runner = DiscussionInAppRunner { [weak self] code, tail in
            guard let self else { return }
            self.discussionMode = false
            self.discussionRunner = nil
            self.runningCourseName = nil
            AutomationNotifier.shared.end()
            self.reloadReport()
            self.refreshStatus()
            let detail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
            if code == 0 {
                self.logEvent(String(localized: "AI 讨论完成。"))
            } else if code == -2 {
                self.logEvent(String(localized: "AI 讨论已停止。"))
            } else {
                let message = detail.isEmpty
                    ? String(localized: "AI 讨论失败。")
                    : String(format: String(localized: "AI 讨论失败：%@"), String(detail.suffix(180)))
                self.alertMessage = message
                self.logEvent(message)
            }
        }
        discussionRunner = runner
        runner.start(scriptPath: script, courseURL: course.url, courseName: course.name,
                     scope: discussionScope.rawValue, myName: discussionDisplayName)
    }

    private func discussionScriptURL() -> URL? {
        let candidates: [URL] = [
            Bundle.main.resourceURL?.appendingPathComponent("discussion_agent.py"),
            URL(fileURLWithPath: AppPaths.projectDirectory + "/Scripts/Engine/discussion_agent.py"),
            URL(fileURLWithPath: NSHomeDirectory() + "/Applications/自动化指令引擎.app/Contents/Resources/discussion_agent.py")
        ].compactMap { $0 }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func confirmScheduleItem(_ item: ScheduleEntry, deadline: Bool, endDate: Date? = nil) {
        guard let script = PythonRuntime.script("schedule_confirm.py", in: "Schedule") else {
            scheduleMessage = String(localized: "找不到确认写入脚本。")
            return
        }
        let date = scheduleDraftDate(item)
        let category = scheduleDraftCategory(item)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let when = formatter.string(from: date)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: PythonRuntime.executable)
        var arguments = [script.path, deadline ? "deadline" : "event", category, item.title, when, item.source ?? "", item.title]
        arguments.append(!deadline && endDate != nil ? formatter.string(from: endDate!) : "")
        arguments.append(scheduleDraftLocation(item))
        arguments.append(item.requirements ?? "")
        p.arguments = arguments
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        scheduleRunning = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try p.run(); p.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                DispatchQueue.main.async {
                    self.scheduleRunning = false
                    if p.terminationStatus == 0 {
                        self.scheduleMessage = String(format: String(localized: "已确认并写入日历：%@"), item.title)
                        self.reloadScheduleReport()
                    } else {
                        self.scheduleMessage = String(format: String(localized: "写入失败：%@"), String(out.suffix(240)))
                    }
                }
            } catch {
                DispatchQueue.main.async { self.scheduleRunning = false; self.scheduleMessage = String(format: String(localized: "写入失败：%@"), error.localizedDescription) }
            }
        }
    }

    func removePendingSchedule(_ item: ScheduleEntry) {
        scheduleMessage = ""
        guard let data = try? Data(contentsOf: scheduleReportURL),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var pending = root["pending"] as? [[String: Any]] else {
            scheduleMessage = String(localized: "读取待确认失败。")
            return
        }
        let target = item.id
        pending.removeAll { row in
            let title = row["title"] as? String ?? ""
            let start = row["start"] as? String ?? ""
            let reason = row["reason"] as? String ?? ""
            let source = row["source"] as? String ?? ""
            return [title, start, reason, source].joined(separator: "|") == target
        }
        root["pending"] = pending
        guard let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
            scheduleMessage = String(localized: "保存待确认失败。")
            return
        }
        do {
            try out.write(to: scheduleReportURL, options: .atomic)
            scheduleDraftDates[item.id] = nil
            scheduleDraftEndDates[item.id] = nil
            scheduleDraftCategories[item.id] = nil
            scheduleDraftLocations[item.id] = nil
            // Remember the dismissal so the next nightly run does not put the
            // same pending item back.
            recordScheduleSuppression(title: item.title, start: item.start, calendar: item.calendar)
            reloadScheduleReport()
            // Silent: the row disappears from the report, no notice box.
            scheduleMessage = ""
        } catch {
            scheduleMessage = String(format: String(localized: "移除失败：%@"), error.localizedDescription)
        }
    }

    func recordScheduleSuppression(title: String, start: String?, calendar: String?) {
        guard let script = PythonRuntime.script("schedule_edit.py", in: "Schedule") else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: PythonRuntime.executable)
        p.arguments = [script.path, "suppress", title, start ?? "", calendar ?? ""]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        DispatchQueue.global(qos: .utility).async {
            try? p.run()
            p.waitUntilExit()
        }
    }

    func openDiscussionReport() {
        if discussionReportExists { NSWorkspace.shared.open(discussionReportURL) }
    }

    func cardTint(_ fallback: Color, key: String) -> Color {
        guard let raw = cardColors[key], let palette = CardPalette.stored(raw) else { return fallback }
        return palette.color
    }

    func cardIcon(_ fallback: String, key: String) -> String {
        cardIcons[key] ?? fallback
    }

    func setCardColor(_ palette: CardPalette, key: String) {
        var updated = cardColors
        updated[key] = palette.rawValue
        cardColors = updated
    }

    func setCardIcon(_ symbol: String, key: String) {
        var updated = cardIcons
        updated[key] = symbol
        cardIcons = updated
    }

    func reloadReport() {
        reportText = (try? String(contentsOf: discussionReportURL, encoding: .utf8)) ?? ""
    }

    var scheduleReportURL: URL {
        URL(fileURLWithPath: AppPaths.dataDirectory + "/schedule_report.json")
    }

    var scheduleVoluntaryEntries: [ScheduleEntry] {
        (scheduleReport?.skipped ?? []).filter(\.isVoluntaryEntry)
    }

    /// 进入看板 / 自动刷新：重读报告文件与系统日历，并刷新重要事项。
    /// 日程建议由 `reloadLiveScheduleEntries` 的自动规则决定是否更新。
    func refreshScheduleBoard() {
        reloadScheduleReport()
        reloadLiveScheduleEntries()
        reloadUpcomingExams()
    }

    /// 工具栏刷新键：手动重读报告、系统日历和重要事项，并要求最新 AI 建议。
    /// 到达每日用量上限时会先弹原生确认框，点「仍要运行」才会继续请求。
    func manualRefreshScheduleBoard() {
        reloadScheduleReport()
        reloadLiveScheduleEntries(adviceForce: true, adviceInteractive: true)
        reloadUpcomingExams()
    }

    /// 自动刷新：系统日历变化、App 回到前台、或每分钟执行一次。
    /// 即使当前不在日程页面也要读取，因为截止通知和逾期标题不依赖页面。
    /// 静默进行：报告文件没变就不重新解码，也不会反复弹失败通知。
    func refreshScheduleBoardLive() {
        syncAIUsageSnapshot()
        reloadScheduleReportIfChanged()
        reloadLiveScheduleEntries()
    }

    /// 各 Python 自动化也会写 AI 用量台账；每分钟刷新时同步一次，
    /// 既让设置页的「今日用量」跟上，也刷新小组件的每日限额状态。
    private func syncAIUsageSnapshot() {
        let latest = AIUsageLedger.today()
        if latest.requests != aiUsage.requests || latest.totalTokens != aiUsage.totalTokens {
            aiUsage = latest
        }
        syncWidgetAIControl()
    }

    /// One-time cleanup of old event notes written by earlier versions.
    /// Fingerprints/course markers move to the event URL, reminders stay in
    /// the real alarms, and only 详细要求 + 原文出处 remain in the note.
    func startNoteCleanupIfNeeded() {
        let key = "native_eventNotesCleanupV1"
        guard !defaults.bool(forKey: key), noteCleanupProcess == nil, !notesCleanupRunning else { return }
        guard !scheduleRunning, !courseImportRunning else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                self?.startNoteCleanupIfNeeded()
            }
            return
        }
        guard let script = PythonRuntime.script("clean_event_notes.py", in: "Schedule") else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: PythonRuntime.executable)
        p.arguments = [script.path, "--json"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self else { return }
                self.noteCleanupProcess = nil
                self.notesCleanupRunning = false
                if proc.terminationStatus == 0 {
                    self.defaults.set(true, forKey: key)
                    self.logEvent(String(localized: "已清理日程备注中的旧格式元数据。"))
                }
            }
        }
        do {
            notesCleanupRunning = true
            try p.run()
            noteCleanupProcess = p
        } catch {
            notesCleanupRunning = false
            logEvent(String(format: String(localized: "清理日程备注失败：%@"), error.localizedDescription))
        }
    }

    private func startScheduleLiveRefresh() {
        scheduleLiveTimer?.invalidate()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshScheduleBoardLive() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        scheduleLiveTimer = timer
        scheduleActivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshScheduleBoardLive() }
            }
        startAdviceRecoveryObservers()
    }

    /// 网络恢复或电脑从睡眠 / 锁屏回来时，不能等 5 分钟的失败冷却，
    /// 也不能等下一个 30 分钟时间桶：立刻清掉重试门槛并重新请求。
    /// 旧逻辑只靠 60 秒定时器和 WidgetKit 自己的时间线，网络刚恢复时
    /// 主 App 被失败签名挡住、小组件被系统压到半小时后才重试，用户会
    /// 在中午看到前一夜的建议。
    private func startAdviceRecoveryObservers() {
        if adviceNetworkMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let satisfied = path.status == .satisfied
                DispatchQueue.main.async {
                    guard let self else { return }
                    let wasSatisfied = self.adviceNetworkWasSatisfied
                    self.adviceNetworkWasSatisfied = satisfied
                    if satisfied, wasSatisfied == false {
                        self.retryAdviceAfterConnectivityRecovery()
                    }
                }
            }
            monitor.start(queue: DispatchQueue(label: "com.automationcommands.advice-network"))
            adviceNetworkMonitor = monitor
        }
        if adviceWakeObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
                let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.retryAdviceAfterConnectivityRecovery() }
                }
                adviceWakeObservers.append(observer)
            }
        }
    }

    private func retryAdviceAfterConnectivityRecovery() {
        refreshScheduleBoardLive()
        // 「降低 AI 调用次数」时不能每次联网/唤醒都强行刷新，
        // 由 3 小时时间桶和最后生成时间共同限流。
        if !aiReducedFrequency {
            refreshAIAdviceIfNeeded(force: true, allowOutsideBoard: true)
        }
    }

    /// 直接从系统日历读日程快照。窗口覆盖“过去 7 天 00:00 → 未来 60 天”
    /// （过去 7 天供 AI「建议」分析使用；完结标记只列未来 DDL）；
    /// 报告里若还有更远的「已创建/已更新」日程，就再延到它们之后，
    /// 保证看板会显示的每一条都能在日历里核对到。
    func reloadLiveScheduleEntries(adviceForce: Bool = false,
                                   adviceInteractive: Bool = false) {
        guard !liveScheduleLoading else { return }
        liveScheduleLoading = true
        let calendar = Calendar.current
        let now = Date()
        let todayStart = calendar.startOfDay(for: now)
        let from = calendar.date(byAdding: .day, value: -7, to: todayStart) ?? now
        var to = calendar.date(byAdding: .day, value: 60, to: todayStart)
            ?? now.addingTimeInterval(60 * 86_400)
        let extras = (scheduleReport?.created ?? []) + (scheduleReport?.updated ?? [])
        if let latest = extras.compactMap({ $0.endDate ?? $0.startDate }).max(),
           latest > to {
            // 一年以外的事件只在“报告里还有”时保留，避免为了极远的一条
            // 日程去读好几年的事件。
            let cap = calendar.date(byAdding: .day, value: 365, to: now) ?? latest
            to = min(latest.addingTimeInterval(86_400), cap)
        }
        let calendars = Set(scheduleCategoryRules.map(\.calendar)).sorted()
        CalendarService.shared.listEvents(from: from, to: to, calendarTitles: calendars) { [weak self] events, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.liveScheduleLoading = false
                if let error {
                    // 读取失败时保留上一次成功的快照，看板至少还能显示原有内容；
                    // 只在错误内容变化时提示一次，避免自动刷新反复弹通知。
                    if error != self.liveScheduleError {
                        self.liveScheduleError = error
                        if self.selection == .schedule || self.selection == .scheduleReport {
                            AutomationNotifier.shared.showNotice(
                                title: String(localized: "日程看板"), body: error)
                        }
                    }
                    self.finishLiveScheduleWaiters()
                    return
                }
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = .current
                formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
                self.liveScheduleEntries = events.map { event in
                    var entry = ScheduleEntry(calendarEvent: event,
                                              start: formatter.string(from: event.start),
                                              end: formatter.string(from: event.end))
                    // 报告里的 calendar 字段是逻辑类别（课程与考试 / 作业 / 个人），
                    // 系统日历名只是设置项的实现细节，这里保持一致。
                    entry.calendar = self.scheduleLogicalCategory(entry.calendar)
                    return entry
                }
                self.prunePendingOverdueCompletions()
                self.liveScheduleError = nil
                self.liveScheduleWindowEnd = to
                self.liveScheduleUpdatedAt = Date()
                self.syncDDLStatusTitles()
                self.syncWidgetDeadlineSnapshot()
                self.refreshAIAdviceIfNeeded(force: adviceForce,
                                             allowOutsideBoard: true,
                                             interactive: adviceInteractive)
                self.scheduleDeadlineNotifications()
                self.finishLiveScheduleWaiters()
            }
        }
    }

    /// 供 Siri 等需要明确结果的后台调用等待日历快照刷新完成。
    func reloadLiveScheduleEntriesAndWait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            liveScheduleWaiters.append(continuation)
            reloadLiveScheduleEntries()
        }
    }

    private func finishLiveScheduleWaiters() {
        guard !liveScheduleWaiters.isEmpty else { return }
        let waiters = liveScheduleWaiters
        liveScheduleWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    /// 「概述」的数据源：读到系统日历后，日历就是唯一的来源。报告里的
    /// 「已创建/已更新」也只有在日历里还找得到时才显示（窗口内由日历快照
    /// 提供，窗口外的极远条目才直接沿用报告），所以日历里删掉或改期的
    /// 旧条目不会继续挂在看板上。读不到日历时仍用报告兜底。
    var scheduleBoardEntries: [ScheduleEntry] {
        let report = scheduleReport
        let base: [ScheduleEntry]
        if liveScheduleUpdatedAt != nil {
            let windowEnd = liveScheduleWindowEnd ?? .distantPast
            let farExtras = ((report?.created ?? []) + (report?.updated ?? []))
                .filter { item in
                    guard let date = item.startDate ?? item.endDate else { return false }
                    return date > windowEnd
                }
            base = liveScheduleEntries + farExtras
        } else {
            base = (report?.today ?? []) + (report?.tomorrow ?? [])
                + (report?.day_after ?? []) + (report?.created ?? []) + (report?.updated ?? [])
        }
        var seen = Set<String>()
        var result: [ScheduleEntry] = []
        for item in base {
            var keys = ["day:\(item.dayDedupKey)"]
            if let uid = item.uid, !uid.isEmpty { keys.append("uid:\(uid)") }
            guard !keys.contains(where: seen.contains) else { continue }
            keys.forEach { seen.insert($0) }
            result.append(item)
        }
        return result
    }

    /// 大号桌面小组件显示「截止事项倒计时」卡片里的前三条 DDL，顺序和卡片完全一致。
    private func syncWidgetDeadlineSnapshot() {
        let rows = scheduleDeadlineEntries(from: scheduleBoardEntries).prefix(3)
        let items = rows.map { item in
            let deadline = item.end ?? item.start ?? ""
            return AIWidgetDeadlineItem(
                title: item.deadlineDisplayTitle,
                deadline: deadline,
                timeText: HumanDate.range(start: item.start, end: item.end),
                isCompleted: isScheduleCompleted(item)
            )
        }
        if AIAdviceCache.writeWidgetDeadlinesIfChanged(items) {
            WidgetCenter.shared.reloadTimelines(ofKind: AIAdviceCache.widgetKind)
            WidgetCenter.shared.reloadTimelines(ofKind: AIAdviceCache.deadlineWidgetKind)
        }
    }

    func reloadScheduleReport() {
        do {
            let data = try Data(contentsOf: scheduleReportURL)
            lastScheduleReportData = data
            let decoded = try JSONDecoder().decode(ScheduleReport.self, from: data)
            scheduleReport = nil
            scheduleReport = decoded
        } catch {
            lastScheduleReportData = nil
            scheduleReport = nil
            AutomationNotifier.shared.showNotice(
                title: String(localized: "日程看板"),
                body: String(format: String(localized: "刷新日程看板失败：%@"), error.localizedDescription))
        }
        syncScheduleDrafts()
        syncWidgetDeadlineSnapshot()
    }

    /// 自动刷新用：文件没改动就不重新解码，避免每分钟无条件刷新界面。
    private func reloadScheduleReportIfChanged() {
        guard let data = try? Data(contentsOf: scheduleReportURL),
              data != lastScheduleReportData else { return }
        lastScheduleReportData = data
        guard let decoded = try? JSONDecoder().decode(ScheduleReport.self, from: data) else { return }
        scheduleReport = nil
        scheduleReport = decoded
        syncScheduleDrafts()
        syncWidgetDeadlineSnapshot()
    }

    /// AI 再审核完成后，把确认好的时间直接写进看板草稿。
    /// 有些行（例如只补了截止时刻的 DDL）id 不会变，syncScheduleDrafts 的
    /// “已有草稿不覆盖”会保留旧默认值，所以这里显式覆盖一次。
    private func applyReviewedScheduleDraft(_ item: ScheduleEntry, previousID: String) {
        if previousID != item.id {
            scheduleDraftDates[previousID] = nil
            scheduleDraftEndDates[previousID] = nil
            scheduleDraftCategories[previousID] = nil
            scheduleDraftLocations[previousID] = nil
        }
        // The place/category can improve even when the time is still open.
        if let calendar = item.calendar, !calendar.isEmpty {
            scheduleDraftCategories[item.id] = calendar
        }
        scheduleDraftLocations[item.id] = item.suggestedLocation
        guard let start = parseScheduleDate(item.start) ?? parseScheduleDate(item.end) else { return }
        let end = parseScheduleDate(item.end)
            ?? Calendar.current.date(byAdding: .hour, value: 2, to: start) ?? start
        scheduleDraftDates[item.id] = item.isDeadlineLike
            ? (parseScheduleDate(item.end) ?? start) : start
        scheduleDraftEndDates[item.id] = end
    }

    /// 依据最新报告初始化待确认/需报名行的时间、日历和地点草稿。
    private func syncScheduleDrafts() {
        for item in (scheduleReport?.pending ?? []) + (scheduleReport?.skipped ?? []) {
            if item.ai_resolved == true,
               let start = parseScheduleDate(item.start) ?? parseScheduleDate(item.end) {
                let end = parseScheduleDate(item.end) ?? Calendar.current.date(byAdding: .hour, value: 2, to: start) ?? start
                scheduleDraftDates[item.id] = item.isDeadlineLike ? (parseScheduleDate(item.end) ?? start) : start
                scheduleDraftEndDates[item.id] = end
            }
            if scheduleDraftDates[item.id] == nil {
                let preferred = item.isDeadlineLike
                    ? (parseScheduleDate(item.end) ?? parseScheduleDate(item.start))
                    : (parseScheduleDate(item.start) ?? parseScheduleDate(item.end))
                if let known = preferred {
                    scheduleDraftDates[item.id] = known
                } else {
                    let base = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date())) ?? Date()
                    scheduleDraftDates[item.id] = Calendar.current.date(byAdding: .hour, value: item.isDeadlineLike ? 20 : 9, to: base) ?? base
                }
            }
            if scheduleDraftEndDates[item.id] == nil {
                let start = scheduleDraftDates[item.id] ?? Date()
                scheduleDraftEndDates[item.id] = parseScheduleDate(item.end) ?? Calendar.current.date(byAdding: .hour, value: 2, to: start) ?? start
            }
            if scheduleDraftCategories[item.id] == nil {
                scheduleDraftCategories[item.id] = item.calendar ?? "个人"
            }
            if scheduleDraftLocations[item.id] == nil {
                scheduleDraftLocations[item.id] = item.suggestedLocation
            }
        }
        let visibleIDs = Set(((scheduleReport?.pending ?? []) + (scheduleReport?.skipped ?? [])).map(\.id))
        scheduleDraftLocations = scheduleDraftLocations.filter { visibleIDs.contains($0.key) }
    }

    func reloadUpcomingExams() {
        let now = Date()
        let horizon = now.addingTimeInterval(21 * 24 * 60 * 60)
        upcomingExamsLoading = true
        upcomingExamsError = nil
        // Important matters can live in any of the user's schedule calendars:
        // course exams in 课程与考试, meetings/trips in 个人, etc.
        let calendars = Set(scheduleCategoryRules.map(\.calendar)).sorted()
        CalendarService.shared.listEvents(from: now.addingTimeInterval(-6 * 3600),
                                          to: horizon,
                                          calendarTitles: calendars) { [weak self] events, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.upcomingExamsLoading = false
                if let error {
                    self.upcomingExams = []
                    self.upcomingExamsError = error
                    return
                }
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = .current
                formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
                var seen = Set<String>()
                var matters: [UpcomingExam] = []
                for event in events {
                    guard let kind = ImportantMatterKind.classify(event.title) else { continue }
                    let start = formatter.string(from: event.start)
                    let end = formatter.string(from: event.end)
                    let key = event.uid.isEmpty ? "\(event.title)|\(start)" : "\(event.uid)|\(start)"
                    guard seen.insert(key).inserted else { continue }
                    matters.append(UpcomingExam(id: key, uid: event.uid, kind: kind,
                                                title: event.title,
                                                calendar: event.calendar, start: start, end: end,
                                                location: event.location, notes: event.notes))
                }
                matters.sort { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }
                self.upcomingExams = matters
                self.upcomingExamsError = nil
            }
        }
    }

    private var adviceCacheURL: URL {
        URL(fileURLWithPath: AppPaths.dataDirectory + "/ai_advice.json")
    }

    private func loadAdviceCache() {
        if let data = try? Data(contentsOf: adviceCacheURL),
           let cached = try? JSONDecoder().decode(AIAdviceContent.self, from: data) {
            adviceContent = cached
        }
        // 把可静默读取的 API key 同步给桌面小组件；App 退出后小组件也能
        // 按当前时间自行重新生成建议。读不到时不弹框，也不删除旧文件。
        if hasDeepSeekKey {
            DispatchQueue.global(qos: .utility).async {
                _ = KeychainStore.readSilently()
            }
        }
        // 桌面小组件读的是 Application Support 里的镜像；启动时对齐一次，
        // 避免旧版本留下的看板缓存和小组件内容不一致。
        if AIAdviceCache.syncWidgetSnapshotFromSource() {
            WidgetCenter.shared.reloadTimelines(ofKind: AIAdviceCache.widgetKind)
        }
    }

    // MARK: - 自动「建议」AI 分析

    /// 自动分析采集的日程窗口：过去 7 天到未来 7 天。
    private func adviceCandidates() -> [ScheduleEntry] {
        let window = ScheduleWindow.advice()
        return scheduleBoardEntries.filter { item in
            guard let start = item.startDate else { return false }
            let end = item.endDate ?? start
            guard end >= window.start, start < window.end else { return false }
            // 已勾选完成的 DDL 不再进入建议上下文。
            if item.isDeadlineSchedule && isScheduleCompleted(item) { return false }
            return true
        }.sorted { lhs, rhs in
            let l = lhs.startDate ?? .distantFuture
            let r = rhs.startDate ?? .distantFuture
            if l == r { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
            return l < r
        }
    }

    /// 桌面小组件在 App 完全退出后仍要能按当前时间重新生成建议，因此这里
    /// 保存完整日程上下文（不含 API key）和可选的 SF Symbols 清单。
    /// 已完成的 DDL 不写入；小组件会用与主 App 相同的 7 天窗口和签名规则筛选。
    private func syncWidgetAdviceInput() {
        let source = scheduleBoardEntries.filter { item in
            !(item.isDeadlineSchedule && isScheduleCompleted(item))
        }.sorted { lhs, rhs in
            let l = lhs.startDate ?? .distantFuture
            let r = rhs.startDate ?? .distantFuture
            if l == r { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
            return l < r
        }
        let fingerprint = source.map { item in
            [item.scheduleKey, item.title, item.start ?? "", item.end ?? "",
             item.calendar ?? "", item.suggestedLocation,
             item.isDeadlineSchedule ? "ddl" : "event"].joined(separator: AIAdviceWidgetSupport.separator)
        }.joined(separator: "\n")
        guard fingerprint != widgetAdviceInputSignature
                || !FileManager.default.fileExists(atPath: AIAdviceCache.widgetAdviceInputURL.path) else {
            return
        }
        let input = AIWidgetAdviceInput(
            version: AIAdviceWidgetSupport.currentVersion,
            generatedAt: adviceISOString(Date()),
            entries: source.map { item in
                AIWidgetAdviceEntry(scheduleKey: item.scheduleKey,
                                    title: item.title,
                                    start: item.start ?? "",
                                    end: item.end ?? "",
                                    calendar: item.calendar ?? "",
                                    location: item.suggestedLocation,
                                    isDeadline: item.isDeadlineSchedule)
            },
            symbolPrompt: adviceSymbolPrompt,
            symbolNames: Array(adviceSymbolNames))
        if AIAdviceCache.writeWidgetAdviceInput(input) {
            widgetAdviceInputSignature = fingerprint
        }
    }

    /// 建议会随具体时刻变化。普通模式按 30 分钟分桶缓存，
    /// 「降低 AI 调用次数」开启后按 3 小时分桶，并在生成时间上再做一次 3 小时限流。
    private func adviceTimeBucket(_ date: Date) -> String {
        // 普通模式 30 分钟一个桶；「降低 AI 调用次数」开启后改为 3 小时一个桶，
        // 桌面小组件的签名也使用同一个函数，避免两边对「是否最新」判断不一致。
        AIAdviceWidgetSupport.timeBucket(date, reducedFrequency: aiReducedFrequency)
    }

    private func adviceSignature(for entries: [ScheduleEntry], now: Date = Date()) -> String {
        let window = ScheduleWindow.advice()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        var lines = ["\(formatter.string(from: window.start))|\(formatter.string(from: window.end))|\(adviceTimeBucket(now))"]
        lines.append(contentsOf: entries.map { item in
            return [item.scheduleKey, item.title, item.start ?? "", item.end ?? "",
                    item.calendar ?? "", item.suggestedLocation,
                    item.isDeadlineSchedule ? "ddl" : "event"].joined(separator: "\u{1f}")
        })
        return lines.joined(separator: "\n")
    }

    private func adviceContext(_ entries: [ScheduleEntry], now: Date) -> String {
        guard !entries.isEmpty else { return "（窗口内没有日程）" }
        return entries.map { item in
            let start = item.startDate ?? now
            let end = item.endDate ?? start
            var tags: [String] = []
            if end < now {
                tags.append(item.isDeadlineSchedule ? "已逾期" : "已结束")
            } else if start <= now {
                tags.append("进行中")
            } else {
                tags.append("即将")
            }
            if item.isDeadlineSchedule { tags.append("DDL") }
            if let calendar = item.calendar, !calendar.isEmpty { tags.append(calendar) }
            let location = item.suggestedLocation
            let suffix = location.isEmpty ? "" : " 地点：\(location)"
            return "- \(HumanDate.range(start: item.start, end: item.end)) \(item.title)（\(tags.joined(separator: "，"))）\(suffix)"
        }.joined(separator: "\n")
    }

    /// 复用卡片图标选择器里的 500 个常用 SF Symbols，作为模型选图标的候选集。
    private var adviceSymbolPrompt: String {
        CardSymbolCatalog.groups.map { category, names in
            "\(category.title)：\(names.joined(separator: "、"))"
        }.joined(separator: "\n")
    }

    private var adviceSymbolNames: Set<String> {
        Set(CardSymbolCatalog.items.map(\.name))
    }

    /// 看板刷新时自动调用；有缓存且日程窗口与时间分桶一致时不重复请求。
    /// `completion` 供 Siri 工具等待最终结果；`allowOutsideBoard` 让后台请求
    /// 不依赖用户当前是否正停在「日程看板 › 概述」。
    func refreshAIAdviceIfNeeded(force: Bool = false,
                                 allowOutsideBoard: Bool = false,
                                 allowKeychainPrompt: Bool = true,
                                 interactive: Bool = false,
                                 completion: ((AIAdviceContent?, String?) -> Void)? = nil) {
        if let completion { adviceCompletionWaiters.append(completion) }
        if force { adviceKeyRetryAfter = nil }
        guard !adviceLoading else { return }
        guard allowOutsideBoard || selection == .scheduleReport else {
            finishAdviceWaiters(content: adviceContent, error: adviceError)
            return
        }
        guard allowOutsideBoard || scheduleReportCategory == "overview" else {
            finishAdviceWaiters(content: adviceContent, error: adviceError)
            return
        }
        guard liveScheduleUpdatedAt != nil else {
            finishAdviceWaiters(content: adviceContent, error: adviceError)
            return
        }
        let now = Date()
        let candidates = adviceCandidates()
        syncWidgetAdviceInput()
        let signature = adviceSignature(for: candidates, now: now)
        if !force, let content = adviceContent, content.windowSignature == signature {
            finishAdviceWaiters(content: content, error: nil)
            return
        }
        if !force, let failed = adviceFailedSignature, failed == signature,
           let at = adviceFailedAt, Date().timeIntervalSince(at) < 300 {
            finishAdviceWaiters(content: adviceContent, error: adviceError)
            return
        }
        if !force, let retryAfter = adviceKeyRetryAfter, Date() < retryAfter {
            finishAdviceWaiters(content: adviceContent, error: adviceError)
            return
        }
        if aiDisabled {
            finishAdviceWaiters(content: adviceContent,
                                error: String(localized: "AI 功能已禁用"))
            return
        }
        if aiReducedFrequency, !force {
            // 低调用模式：从最后一次成功生成算起，至少间隔 3 小时才再请求。
            // 只在联网并且系统唤醒（定时器 / 唤醒观察者）时运行。
            if let generatedAt = adviceContent?.generatedAt,
               let generated = AIAdviceWidgetSupport.parseDate(generatedAt),
               now.timeIntervalSince(generated) < AIAdviceWidgetSupport.reducedFrequencyInterval {
                finishAdviceWaiters(content: adviceContent, error: nil)
                return
            }
            if adviceNetworkWasSatisfied == false {
                finishAdviceWaiters(content: adviceContent, error: adviceError)
                return
            }
        }
        if aiDailyLimitReached {
            guard interactive, requireAIUsagePermit(for: String(localized: "日程建议")) else {
                finishAdviceWaiters(content: adviceContent, error: adviceError)
                return
            }
        }
        adviceLoading = true
        adviceError = nil
        // 首次自动分析可以弹出一次钥匙串授权（后台线程，不阻塞看板）；
        // 授权成功后钥匙串读取结果会缓存在内存里，之后更新不再弹。
        let promptForKeychain = allowKeychainPrompt
            && !didPromptForKeychainForAdvice
            && hasDeepSeekKey && NSApp.isActive
        if promptForKeychain { didPromptForKeychainForAdvice = true }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let key = (promptForKeychain ? KeychainStore.read()
                                         : KeychainStore.readSilently()) ?? ""
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard !key.isEmpty else {
                    self.adviceLoading = false
                    self.adviceError = self.hasDeepSeekKey
                        ? String(localized: "无法读取已保存的 DeepSeek API Key，请到“设置 → AI”重新授权一次。")
                        : String(localized: "请先在“设置…”中配置 DeepSeek API Key。")
                    if promptForKeychain || !self.hasDeepSeekKey {
                        self.adviceFailedSignature = signature
                        self.adviceFailedAt = Date()
                    }
                    // 没有 key 才锁一小时；有 key 只是本次没授权的话，
                    // 后续会静默重试，不会在这里反复弹授权框。
                    if !self.hasDeepSeekKey {
                        self.adviceKeyRetryAfter = Date().addingTimeInterval(3600)
                    }
                    self.finishAdviceWaiters(content: nil, error: self.adviceError)
                    return
                }
                self.requestAdviceSuggestions(key: key, candidates: candidates,
                                              signature: signature, now: now)
            }
        }
    }

    private func adviceISOString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: date)
    }

    private func requestAdviceSuggestions(key: String, candidates: [ScheduleEntry],
                                          signature: String, now: Date) {
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "zh_CN")
        timeFormatter.dateFormat = "yyyy年M月d日 EEEE HH:mm"
        let prompt = """
        你是校园日程与行动规划助手。当前的具体时刻：\(timeFormatter.string(from: now))。
        下面是用户日历中过去 7 天到未来 7 天（含今天）的日程，按时间排序；已完成的 DDL 已排除。过去已经结束的日程只作为背景参考。
        \(adviceContext(candidates, now: now))

        请结合当前的具体时刻和这些日程，给出当下最值得马上做的三件具体事情。它们必须是马上可以执行的具体行动，不是日程条目；不要只是重复日程标题。
        要求：
        1. 结合现在是星期几、几点几分判断此刻适合做什么（例如深夜优先安排能立刻收尾、不影响休息的事）；
        2. 优先考虑即将截止或已经逾期的作业/DDL、接下来几小时内的课程/考试/会议，以及需要现在准备的复习或整理；
        3. 必须把当前最重要、最紧急、最应该马上做的一件事放在第一条；第二、三条按紧迫程度递减排列（小号桌面小组件只显示第一条，看板也按这个顺序显示）；
        4. 每条说明“做什么、做到什么程度”，不超过 40 个汉字；
        5. 为每条建议从下面的 SF Symbols 清单中选一个最能表达意思的图标，symbol 必须原样复制清单中的名称；
        6. 只输出严格 JSON，不要 Markdown，不要解释：
        {"suggestions":[{"text":"...","symbol":"..."},...]}
        【可选 SF Symbols（共 \(CardSymbolCatalog.items.count) 个）】
        \(adviceSymbolPrompt)
        """
        guard let url = URL(string: "https://api.deepseek.com/chat/completions") else {
            finishAdviceRequestFailure(String(localized: "AI 接口地址无效"), signature: signature)
            return
        }
        let body: [String: Any] = [
            "model": "deepseek-chat",
            "messages": [["role": "user", "content": prompt]],
            "max_tokens": 500,
            "temperature": 0.4,
            "response_format": ["type": "json_object"]
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else {
            finishAdviceRequestFailure(String(localized: "无法构造 AI 请求"), signature: signature)
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = payload
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.finishAdviceRequestFailure(
                        String(format: String(localized: "AI 请求失败：%@"), error.localizedDescription),
                        signature: signature)
                    return
                }
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    self.finishAdviceRequestFailure(
                        String(format: String(localized: "AI 请求失败：HTTP %lld"), http.statusCode),
                        signature: signature)
                    return
                }
                guard let data,
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.finishAdviceRequestFailure(String(localized: "AI 返回格式无法解析"),
                                                    signature: signature)
                    return
                }
                if let usage = root["usage"] as? [String: Any] {
                    AIUsageLedger.record(source: "advice",
                                         model: root["model"] as? String ?? "deepseek-chat",
                                         usage: usage)
                    self.aiUsage = AIUsageLedger.today()
                    self.syncWidgetAIControl()
                }
                guard let choices = root["choices"] as? [[String: Any]],
                      let message = choices.first?["message"] as? [String: Any],
                      let raw = message["content"] as? String else {
                    self.finishAdviceRequestFailure(String(localized: "AI 返回格式无法解析"),
                                                    signature: signature)
                    return
                }
                var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                cleaned = cleaned.replacingOccurrences(of: "^```(?:json)?\\s*", with: "",
                                                       options: .regularExpression)
                cleaned = cleaned.replacingOccurrences(of: "\\s*```$", with: "",
                                                       options: .regularExpression)
                guard let contentData = cleaned.data(using: .utf8),
                      let reply = try? JSONDecoder().decode(AIAdvicePayload.self, from: contentData) else {
                    self.finishAdviceRequestFailure(String(localized: "AI 返回的建议无法解析"),
                                                    signature: signature)
                    return
                }
                let allowedSymbols = self.adviceSymbolNames
                var suggestions: [AIAdviceSuggestion] = []
                var seen = Set<String>()
                for item in reply.suggestions {
                    guard suggestions.count < 3 else { break }
                    let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, seen.insert(text).inserted else { continue }
                    let rawSymbol = item.symbol.trimmingCharacters(in: .whitespacesAndNewlines)
                    let lowercased = rawSymbol.lowercased()
                    let symbol: String
                    if allowedSymbols.contains(rawSymbol) {
                        symbol = rawSymbol
                    } else if allowedSymbols.contains(lowercased) {
                        symbol = lowercased
                    } else {
                        symbol = "sparkles"
                    }
                    suggestions.append(AIAdviceSuggestion(text: text, symbol: symbol))
                }
                guard !suggestions.isEmpty else {
                    self.finishAdviceRequestFailure(String(localized: "AI 没有给出有效建议"),
                                                    signature: signature)
                    return
                }
                let content = AIAdviceContent(suggestions: suggestions,
                                              generatedAt: self.adviceISOString(Date()),
                                              windowSignature: signature)
                self.adviceLoading = false
                self.adviceError = nil
                self.adviceContent = content
                self.saveAdviceContent(content)
                self.adviceFailedSignature = nil
                self.adviceFailedAt = nil
                self.adviceKeyRetryAfter = nil
                self.finishAdviceWaiters(content: content, error: nil)
            }
        }.resume()
    }

    private func finishAdviceRequestFailure(_ message: String, signature: String) {
        adviceLoading = false
        adviceError = message
        adviceFailedSignature = signature
        adviceFailedAt = Date()
        finishAdviceWaiters(content: nil, error: message)
    }

    private func finishAdviceWaiters(content: AIAdviceContent?, error: String?) {
        guard !adviceCompletionWaiters.isEmpty else { return }
        let waiters = adviceCompletionWaiters
        adviceCompletionWaiters.removeAll()
        for waiter in waiters { waiter(content, error) }
    }

    /// Siri 读取「当下建议」。先刷新日历快照，再复用看板的缓存签名判断：
    /// 日程或 30 分钟时间桶没变就直接返回，变了才请 AI 重新生成。
    /// 生成失败时回退到上一次保存的建议，并明确标记为较旧。
    func adviceForSiri() async -> (content: AIAdviceContent?, error: String?, isStale: Bool) {
        let cached = adviceContent ?? AIAdviceCache.loadSource()
        await reloadLiveScheduleEntriesAndWait()
        guard liveScheduleUpdatedAt != nil else {
            let message = liveScheduleError
                ?? String(localized: "无法读取系统日历，请先允许“自动化指令”访问日历。")
            return (cached, message, cached != nil)
        }
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<(AIAdviceContent?, String?), Never>) in
            refreshAIAdviceIfNeeded(allowOutsideBoard: true,
                                    allowKeychainPrompt: false) { content, error in
                continuation.resume(returning: (content, error))
            }
        }
        if let content = result.0 {
            return (content, nil, false)
        }
        if let cached {
            return (cached, result.1, true)
        }
        return (nil, result.1 ?? String(localized: "还没有当下建议。请打开“自动化指令”的日程看板后再试。"), false)
    }

    private func saveAdviceContent(_ content: AIAdviceContent) {
        guard let data = try? JSONEncoder().encode(content) else { return }
        let dir = adviceCacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: adviceCacheURL, options: .atomic)
        // 同步给桌面小组件并立刻刷新时间线，摘要卡和桌面看到同一条建议。
        AIAdviceCache.writeWidgetSnapshot(content)
        WidgetCenter.shared.reloadTimelines(ofKind: AIAdviceCache.widgetKind)
    }

    // MARK: - DDL 完结标记

    func isScheduleCompleted(_ item: ScheduleEntry) -> Bool {
        completedScheduleKeys.contains(item.scheduleKey)
    }

    func setScheduleCompleted(_ item: ScheduleEntry,
                             _ completed: Bool,
                             completion: ((Bool) -> Void)? = nil) {
        guard isScheduleCompleted(item) != completed else {
            completion?(true)
            return
        }
        let targetTitle = completed ? item.completedDDLTitle
            : (item.isDeadlineOverdue ? item.overdueDDLTitle : item.openDDLTitle)
        guard let uid = item.uid, !uid.isEmpty else {
            applyLocalDDLCompletion(scheduleKey: item.scheduleKey, completed: completed)
            completion?(true)
            return
        }
        CalendarService.shared.updateEventTitle(uid: uid, title: targetTitle) { [weak self] ok, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if ok {
                    self.applyLocalDDLCompletion(scheduleKey: item.scheduleKey, completed: completed)
                } else {
                    let message = error ?? String(localized: "修改日历事件名称失败。")
                    self.alertMessage = String(format: String(localized: "修改日历事件名称失败：%@"), message)
                }
                completion?(ok)
            }
        }
    }

    /// 「逾期处理」卡片的勾选只暂存，直到工具栏的完成键被点击。
    func isOverdueCompletionSelected(_ item: ScheduleEntry) -> Bool {
        pendingOverdueCompletionKeys.contains(item.scheduleKey)
    }

    func setOverdueCompletionSelected(_ item: ScheduleEntry, _ selected: Bool) {
        guard item.isCalendarOverdueMarked, !isScheduleCompleted(item) else { return }
        if selected {
            pendingOverdueCompletionKeys.insert(item.scheduleKey)
        } else {
            pendingOverdueCompletionKeys.remove(item.scheduleKey)
        }
    }

    func isOverdueCompletionSubmitting(_ item: ScheduleEntry) -> Bool {
        submittingOverdueCompletionKeys.contains(item.scheduleKey)
    }

    /// 工具栏的完成键：只提交仍带有「⚠️ 已逾期｜」日历标记的已勾选条目。
    func commitPendingOverdueCompletions() {
        guard !pendingOverdueCompletionKeys.isEmpty else { return }
        let selected = scheduleBoardEntries.filter { item in
            pendingOverdueCompletionKeys.contains(item.scheduleKey)
                && item.isCalendarOverdueMarked
                && !isScheduleCompleted(item)
        }
        let selectedKeys = Set(selected.map(\.scheduleKey))
        let staleKeys = pendingOverdueCompletionKeys.subtracting(selectedKeys)
        if !staleKeys.isEmpty {
            pendingOverdueCompletionKeys.subtract(staleKeys)
        }
        guard !selected.isEmpty else { return }
        // 立即从待办列表移除并隐藏，等日历标题写入成功；失败时再放回，允许重试。
        pendingOverdueCompletionKeys.subtract(selectedKeys)
        submittingOverdueCompletionKeys.formUnion(selectedKeys)
        for item in selected {
            setScheduleCompleted(item, true) { [weak self] ok in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.submittingOverdueCompletionKeys.remove(item.scheduleKey)
                    if !ok {
                        self.pendingOverdueCompletionKeys.insert(item.scheduleKey)
                    }
                }
            }
        }
    }

    /// 日历刷新或完成状态变化后，清掉已经不再是「⚠️ 已逾期」的暂存勾选。
    private func prunePendingOverdueCompletions() {
        guard !pendingOverdueCompletionKeys.isEmpty else { return }
        let stillPending = Set(scheduleBoardEntries.filter { item in
            item.isCalendarOverdueMarked && !isScheduleCompleted(item)
        }.map(\.scheduleKey))
        pendingOverdueCompletionKeys.formIntersection(stillPending)
    }

    /// 工具栏「完成逾期处理」按钮是否显示：至少有一个仍有效的暂存勾选。
    var hasPendingOverdueCompletions: Bool {
        scheduleBoardEntries.contains { item in
            pendingOverdueCompletionKeys.contains(item.scheduleKey)
                && item.isCalendarOverdueMarked
                && !isScheduleCompleted(item)
        }
    }

    /// 完成状态、提醒通知、桌面快照和下一次截止检查都在这个入口里一起更新。
    private func applyLocalDDLCompletion(scheduleKey: String, completed: Bool) {
        if completed {
            completedScheduleKeys.insert(scheduleKey)
            cancelDeadlineNotification(for: scheduleKey)
        } else {
            completedScheduleKeys.remove(scheduleKey)
        }
        refreshAIAdviceIfNeeded(allowOutsideBoard: true)
        syncWidgetDeadlineSnapshot()
        scheduleDeadlineNotifications()
        scheduleNextDeadlineCheck()
    }

    /// 把系统日历的 DDL 标题同步成当前状态：
    /// 已完成 -> “✅ 已完成｜…”，未完成且已过截止时刻 -> “⚠️ 已逾期｜…”，
    /// 未完成且还在未来 -> “⏰ 截止｜…”。只改本 App 生成过前缀的标题，
    /// 不覆盖用户自己写的普通日程标题。
    private func syncDDLStatusTitles() {
        guard !notesCleanupRunning else { return }
        let now = Date()
        for item in liveScheduleEntries {
            guard item.isDeadlineSchedule, let deadline = item.endDate ?? item.startDate else { continue }
            // 用户直接在日历里改成“✅ 已完成｜…”时也把它视为完成标记，
            // 避免下一次同步又把它改回“⏰ 截止”或“⚠️ 已逾期”。
            if item.title.hasPrefix("✅ 已完成"), !isScheduleCompleted(item) {
                completedScheduleKeys.insert(item.scheduleKey)
                continue
            }
            guard let uid = item.uid, !uid.isEmpty else { continue }
            let target: String
            if isScheduleCompleted(item) {
                target = item.completedDDLTitle
            } else {
                let generatedPrefix = item.title.hasPrefix("⏰") || item.title.hasPrefix("✅")
                    || item.title.hasPrefix("⚠️")
                guard generatedPrefix else { continue }
                target = deadline <= now ? item.overdueDDLTitle : item.openDDLTitle
            }
            guard item.title != target, !syncingDDLTitles.contains(uid) else { continue }
            syncingDDLTitles.insert(uid)
            CalendarService.shared.updateEventTitle(uid: uid, title: target) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.syncingDDLTitles.remove(uid)
                }
            }
        }
    }

    /// 截止提醒只保留“尚未完成、截止时刻还没到”的 DDL。
    /// 用签名避免每分钟刷新日历都重排一遍系统通知。
    private func scheduleDeadlineNotifications() {
        // 冷启动的通知动作可能比第一次日历读取更早到达；没有日程数据时
        // 绝不能把系统里已有的截止提醒清空。
        guard liveScheduleUpdatedAt != nil || scheduleReport != nil else { return }
        let now = Date()
        var seen = Set<String>()
        var planned: [(key: String, uid: String, title: String, deadline: Date)] = []
        for item in scheduleBoardEntries {
            guard item.isDeadlineSchedule, !isScheduleCompleted(item),
                  let deadline = item.endDate ?? item.startDate, deadline > now,
                  seen.insert(item.scheduleKey).inserted else { continue }
            planned.append((key: item.scheduleKey, uid: item.uid ?? "",
                            title: item.deadlineDisplayTitle, deadline: deadline))
        }
        planned.sort { lhs, rhs in
            if lhs.deadline == rhs.deadline { return lhs.key < rhs.key }
            return lhs.deadline < rhs.deadline
        }
        let signature = planned
            .map { "\($0.key)|\($0.deadline.timeIntervalSince1970)|\($0.title)" }
            .joined(separator: "\n")
        guard signature != deadlineNotificationSignature else {
            scheduleNextDeadlineCheck()
            return
        }
        deadlineNotificationSignature = signature
        deadlineNotificationGeneration &+= 1
        let generation = deadlineNotificationGeneration
        UNUserNotificationCenter.current().getPendingNotificationRequests { [weak self] requests in
            DispatchQueue.main.async {
                guard let self,
                      self.deadlineNotificationGeneration == generation else { return }
                let center = UNUserNotificationCenter.current()
                let ids = requests
                    .map(\.identifier)
                    .filter { $0.hasPrefix(DeadlineReminder.notificationPrefix) }
                if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
                for entry in planned {
                    let content = UNMutableNotificationContent()
                    content.title = String(localized: "截止时间到了")
                    content.body = String(format: String(localized: "「%@」完成了吗？"), entry.title)
                    content.sound = .default
                    content.categoryIdentifier = DeadlineReminder.categoryIdentifier
                    content.interruptionLevel = .timeSensitive
                    content.userInfo = [
                        DeadlineReminder.userInfoKey: entry.key,
                        DeadlineReminder.userInfoUID: entry.uid,
                        DeadlineReminder.userInfoTitle: entry.title,
                        DeadlineReminder.userInfoTime: entry.deadline.timeIntervalSince1970,
                        "route": "scheduleReport"
                    ]
                    let components = Calendar.current.dateComponents(
                        [.year, .month, .day, .hour, .minute, .second], from: entry.deadline)
                    let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                    center.add(UNNotificationRequest(
                        identifier: DeadlineReminder.notificationIdentifier(for: entry.key),
                        content: content, trigger: trigger))
                }
            }
        }
        scheduleNextDeadlineCheck()
    }

    /// 在下一个截止时刻精确醒来一次，更新逾期标题并排下一个定时器。
    /// 如果 App 在这次不动时被退出，系统通知仍会送达，用户点动作后会重新启动 App。
    private func scheduleNextDeadlineCheck() {
        guard liveScheduleUpdatedAt != nil || scheduleReport != nil else { return }
        deadlineCheckTimer?.invalidate()
        deadlineCheckTimer = nil
        let now = Date()
        let next = scheduleBoardEntries.compactMap { item -> Date? in
            guard item.isDeadlineSchedule, !isScheduleCompleted(item),
                  let deadline = item.endDate ?? item.startDate, deadline > now else { return nil }
            return deadline
        }.min()
        guard let next else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.handleDeadlineMoment() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        deadlineCheckTimer = timer
    }

    private func handleDeadlineMoment() {
        deadlineCheckTimer = nil
        syncDDLStatusTitles()
        scheduleDeadlineNotifications()
        scheduleNextDeadlineCheck()
        refreshAIAdviceIfNeeded(allowOutsideBoard: true)
    }

    private func cancelDeadlineNotification(for scheduleKey: String) {
        let id = DeadlineReminder.notificationIdentifier(for: scheduleKey)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// 用户点了截止通知上的「已完成」或「还没完成」。通知可能把 App 从
    /// 未运行状态冷启动，所以这里的写入必须独立于当前页面和内存快照。
    @MainActor
    func handleDeadlineNotificationAction(_ action: DeadlineReminderAction) {
        if action.completed {
            applyLocalDDLCompletion(scheduleKey: action.scheduleKey, completed: true)
            if !action.uid.isEmpty {
                CalendarService.shared.updateEventTitle(
                    uid: action.uid,
                    title: "✅ 已完成｜\(action.displayTitle)") { _, _ in }
            }
        } else {
            guard !completedScheduleKeys.contains(action.scheduleKey),
                  action.deadline <= Date() else { return }
            if !action.uid.isEmpty {
                CalendarService.shared.updateEventTitle(
                    uid: action.uid,
                    title: "⚠️ 已逾期｜\(action.displayTitle)") { [weak self] _, _ in
                    DispatchQueue.main.async {
                        self?.scheduleDeadlineNotifications()
                        self?.scheduleNextDeadlineCheck()
                    }
                }
            }
            scheduleDeadlineNotifications()
            scheduleNextDeadlineCheck()
        }
        refreshScheduleBoardLive()
    }

    func scheduleDraftDate(_ item: ScheduleEntry) -> Date {
        scheduleDraftDates[item.id] ?? Date()
    }

    func setScheduleDraftDate(_ item: ScheduleEntry, _ date: Date) {
        scheduleDraftDates[item.id] = date
        if !item.isDeadlineLike, let end = scheduleDraftEndDates[item.id], end <= date {
            scheduleDraftEndDates[item.id] = Calendar.current.date(byAdding: .hour, value: 1, to: date) ?? date
        }
    }

    func scheduleDraftEndDate(_ item: ScheduleEntry) -> Date {
        if let end = scheduleDraftEndDates[item.id] { return end }
        return Calendar.current.date(byAdding: .hour, value: 2, to: scheduleDraftDate(item)) ?? scheduleDraftDate(item)
    }

    func setScheduleDraftEndDate(_ item: ScheduleEntry, _ date: Date) {
        let start = scheduleDraftDate(item)
        scheduleDraftEndDates[item.id] = date > start ? date : (Calendar.current.date(byAdding: .hour, value: 1, to: start) ?? start)
    }

    func scheduleLogicalCategory(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "个人" }
        if ScheduleCategoryRule.categoryOrder.contains(value) { return value }
        return scheduleCategoryRules.first(where: { $0.calendar == value })?.category ?? "个人"
    }

    func scheduleDraftCategory(_ item: ScheduleEntry) -> String {
        scheduleLogicalCategory(scheduleDraftCategories[item.id] ?? item.calendar)
    }

    func setScheduleDraftCategory(_ item: ScheduleEntry, _ value: String) {
        scheduleDraftCategories[item.id] = value
    }

    func scheduleDraftLocation(_ item: ScheduleEntry) -> String {
        scheduleDraftLocations[item.id] ?? item.suggestedLocation
    }

    func setScheduleDraftLocation(_ item: ScheduleEntry, _ value: String) {
        scheduleDraftLocations[item.id] = value
    }

    // MARK: Schedule category calendar + reminder settings

    func scheduleCategoryRule(_ category: String) -> ScheduleCategoryRule {
        scheduleCategoryRules.first(where: { $0.category == category })
            ?? ScheduleCategoryRule.defaults.first(where: { $0.category == category })
            ?? ScheduleCategoryRule(category: category, calendar: category, reminders: [])
    }

    func scheduleCalendarOptions(for rule: ScheduleCategoryRule) -> [String] {
        var options = scheduleCalendarTitles
        if !options.contains(rule.calendar) { options.append(rule.calendar) }
        return options
    }

    func loadScheduleCategoryRules() {
        guard let data = try? Data(contentsOf: Self.scheduleCategoryConfigURL),
              let config = try? JSONDecoder().decode(ScheduleCategoryConfig.self, from: data) else { return }
        var saved: [String: ScheduleCategoryRule] = [:]
        for rule in config.categories {
            var cleaned = rule
            cleaned.calendar = cleaned.calendar.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.calendar.isEmpty { cleaned.calendar = cleaned.category }
            cleaned.reminders = Array(Set(cleaned.reminders)).sorted().prefix(3).map { $0 }
            saved[cleaned.category] = cleaned
        }
        scheduleCategoryRules = ScheduleCategoryRule.defaults.map { fallback in
            saved[fallback.category] ?? fallback
        }
    }

    func persistScheduleCategoryRules() {
        let url = Self.scheduleCategoryConfigURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let config = ScheduleCategoryConfig(version: 1, categories: scheduleCategoryRules)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func setScheduleCategoryCalendar(_ category: String, calendar: String) {
        guard let index = scheduleCategoryRules.firstIndex(where: { $0.category == category }) else { return }
        scheduleCategoryRules[index].calendar = calendar
        persistScheduleCategoryRules()
    }

    func addScheduleCategoryReminder(_ category: String, minutes: Int) {
        guard let index = scheduleCategoryRules.firstIndex(where: { $0.category == category }) else { return }
        guard scheduleCategoryRules[index].reminders.count < 3 else { return }
        guard !scheduleCategoryRules[index].reminders.contains(minutes) else { return }
        scheduleCategoryRules[index].reminders = (scheduleCategoryRules[index].reminders + [minutes]).sorted()
        persistScheduleCategoryRules()
    }

    func removeScheduleCategoryReminder(_ category: String, minutes: Int) {
        guard let index = scheduleCategoryRules.firstIndex(where: { $0.category == category }) else { return }
        scheduleCategoryRules[index].reminders.removeAll { $0 == minutes }
        persistScheduleCategoryRules()
    }

    func clearScheduleCategoryReminders(_ category: String) {
        guard let index = scheduleCategoryRules.firstIndex(where: { $0.category == category }) else { return }
        scheduleCategoryRules[index].reminders = []
        persistScheduleCategoryRules()
    }

    func resetScheduleCategoryRules() {
        scheduleCategoryRules = ScheduleCategoryRule.defaults
        persistScheduleCategoryRules()
    }

    func refreshScheduleCalendars() {
        guard !scheduleCalendarLoading else { return }
        scheduleCalendarLoading = true
        CalendarService.shared.listWritableCalendarTitles { [weak self] titles, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.scheduleCalendarLoading = false
                if let error {
                    self.scheduleCalendarAccessMessage = error
                } else {
                    self.scheduleCalendarTitles = titles
                    self.scheduleCalendarAccessMessage = titles.isEmpty
                        ? String(localized: "没有可写入的系统日历，请先在日历 App 中新建日历。")
                        : ""
                }
            }
        }
    }

    func openCalendarPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func parseScheduleDate(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: value)
    }

    func beginEditSchedule(_ item: ScheduleEntry) {
        scheduleEditTitle = item.title
        let start = parseScheduleDate(item.start) ?? Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
        scheduleEditStart = start
        scheduleEditEnd = parseScheduleDate(item.end) ?? Calendar.current.date(byAdding: .hour, value: 2, to: start) ?? start
        scheduleEditCategory = scheduleLogicalCategory(item.calendar)
        // The report's today/tomorrow rows come from Calendar and may not carry
        // a location.  Read the event's own location so the edit sheet never
        // opens blank for an event that already has one.
        let reportLocation = item.suggestedLocation
        scheduleEditLocation = reportLocation.isEmpty
            ? CalendarService.shared.eventLocation(title: item.title, start: start)
            : reportLocation
        editingSchedule = item
    }

    func removeSchedule(_ item: ScheduleEntry) {
        // Use this row's own start time. The old code passed the global edit
        // draft (scheduleEditStart), which could be a completely different day
        // and made the calendar lookup fail.
        let start = item.startDate ?? scheduleEditStart
        let end = item.endDate ?? start
        let snapshot = scheduleReport
        // Remove the row from the report immediately; the calendar + report
        // file are then updated in one script. No success banner is shown.
        scheduleMessage = ""
        removeScheduleFromReportLocally(item)
        runScheduleEdit(mode: "remove", item: item, title: item.title, start: start, end: end,
                        category: scheduleLogicalCategory(item.calendar),
                        location: item.suggestedLocation, rollback: snapshot)
    }

    /// Remove one row from all in-memory report lists so the UI updates at
    /// once, without waiting for the Calendar AppleScript round-trip.
    func removeScheduleFromReportLocally(_ item: ScheduleEntry) {
        guard var report = scheduleReport else { return }
        let targetKey = scheduleContentKey(item.title)
        let targetDay = String((item.start ?? "").prefix(10))
        func matches(_ row: ScheduleEntry) -> Bool {
            if row.id == item.id { return true }
            guard !targetKey.isEmpty, scheduleContentKey(row.title) == targetKey else { return false }
            let rowDay = String((row.start ?? "").prefix(10))
            return targetDay.isEmpty || rowDay.isEmpty || rowDay == targetDay
        }
        report.created.removeAll(where: matches)
        report.updated.removeAll(where: matches)
        report.pending.removeAll(where: matches)
        report.skipped.removeAll(where: matches)
        report.today?.removeAll(where: matches)
        report.tomorrow?.removeAll(where: matches)
        report.day_after?.removeAll(where: matches)
        scheduleReport = report
        // 看板「概述」读的是系统日历快照，这里同步删掉，行才会立即消失。
        liveScheduleEntries.removeAll(where: matches)
        scheduleDraftDates[item.id] = nil
        scheduleDraftEndDates[item.id] = nil
        scheduleDraftCategories[item.id] = nil
        scheduleDraftLocations[item.id] = nil
        syncWidgetDeadlineSnapshot()
    }

    private func scheduleContentKey(_ title: String) -> String {
        var value = title
        value = value.replacingOccurrences(of: #"^⏰[^｜|]*[｜|]"#, with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: #"^(?:✅ 已完成|⚠️ 已逾期)[｜|]"#, with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: #"[（(][^）)]*[）)]"#, with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: #"当堂|随堂|堂上|课上|课堂|当场|现场"#, with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: #"提交|上交|补交|截止|DDL|ddl|作业|任务"#, with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: #"交$"#, with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: #"[^\u4e00-\u9fa5A-Za-z0-9]"#, with: "", options: .regularExpression)
        return value.lowercased()
    }

    func saveScheduleEdit() {
        guard let item = editingSchedule else { return }
        runScheduleEdit(mode: "update", item: item, title: scheduleEditTitle,
                        start: scheduleEditStart, end: scheduleEditEnd,
                        category: scheduleEditCategory,
                        location: scheduleEditLocation.trimmingCharacters(in: .whitespacesAndNewlines))
        editingSchedule = nil
    }

    private func runScheduleEdit(mode: String, item: ScheduleEntry, title: String, start: Date, end: Date, category: String, location: String = "", rollback: ScheduleReport? = nil) {
        guard let script = PythonRuntime.script("schedule_edit.py", in: "Schedule") else {
            if let rollback { scheduleReport = rollback }
            scheduleMessage = String(localized: "找不到日程修改脚本。"); return
        }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        var args = [script.path, mode]
        if mode == "remove" {
            args += [item.title, item.start ?? f.string(from: start), item.uid ?? "", item.calendar ?? category]
        } else {
            args += [item.title, item.start ?? f.string(from: start), item.calendar ?? category,
                     title, f.string(from: start), f.string(from: end), location]
        }
        let p = Process(); p.executableURL = URL(fileURLWithPath: PythonRuntime.executable); p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        scheduleRunning = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try p.run(); p.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                DispatchQueue.main.async {
                    self.scheduleRunning = false
                    if p.terminationStatus == 0 {
                        if mode == "remove" {
                            // Already removed locally before the script ran;
                            // stay silent so no notice box appears.
                        } else {
                            self.reloadScheduleReport()
                            self.scheduleMessage = String(format: String(localized: "日程已更新：%@"), item.title)
                        }
                    } else {
                        self.reloadScheduleReport()
                        if let rollback { self.scheduleReport = rollback }
                        self.scheduleMessage = String(format: String(localized: "修改失败：%@"), String(out.suffix(240)))
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.scheduleRunning = false
                    if let rollback { self.scheduleReport = rollback }
                    self.scheduleMessage = String(format: String(localized: "修改失败：%@"), error.localizedDescription)
                }
            }
        }
    }

    func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func refreshAccessibilityStatus() {
        let trusted = AccessibilityPermission.trusted
        if accessibilityTrusted != trusted { accessibilityTrusted = trusted }
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                self.notificationsAuthorized = granted
                if !granted { self.openNotificationSettings() }
            }
        }
    }

    func moveCourseImportTask(_ source: String, before target: String?) {
        courseImportTaskOrder = moving(courseImportTaskOrder, source, before: target)
    }

    var courseImportWeekdayName: String {
        let names = [1: String(localized: "周日"), 2: String(localized: "周一"), 3: String(localized: "周二"), 4: String(localized: "周三"), 5: String(localized: "周四"), 6: String(localized: "周五"), 7: String(localized: "周六")]
        return names[courseImportWeekday] ?? String(localized: "周一")
    }

    private func startCourseImportTimer() {
        courseImportTimer?.invalidate()
        courseImportProgressTimer?.invalidate()
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkCourseImportSchedule() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        courseImportTimer = timer
        checkCourseImportSchedule()
    }

    func checkCourseImportSchedule() {
        guard courseImportAutoEnabled, courseImportScheduleEnabled || courseImportExamEnabled,
              !isBusy, !courseImportRunning else { return }
        let cal = Calendar.current
        let now = Date()
        guard cal.component(.weekday, from: now) == courseImportWeekday else { return }
        let target = cal.date(bySettingHour: cal.component(.hour, from: courseImportTime),
                              minute: cal.component(.minute, from: courseImportTime),
                              second: 0, of: now) ?? now
        guard now >= target else { return }
        let comps = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
        let weekKey = "\(comps.yearForWeekOfYear ?? 0)-\(comps.weekOfYear ?? 0)"
        guard courseImportLastWeek != weekKey else { return }
        courseImportLastWeek = weekKey
        defaults.set(weekKey, forKey: "native_courseImportLastWeek")
        // 后台定时执行：到达上限或已禁用 AI 时静默跳过，不弹确认框。
        startCourseImport(interactive: false)
    }

    private func startCourseImportProgressMonitor(path: String) {
        stopCourseImportProgressMonitor()
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.progressClock = Date()
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let phase = object["phase"] as? String, !phase.isEmpty else { return }
                if phase != self.courseImportPhase {
                    self.courseImportPhase = phase
                    self.courseImportStageStartedAt = Date()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        courseImportProgressTimer = timer
    }

    private func stopCourseImportProgressMonitor() {
        courseImportProgressTimer?.invalidate()
        courseImportProgressTimer = nil
    }

    private func startProgressMonitor(path: String) {
        stopProgressMonitor()
        let timer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.readProgress(path: path) }
        }
        RunLoop.main.add(timer, forMode: .common)
        scheduleProgressTimer = timer
    }

    private func stopProgressMonitor() {
        scheduleProgressTimer?.invalidate()
        scheduleProgressTimer = nil
        scheduleLiveApp = ""
        scheduleLiveChat = ""
        scheduleLiveState = ""
    }

    private func readProgress(path: String) {
        progressClock = Date()
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let app = object["app"] as? String ?? ""
        let chat = object["chat"] as? String ?? ""
        let state = object["state"] as? String ?? ""
        let remaining = object["remaining"] as? Int ?? 0
        let message = object["message"] as? String ?? ""
        if scheduleLiveApp != app {
            scheduleLiveApp = app
            if schedulePhase == .extracting, !app.isEmpty,
               let index = selectedChatApps.firstIndex(of: app) {
                scheduleStageIndex = index
                scheduleStageStartedAt = Date()
            }
        }
        if scheduleLiveChat != chat { scheduleLiveChat = chat }
        if scheduleLiveRemaining != remaining { scheduleLiveRemaining = remaining }
        if scheduleLiveMessage != message { scheduleLiveMessage = message }
        if scheduleLiveState != state {
            let previous = scheduleLiveState
            scheduleLiveState = state
            handleScheduleLiveState(previous: previous, app: app, state: state)
        }
    }

    private func handleScheduleLiveState(previous: String, app: String, state: String) {
        guard scheduleRunning, schedulePhase == .extracting else { return }
        let name: String
        switch app {
        case "wechat": name = String(localized: "微信")
        case "qq": name = "QQ"
        case "wecom": name = String(localized: "企业微信")
        default: name = String(localized: "聊天软件")
        }
        // 手动登录阶段结束（登录成功或超时跳过）：立刻把聊天 App 收回后台。
        if previous == "login-manual", state != "login-manual" {
            settleManualLogin(app: app)
        }
        let body: String
        if state == "login" {
            // 无人值守：先在后景点登录键，全程不抬窗口、不抢前台。
            body = String(format: String(localized: "%@未登录，正在后台尝试自动登录（最多 %lld 秒）。"), name, chatLoginTimeout)
        } else if state == "login-manual" {
            // 后景点不到登录键（扫码/手机确认）：只有这时才把登录窗口交给用户。
            beginManualLogin(app: app)
            body = String(format: String(localized: "%@需要手动登录：登录窗口已打开，完成后会自动回到后台继续（最多 %lld 秒）。"), name, chatLoginTimeout)
        } else if state == "login-failed" {
            // 登录超时不等于“登录完成”；收尾时会另发“未登录”通知。
            body = String(format: String(localized: "%@ · 无法登录，已跳过"), name)
        } else if previous == "login" || previous == "login-manual" {
            body = String(format: String(localized: "%@登录完成，继续提取聊天记录。"), name)
        } else {
            return
        }
        AutomationNotifier.shared.begin(name: String(localized: "聊天日程提取"), body: body,
                                        allowDelay: dailyRunKeyInProgress != nil)
    }

    /// 需要用户手动登录：只在这一刻暂停守卫并把登录窗口抬到前台，
    /// 其余时间（包括一键登录尝试）全部留在后台。
    private func beginManualLogin(app: String) {
        guard !app.isEmpty else { return }
        if FrontGuard.shared.isActive {
            FrontGuard.shared.pause(for: TimeInterval(chatLoginTimeout) + 20)
        }
        bringChatLoginWindowsToFront([app])
    }

    /// 用户操作完（或超时跳过）：字面隐藏聊天 App，把前台还给用户原来的
    /// App，恢复守卫。读取聊天需要点击时，脚本会把它“可见但不激活”地
    /// 放回后台（隐藏窗口收不到后台点击），读完再藏起来。
    private func settleManualLogin(app: String) {
        // 登录窗口的可见性交给提取脚本：它会在登录完成后把窗口重新停放到
        // 屏幕外。这里再 hide 一次会把停放中的窗口藏起来，导致截图变成空白。
        FrontGuard.shared.resumeAndReturnToKeeper()
    }

    private func startDailyTimer() {
        dailyTimer?.invalidate()
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkDailySchedule() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        dailyTimer = timer
        if dailyActivity == nil {
            dailyActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .background],
                reason: "自动化指令每日定时执行"
            )
        }
    }

    func checkDailySchedule() {
        let cal = Calendar.current
        let now = Date()
        let targetComponents = cal.dateComponents([.hour, .minute], from: scheduleDailyTime)
        guard scheduleDailyEnabled, !isBusy,
              dailyInquiryKey == nil,
              delayedScheduleWorkItem == nil else { return }
        guard let target = cal.date(bySettingHour: targetComponents.hour ?? 0,
                                    minute: targetComponents.minute ?? 0,
                                    second: 0, of: now) else { return }
        guard now >= target else { return }
        let key = String(format: "%04d-%02d-%02d",
                         cal.component(.year, from: now),
                         cal.component(.month, from: now),
                         cal.component(.day, from: now))
        guard defaults.string(forKey: "native_scheduleDailyLastDate") != key else { return }
        if !AccessibilityPermission.trusted {
            if defaults.string(forKey: "native_scheduleDailyPermissionDate") != key {
                defaults.set(key, forKey: "native_scheduleDailyPermissionDate")
                AccessibilityPermission.request()
                alertMessage = String(localized: "每日定时执行需要辅助功能权限。请在“系统设置 → 隐私与安全性 → 辅助功能”中勾选“自动化指令”；授权后会自动补执行。")
            }
            return
        }
        scheduleMessage = ""
        if scheduleUnattended {
            // 无人值守：直接发系统通知并开始后台提取，通知正文使用“后台”措辞。
            _ = startScheduleExtraction(dailyKey: key, skipIdle: true)
        } else {
            presentDailyInquiry(key: key)
        }
    }

    private enum DailyInquiryDecision {
        case start
        case stop
        case delay
    }

    /// 未勾选无人值守时的定时询问：允许操作 / 停止 / 15 分钟后运行。
    /// 通知保留一分钟；一分钟内没有选择就直接开始。
    private func presentDailyInquiry(key: String) {
        // 先记下当天，避免 15 秒轮询重复弹询问。
        defaults.set(key, forKey: "native_scheduleDailyLastDate")
        dailyInquiryKey = key
        AutomationNotifier.shared.askSchedulePermission(
            title: String(localized: "聊天日程提取"),
            body: String(localized: "聊天日程提取时间到了。是否允许现在开始？1 分钟后将自动开始。")
        )
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.resolveDailyInquiry(.start) }
        }
        dailyInquiryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    func allowPendingDailySchedule() {
        resolveDailyInquiry(.start)
    }

    func declinePendingDailySchedule() {
        resolveDailyInquiry(.stop)
    }

    /// 15 分钟延迟按钮统一入口：有定时询问时先结束询问，再安排延迟。
    func handleDelayNotificationAction() {
        if dailyInquiryKey != nil {
            resolveDailyInquiry(.delay)
        } else {
            scheduleDelayedExtraction()
        }
    }

    private func resolveDailyInquiry(_ decision: DailyInquiryDecision) {
        guard let key = dailyInquiryKey else { return }
        dailyInquiryWorkItem?.cancel()
        dailyInquiryWorkItem = nil
        dailyInquiryKey = nil
        AutomationNotifier.shared.dismissSchedulePermission()
        defaults.set(key, forKey: "native_scheduleDailyLastDate")
        switch decision {
        case .start:
            guard !isBusy else {
                scheduleMessage = String(localized: "已有自动化正在运行，已跳过本次定时提取。")
                return
            }
            _ = startScheduleExtraction(dailyKey: key, skipIdle: true)
        case .stop:
            scheduleMessage = ""
        case .delay:
            scheduleDelayedExtraction()
        }
    }

    func scheduleDelayedExtraction() {
        if dailyInquiryKey != nil {
            dailyInquiryWorkItem?.cancel()
            dailyInquiryWorkItem = nil
            dailyInquiryKey = nil
            AutomationNotifier.shared.dismissSchedulePermission()
        }
        delayedScheduleWorkItem?.cancel()
        if scheduleRunning { cancelScheduleExtraction() }
        clearScheduleDelay()
        AutomationNotifier.shared.end()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.delayedScheduleWorkItem = nil
            self.clearScheduleDelay()
            _ = self.startScheduleExtraction(skipIdle: true)
        }
        delayedScheduleWorkItem = work
        scheduleDelayedRunDate = Date().addingTimeInterval(15 * 60)
        startScheduleDelayCountdown()
        // Status lives in the monitor, not in the extraction page banner.
        scheduleMessage = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 15 * 60, execute: work)
    }

    private func startScheduleDelayCountdown() {
        scheduleDelayTimer?.invalidate()
        updateScheduleDelayCountdown()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateScheduleDelayCountdown() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        scheduleDelayTimer = timer
    }

    private func updateScheduleDelayCountdown() {
        guard let target = scheduleDelayedRunDate else {
            scheduleDelayTimer?.invalidate()
            scheduleDelayTimer = nil
            if scheduleDelayRemainingMinutes != 0 { scheduleDelayRemainingMinutes = 0 }
            return
        }
        let minutes = max(0, Int(target.timeIntervalSinceNow / 60))
        if scheduleDelayRemainingMinutes != minutes {
            scheduleDelayRemainingMinutes = minutes
        }
    }

    private func clearScheduleDelay() {
        scheduleDelayTimer?.invalidate()
        scheduleDelayTimer = nil
        scheduleDelayedRunDate = nil
        if scheduleDelayRemainingMinutes != 0 { scheduleDelayRemainingMinutes = 0 }
    }

    func cancelScheduleExtraction() {
        guard scheduleRunning else { return }
        scheduleCancelled = true
        FrontGuard.shared.stop()
        if let key = dailyRunKeyInProgress {
            defaults.set(key, forKey: "native_scheduleDailyLastDate")
            dailyRunKeyInProgress = nil
        }
        scheduleProcessBox.cancel()
        scheduleRunning = false
        progressFinishing = false
        progressFinishStartedAt = nil
        stopProgressMonitor()
        schedulePhase = .idle
        clearScheduleDelay()
        // Stopping is shown in the monitor only; no "已停止" label.
        scheduleMessage = ""
        CacheCleaner.cleanupAfterAutomation()
        AutomationNotifier.shared.end()
        reloadScheduleReport()
    }

    /// 结束/停止无人值守后，只有当聊天软件还占着前台时才切回用户原来的 App。
    /// 这样不会在用户已经切到别处时再抢一次焦点。
    private func restoreScheduleFrontmost() {
        guard let resume = scheduleResumeApplication else { return }
        scheduleResumeApplication = nil
        // 用本次运行开始时的快照，运行中再改「无人值守」不会影响收尾判断。
        guard scheduleRunUnattended else { return }
        let chatBundleIDs: Set<String> = ["com.tencent.xinWeChat", "com.tencent.qq", "com.tencent.WeWorkMac"]
        guard let current = NSWorkspace.shared.frontmostApplication,
              let bundleID = current.bundleIdentifier,
              chatBundleIDs.contains(bundleID) else { return }
        // 若本次运行前用户就停在「自动化指令」里，不能 activate 自己：
        // 那会把主窗口抬到最前（activateAllWindows），看起来就是窗口闪一下。
        // 聊天 App 已被隐藏 / 停放，焦点留在原处即可。
        guard resume.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            resume.activate(options: [.activateAllWindows])
        }
    }

    private static let chatAppBundleIDs: [String: String] = [
        "wechat": "com.tencent.xinWeChat",
        "qq": "com.tencent.qq",
        "wecom": "com.tencent.WeWorkMac",
    ]

    /// 把聊天软件的登录窗口抬到最前面，让用户可以直接扫码/点登录。
    /// 登录窗口可能刚打开、还在加载，所以激活后隔几秒再抬两次。
    /// 多个软件时按相反顺序激活，最终停在用户选择顺序里的第一个。
    private func bringChatLoginWindowsToFront(_ keys: [String]) {
        let bundles = keys.compactMap { Self.chatAppBundleIDs[$0] }
        guard !bundles.isEmpty else { return }
        for (index, bundleID) in bundles.reversed().enumerated() {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { continue }
            // macOS 14+ 普通 GUI App 直接 activate 会被系统忽略，
            // 统一走 FrontGuard 的 bin/activate 助手。
            FrontGuard.shared.activateChatApp(bundleID)
            let base = 0.4 + Double(index) * 0.6
            for offset in [0.0, 1.5, 4.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + base + offset) {
                    Self.raiseLoginPanel(processIdentifier: app.processIdentifier)
                }
            }
        }
    }

    /// 在 App 的窗口里找出扫码/登录面板（明显小于聊天主窗口），单独抬到最前。
    /// 没有辅助功能权限时 AX 调用会静默失败，App 激活本身仍然生效。
    private static func raiseLoginPanel(processIdentifier pid: pid_t) {
        let element = AXUIElementCreateApplication(pid)
        var rawWindows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &rawWindows) == .success,
              let windows = rawWindows as? [AXUIElement], !windows.isEmpty else { return }
        func size(of window: AXUIElement) -> CGSize? {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &raw) == .success,
                  let value = raw, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
            var size = CGSize.zero
            guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
            return size
        }
        // 登录面板通常是这个 App 里最小的独立窗口。登录成功后它就不存在了，
        // 这时什么都不要抬，避免把聊天主窗口或别的窗口抢到前面。
        let panel = windows.compactMap { window -> (AXUIElement, CGFloat)? in
            guard let size = size(of: window) else { return nil }
            guard size.width >= 200, size.width < 800,
                  size.height >= 240, size.height < 800 else { return nil }
            return (window, size.width * size.height)
        }.min { $0.1 < $1.1 }?.0
        if let target = panel {
            AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        }
    }

    func stopEverything() {
        if isRunning { stop() }
        if scheduleRunning { cancelScheduleExtraction() }
        if courseImportRunning { cancelCourseImport() }
        if discoveryRunning { cancelDiscovery() }
        delayedScheduleWorkItem?.cancel()
        delayedScheduleWorkItem = nil
        clearScheduleDelay()
        AutomationNotifier.shared.end()
    }

    /// 打开「AI 识别网页」前先确认密钥；没配就弹「去配置」并保持关闭。
    /// 「启用 AI 调用」关闭时强制锁灰，不能开启。
    func setCourseImportUseAI(_ enabled: Bool) {
        guard !aiDisabled else {
            if courseImportUseAI { courseImportUseAI = false }
            return
        }
        if enabled, !requireDeepSeekKey(for: String(localized: "AI 识别网页")) { return }
        courseImportUseAI = enabled
    }

    func startCourseImport(interactive: Bool = true) {
        guard !isBusy else {
            rejectCourseImport(String(localized: "已有自动化正在运行，请先停止。"))
            return
        }
        guard courseImportScheduleEnabled || courseImportExamEnabled else {
            rejectCourseImport(String(localized: "请至少开启“录入课表”或“录入考试”。"))
            return
        }
        let doSchedule = courseImportScheduleEnabled
        let doExam = courseImportExamEnabled
        let configuredURL = courseImportURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cookieHeader = courseImportCookieHeader
        let scope = courseImportScope.rawValue
        let useAI = courseImportUseAI
        let weekStart = courseImportWeekStart.trimmingCharacters(in: .whitespacesAndNewlines)
        let examURLString = courseImportExamURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveExamURL = examURLString.isEmpty ? configuredURL : examURLString

        if useAI {
            guard requireDeepSeekKey(for: String(localized: "AI 识别网页")) else { return }
            if doSchedule {
                guard !configuredURL.isEmpty,
                      let url = URL(string: configuredURL),
                      url.scheme == "http" || url.scheme == "https" else {
                    rejectCourseImport(String(localized: "请先在设置里填写有效的课表页面网址。"))
                    return
                }
            }
            if doExam {
                guard !effectiveExamURL.isEmpty,
                      let url = URL(string: effectiveExamURL),
                      url.scheme == "http" || url.scheme == "https" else {
                    rejectCourseImport(String(localized: "请先在设置里填写有效的考试页面网址。"))
                    return
                }
            }
            guard requireAIUsagePermit(for: String(localized: "AI 识别网页"),
                                       interactive: interactive) else { return }
        }
        guard let script = PythonRuntime.script("course_importer.py", in: "CourseImport") else {
            rejectCourseImport(String(localized: "找不到课程录入脚本。"))
            return
        }

        courseImportRunScope = courseImportScope
        courseImportRunScheduleEnabled = doSchedule
        courseImportRunExamEnabled = doExam
        courseImportRunUseAI = useAI
        captureCourseWindowState()
        courseImportRunning = true
        progressFinishing = false
        progressFinishStartedAt = nil
        courseImportCancelled = false
        courseImportPhase = "fetch"
        courseImportStageStartedAt = Date()
        courseImportMessage = useAI
            ? (doSchedule ? String(localized: "正在读取课表网页…") : String(localized: "正在读取考试网页…"))
            : String(format: String(localized: "正在查询%@…"), courseImportContentSummary)
        logEvent(String(localized: "课程录入开始"))

        if useAI {
            let courseURL = URL(string: configuredURL)
            let examURL = URL(string: effectiveExamURL)
            readCoursePages(courseURL: courseURL, examURL: examURL,
                            doSchedule: doSchedule, doExam: doExam) { [weak self] result in
                guard let self else { return }
                guard !self.courseImportCancelled else { return }
                switch result {
                case .failure(let error):
                    self.finishCourseImportBeforeStart(error.localizedDescription)
                case .success(let paths):
                    self.courseImportMessage = String(localized: "正在用 AI 识别课表…")
                    // 不要在这里重置阶段开始时间：页面读取已经占用了第一段进度。
                    self.runCourseImportScript(script: script,
                                               doSchedule: doSchedule,
                                               doExam: doExam,
                                               configuredURL: configuredURL,
                                               cookieHeader: cookieHeader,
                                               scope: scope,
                                               weekStart: weekStart,
                                               pageJSON: paths.0,
                                               examPageJSON: paths.1)
                }
            }
            return
        }

        runCourseImportScript(script: script,
                              doSchedule: doSchedule,
                              doExam: doExam,
                              configuredURL: configuredURL,
                              cookieHeader: cookieHeader,
                              scope: scope,
                              weekStart: weekStart,
                              pageJSON: nil,
                              examPageJSON: nil)
    }

    /// 依次读取课表页和考试页；考试页与课表页相同时直接复用同一份内容。
    private func readCoursePages(courseURL: URL?, examURL: URL?,
                                 doSchedule: Bool, doExam: Bool,
                                 completion: @escaping (Result<(String?, String?), Error>) -> Void) {
        var coursePagePath: String?
        var examPagePath: String?

        func writePage(_ page: [String: Any], name: String) throws -> String {
            let path = NSTemporaryDirectory() + name
            let data = try JSONSerialization.data(withJSONObject: page, options: [])
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            return path
        }

        func readExamPage() {
            guard doExam else {
                completion(.success((coursePagePath, examPagePath)))
                return
            }
            guard let examURL else {
                completion(.failure(CoursePageReader.ReaderError.invalidURL))
                return
            }
            if doSchedule, examURL == courseURL, let coursePagePath {
                examPagePath = coursePagePath
                completion(.success((coursePagePath, examPagePath)))
                return
            }
            self.courseImportMessage = String(localized: "正在读取考试网页…")
            let reader = CoursePageReader()
            coursePageReader = reader
            reader.read(url: examURL) { [weak self] result in
                guard let self else { return }
                self.coursePageReader = nil
                guard !self.courseImportCancelled else { return }
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success(let page):
                    do {
                        examPagePath = try writePage(page, name: "al_exam_page.json")
                        completion(.success((coursePagePath, examPagePath)))
                    } catch {
                        completion(.failure(error))
                    }
                }
            }
        }

        func readCoursePage() {
            guard doSchedule else {
                readExamPage()
                return
            }
            guard let courseURL else {
                completion(.failure(CoursePageReader.ReaderError.invalidURL))
                return
            }
            let reader = CoursePageReader()
            coursePageReader = reader
            reader.read(url: courseURL) { [weak self] result in
                guard let self else { return }
                self.coursePageReader = nil
                guard !self.courseImportCancelled else { return }
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success(let page):
                    do {
                        coursePagePath = try writePage(page, name: "al_course_page.json")
                        readExamPage()
                    } catch {
                        completion(.failure(error))
                    }
                }
            }
        }

        readCoursePage()
    }

    /// 运行前的失败必须可见：课程录入页常驻提示 + 系统通知 + 运行记录。
    private func rejectCourseImport(_ message: String) {
        courseImportMessage = message
        alertMessage = message
        logEvent(String(format: String(localized: "课程录入未开始：%@"), message))
    }

    private func finishCourseImportBeforeStart(_ message: String) {
        courseImportRunning = false
        progressFinishing = false
        progressFinishStartedAt = nil
        stopCourseImportProgressMonitor()
        courseImportMessage = String(format: String(localized: "失败：%@"), message)
        logEvent(String(format: String(localized: "课程录入失败：%@"), message))
        AutomationNotifier.shared.showCourseImportFailure(message)
        restoreCourseWindowState()
    }

    private func runCourseImportScript(script: URL,
                                       doSchedule: Bool,
                                       doExam: Bool,
                                       configuredURL: String,
                                       cookieHeader: String,
                                       scope: String,
                                       weekStart: String,
                                       pageJSON: String?,
                                       examPageJSON: String?) {
        let fm = FileManager.default
        let resultPath = NSTemporaryDirectory() + "al_course_import_result.json"
        try? fm.removeItem(atPath: resultPath)
        let courseProgressPath = NSTemporaryDirectory() + "al_course_import_progress.json"
        try? fm.removeItem(atPath: courseProgressPath)
        let box = courseImportProcessBox
        box.reset()
        startCourseImportProgressMonitor(path: courseProgressPath)
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: PythonRuntime.executable)
            var arguments = [script.path, "--result", resultPath, "--scope", scope, "--progress", courseProgressPath]
            if !weekStart.isEmpty { arguments += ["--week-start", weekStart] }
            if let pageJSON { arguments += ["--page-json", pageJSON] }
            if let examPageJSON { arguments += ["--exam-page-json", examPageJSON] }
            if !doSchedule { arguments.append("--no-schedule") }
            if !doExam { arguments.append("--no-exam") }
            p.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env["AL_COURSE_URL"] = configuredURL
            env["AL_COURSE_COOKIES"] = cookieHeader
            p.environment = env
            guard box.begin(p) else { return }
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
            do {
                try p.run(); p.waitUntilExit(); box.finish(p)
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let data = try? Data(contentsOf: URL(fileURLWithPath: resultPath))
                let result = data.flatMap { try? JSONDecoder().decode(CourseImportResult.self, from: $0) }
                DispatchQueue.main.async {
                    if self.courseImportCancelled {
                        self.courseImportRunning = false
                        self.stopCourseImportProgressMonitor()
                        self.restoreCourseWindowState()
                        return
                    }
                    self.beginProgressFinish {
                    self.courseImportRunning = false
                    self.stopCourseImportProgressMonitor()
                    self.restoreCourseWindowState()
                    if let result {
                        self.courseImportMessage = result.ok
                            ? String(format: String(localized: "课程录入完成：课程 %lld 项，考试 %lld 项"), result.course_added, result.exam_added)
                            : String(format: String(localized: "课程录入失败：%@"), result.message)
                        self.logEvent(self.courseImportMessage)
                        AutomationNotifier.shared.showCourseImportCompletion(result)
                    } else {
                        self.courseImportMessage = String(format: String(localized: "失败：%@"), String(out.suffix(300)))
                        self.logEvent(String(format: String(localized: "课程录入失败：%@"), String(out.suffix(300))))
                        AutomationNotifier.shared.showCourseImportFailure(String(out.suffix(300)))
                    }
                    try? FileManager.default.removeItem(atPath: resultPath)
                    if let pageJSON { try? FileManager.default.removeItem(atPath: pageJSON) }
                    if let examPageJSON { try? FileManager.default.removeItem(atPath: examPageJSON) }
                    }
                }
            } catch {
                box.finish(p)
                DispatchQueue.main.async {
                    if self.courseImportCancelled {
                        self.courseImportRunning = false
                        self.stopCourseImportProgressMonitor()
                        self.restoreCourseWindowState()
                        return
                    }
                    self.beginProgressFinish {
                    self.courseImportRunning = false
                    self.stopCourseImportProgressMonitor()
                    self.restoreCourseWindowState()
                    self.courseImportMessage = String(format: String(localized: "失败：%@"), error.localizedDescription)
                    self.logEvent(String(format: String(localized: "课程录入失败：%@"), error.localizedDescription))
                    AutomationNotifier.shared.showCourseImportFailure(error.localizedDescription)
                    if let pageJSON { try? FileManager.default.removeItem(atPath: pageJSON) }
                    if let examPageJSON { try? FileManager.default.removeItem(atPath: examPageJSON) }
                    }
                }
            }
        }
    }

    /// 教务系统也只能通过登录窗口登录；关闭窗口时把 Cookie 会话交给课程录入脚本。
    func openCourseImportLoginWindow() {
        guard !courseImportURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            alertMessage = String(localized: "请先在设置里填写你所在学校的课表页面网址。")
            return
        }
        guard let url = URL(string: courseImportURL),
              url.scheme == "http" || url.scheme == "https" else {
            alertMessage = String(localized: "课表网址无效。")
            return
        }
        EmbeddedLoginWindow.presentCourseImport(url: url) { [weak self] cookies in
            guard let self else { return }
            let host = url.host ?? ""
            let relevant = cookies.filter { cookie in
                let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
                guard !domain.isEmpty else { return false }
                return host == domain
                    || host.hasSuffix("." + domain)
            }
            let header = relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            guard !header.isEmpty else {
                self.courseImportLoggedIn = false
                self.alertMessage = String(localized: "登录窗口已关闭，但没有拿到教务系统会话，请重新打开并完成登录。")
                return
            }
            self.courseImportCookieHeader = header
            _ = CourseImportSessionKeychain.save(header)
            self.courseImportLoggedIn = true
            AutomationNotifier.shared.showNotice(title: String(localized: "教务系统"), body: String(localized: "登录会话已保存，可以运行课程录入了。"))
        }
    }

    func clearCourseImportSession() {
        courseImportCookieHeader = ""
        courseImportLoggedIn = false
        CourseImportSessionKeychain.delete()
    }

    func cancelCourseImport() {
        guard courseImportRunning else { return }
        courseImportCancelled = true
        coursePageReader?.cancel()
        coursePageReader = nil
        courseImportProcessBox.cancel()
        courseImportRunning = false
        progressFinishing = false
        progressFinishStartedAt = nil
        stopCourseImportProgressMonitor()
        courseImportMessage = String(localized: "已停止。")
        restoreCourseWindowState()
    }

    @discardableResult
    func startScheduleExtraction(dailyKey: String? = nil, skipIdle: Bool = false,
                                 interactive: Bool = true) -> Bool {
        if skipIdle {
            delayedScheduleWorkItem?.cancel()
            delayedScheduleWorkItem = nil
            clearScheduleDelay()
        }
        guard !isRunning else {
            scheduleMessage = String(localized: "已有课程自动化正在运行，请先停止。")
            return false
        }
        guard !scheduleRunning else { return false }
        // 没有提取过、或聊天记录文件已被清理时，「整理写入的记录」不能单独运行。
        if !scheduleExtractChats && !ChatLogCleaner.hasRecords() {
            refreshScheduleChatLogAvailability()
            scheduleMessage = String(localized: "聊天记录文件已清理，无法单独运行“整理写入的记录”；请先勾选“提取聊天记录”重新提取。")
            return false
        }
        if scheduleExtractChats && !scheduleOrganizeRecords {
            scheduleOrganizeRecords = true
        }
        if scheduleExtractChats && !AccessibilityPermission.trusted {
            AccessibilityPermission.request()
            alertMessage = String(localized: "聊天提取需要辅助功能权限。请在“系统设置 → 隐私与安全性 → 辅助功能”中勾选“自动化指令”，然后重新运行。")
            return false
        }
        guard scheduleExtractChats || scheduleOrganizeRecords else {
            scheduleMessage = String(localized: "请至少选择一个步骤。")
            return false
        }
        if (scheduleExtractChats || scheduleOrganizeRecords) && selectedChatApps.isEmpty {
            scheduleMessage = scheduleExtractChats
                ? String(localized: "请至少选择一个要提取的聊天软件。")
                : String(localized: "请至少选择一个要整理写入的聊天软件。")
            return false
        }
        // 提取和整理都要 DeepSeek 解析报告；每日定时（dailyKey 非空）静默失败，
        // 只有用户自己点运行时才弹「去配置」。
        if dailyKey == nil,
           !requireDeepSeekKey(for: String(localized: "聊天日程提取")) {
            return false
        }
        // 每日定时 / 无人值守静默跳过；用户手动运行才弹「仍要运行」确认框。
        guard requireAIUsagePermit(for: String(localized: "聊天日程提取"),
                                   interactive: interactive && dailyKey == nil) else {
            return false
        }
        scheduleResumeApplication = NSWorkspace.shared.frontmostApplication
        let fm = FileManager.default
        let stamp = DateFormatter(); stamp.dateFormat = "yyyy-MM-dd_HHmmss"
        let logRoot = AppPaths.dataDirectory + "/chatlogs"
        try? fm.createDirectory(atPath: logRoot, withIntermediateDirectories: true)
        if scheduleExtractChats {
            clearOldChatLogs()
            refreshScheduleChatLogAvailability()
        }
        let runDir = logRoot + "/" + stamp.string(from: Date())
        let exportScript = PythonRuntime.script("export_chats.py", in: "Schedule")
        let agentScript = PythonRuntime.script("schedule_agent.py", in: "Schedule")
        let doExtract = scheduleExtractChats
        let doOrganize = scheduleOrganizeRecords
        let unattended = doExtract && scheduleUnattended
        let operation = unattended
            ? String(localized: "正在后台提取聊天记录")
            : (doExtract ? String(localized: "正在提取聊天记录") : String(localized: "正在整理和更新日程"))
        dailyRunKeyInProgress = dailyKey
        // 无人值守不再要求电脑连续空闲 1 分钟；后台驱动会在检测到前台操作时自动让出。
        let needsIdleWait = !unattended && !skipIdle && doExtract && IdleMonitor.seconds() < uiIdleThreshold
        scheduleProcessBox.reset()
        let processBox = scheduleProcessBox
        scheduleRunExtractChats = doExtract
        scheduleRunOrganizeRecords = doOrganize
        scheduleRunUnattended = unattended
        // 无人值守：聊天 App 自己抢前台时（微信加载服务号网页等），
        // 由前台守卫立刻把焦点还给用户原来的 App。
        if unattended {
            FrontGuard.shared.start(keeper: scheduleResumeApplication)
        } else {
            FrontGuard.shared.stop()
        }
        scheduleRunApps = selectedChatApps
        scheduleCancelled = false
        scheduleRunning = true
        progressFinishing = false
        progressFinishStartedAt = nil
        schedulePhase = needsIdleWait ? .waitingForIdle : (doExtract ? .extracting : .organizing)
        scheduleStageIndex = doExtract ? 0 : max(0, selectedChatApps.count)
        scheduleStageStartedAt = Date()
        progressClock = Date()
        AutomationNotifier.shared.begin(name: String(localized: "聊天日程提取"), body: needsIdleWait ? String(localized: "正在等待电脑空闲 1 分钟后开始提取聊天记录。") : operation, allowDelay: dailyKey != nil)
        // Status is rendered by the monitor; keep the banner for errors only.
        scheduleMessage = ""
        let skipChatKeywords = chatFilterKeywords
        // 本次运行开始时的快照：运行中再改「AI分析」不影响已经开始的提取。
        let aiAnalysis = scheduleAIAnalysis
        let selectedApps = selectedChatApps
        let loginTimeout = chatLoginTimeout
        let progressPath = runDir + "/.schedule_progress.json"
        try? FileManager.default.createDirectory(atPath: runDir, withIntermediateDirectories: true)
        try? "{\"state\":\"starting\",\"app\":\"\",\"chat\":\"\"}".data(using: .utf8)?.write(to: URL(fileURLWithPath: progressPath))
        startProgressMonitor(path: progressPath)
        DispatchQueue.global(qos: .userInitiated).async {
            func run(_ exe: String, _ args: [String]) -> (Int32, String) {
                let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
                guard processBox.begin(p) else { return (-2, "cancelled") }
                let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
                do {
                    try p.run(); p.waitUntilExit()
                    processBox.finish(p)
                    return (p.terminationStatus, String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
                } catch {
                    processBox.finish(p)
                    return (-1, error.localizedDescription)
                }
            }
            var outDir = ""
            var err = ""
            var loginFailures: [String] = []
            var loginFailureKeys: [String] = []
            var extractedChats = 0
            if doExtract && needsIdleWait {
                while IdleMonitor.seconds() < uiIdleThreshold {
                    if processBox.isCancelled { err = "cancelled"; break }
                    Thread.sleep(forTimeInterval: 2.0)
                }
                if err.isEmpty {
                    DispatchQueue.main.async {
                        self.schedulePhase = .extracting
                        self.scheduleStageIndex = 0
                        self.scheduleStageStartedAt = Date()
                        AutomationNotifier.shared.begin(name: String(localized: "聊天日程提取"), body: operation, allowDelay: dailyKey != nil)
                    }
                }
            }
            if let dailyKey, err.isEmpty {
                UserDefaults.standard.set(dailyKey, forKey: "native_scheduleDailyLastDate")
            }
            if doExtract && err.isEmpty {
                if let script = exportScript {
                    var args = [script.path, "--apps", selectedApps.joined(separator: ","), "--out", runDir, "--max-chats", "60", "--max-scrolls", "40", "--max-pages", "12", "--skip-keywords", skipChatKeywords, "--login-timeout", String(loginTimeout), "--progress", progressPath]
                    if unattended { args.append("--unattended") }
                    if aiAnalysis { args.append("--ai-analysis") }
                    let r = run(PythonRuntime.executable, args)
                    outDir = runDir
                    if r.0 != 0 { err = r.1 }
                    // The export script keeps going when one app is logged out,
                    // so the per-app result has to come from its report.
                    let reportURL = URL(fileURLWithPath: runDir + "/export_report.json")
                    if let data = try? Data(contentsOf: reportURL),
                       let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        loginFailures = report["login_failures"] as? [String] ?? []
                        loginFailureKeys = report["login_failure_keys"] as? [String] ?? []
                        if let apps = report["apps"] as? [String: Any] {
                            for value in apps.values {
                                if let app = value as? [String: Any],
                                   let chats = app["chats"] as? [Any] {
                                    extractedChats += chats.count
                                }
                            }
                        }
                    }
                } else { err = String(localized: "找不到聊天导出脚本") }
            }
            if doOrganize && err.isEmpty {
                DispatchQueue.main.async {
                    self.schedulePhase = .organizing
                    self.scheduleStageIndex = self.scheduleRunExtractChats ? self.scheduleRunApps.count : 0
                    self.scheduleStageStartedAt = Date()
                    self.scheduleMessage = ""
                    AutomationNotifier.shared.begin(name: String(localized: "聊天日程提取"), body: String(localized: "正在整理和更新日程"), allowDelay: dailyKey != nil)
                }
                if let script = agentScript {
                    var args = [script.path]
                    if !outDir.isEmpty { args += ["--logs", outDir] }
                    args += ["--apps", selectedApps.joined(separator: ",")]
                    if !doExtract { args.append("--organize-only") }
                    if aiAnalysis { args.append("--ai-analysis") }
                    let r = run(PythonRuntime.executable, args)
                    if r.0 != 0 { err = r.1 }
                } else { err = String(localized: "找不到日程提取脚本") }
            }
            DispatchQueue.main.async {
                self.beginProgressFinish {
                    self.scheduleRunning = false
                self.stopProgressMonitor()
                self.dailyRunKeyInProgress = nil
                self.schedulePhase = .idle
                self.refreshScheduleChatLogAvailability()
                self.reloadScheduleReport()
                self.reloadUpcomingExams()
                let wasCancelled = self.scheduleCancelled
                let failures = loginFailures
                let unattendedRun = self.scheduleRunUnattended
                FrontGuard.shared.stop()
                AutomationNotifier.shared.end()
                if !failures.isEmpty && !unattendedRun {
                    // 普通模式登录失败：把登录窗口抬到前台，用户可直接登录。
                    self.scheduleResumeApplication = nil
                    self.bringChatLoginWindowsToFront(loginFailureKeys)
                } else {
                    // 无人值守：所有窗口都留在后台，失败只发系统通知。
                    self.restoreScheduleFrontmost()
                }
                if wasCancelled {
                    self.scheduleCancelled = false
                    self.scheduleMessage = ""
                } else {
                    self.scheduleMessage = (err.isEmpty || err == "cancelled") ? "" : String(format: String(localized: "处理失败：%@"), String(err.suffix(300)))
                }
                if !failures.isEmpty {
                    AutomationNotifier.shared.showChatLoginFailed(apps: failures, seconds: loginTimeout)
                }
                if !wasCancelled && err.isEmpty && (failures.isEmpty || extractedChats > 0) {
                    let report = self.scheduleReport
                    AutomationNotifier.shared.showScheduleCompletion(
                        created: report?.created.count ?? 0,
                        pending: report?.pending.count ?? 0,
                        voluntary: self.scheduleVoluntaryEntries.count
                    )
                }
                }
            }
        }
        return true
    }

    func saveDeepSeekKey() {
        let key = deepSeekKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            alertMessage = String(localized: "请输入 DeepSeek API key。")
            return
        }
        if KeychainStore.save(key) {
            hasDeepSeekKey = true
            defaults.set(true, forKey: "native_hasDeepSeekKey")
            deepSeekKeyDraft = ""
            aiTestMessage = String(localized: "已保存到本机钥匙串。")
            refreshAIStats()
            refreshAIAdviceIfNeeded(force: true)
        } else {
            aiTestMessage = String(localized: "保存失败，请重试。")
        }
    }

    func removeDeepSeekKey() {
        KeychainStore.delete()
        hasDeepSeekKey = false
        defaults.set(false, forKey: "native_hasDeepSeekKey")
        deepSeekKeyDraft = ""
        aiTestMessage = String(localized: "已移除本机保存的 key。")
        aiBalance = nil
        aiStatsError = ""
        aiStatsRefreshedAt = nil
        aiStatsLoading = false
    }

    func testDeepSeekKey() {
        let key = (deepSeekKeyDraft.isEmpty ? KeychainStore.read() : deepSeekKeyDraft) ?? ""
        guard !key.isEmpty else {
            aiTestMessage = String(localized: "请先输入 API key。")
            return
        }
        guard requireAIUsagePermit(for: String(localized: "AI 连接测试")) else { return }
        aiTesting = true
        aiTestMessage = String(localized: "正在连接 DeepSeek…")
        var request = URLRequest(url: URL(string: "https://api.deepseek.com/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": "deepseek-chat",
            "messages": [["role": "user", "content": "只回复 OK"]],
            "max_tokens": 5,
            "temperature": 0
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.aiTesting = false
                if let error {
                    self.aiTestMessage = String(format: String(localized: "连接失败：%@"), error.localizedDescription)
                    return
                }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200, let data,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let usage = obj["usage"] as? [String: Any] {
                        AIUsageLedger.record(source: "test",
                                             model: obj["model"] as? String ?? "deepseek-chat",
                                             usage: usage)
                        self.aiUsage = AIUsageLedger.today()
                        self.syncWidgetAIControl()
                    }
                    if obj["choices"] != nil {
                        self.hasDeepSeekKey = true
                        self.aiTestMessage = String(localized: "连接成功，key 可用。")
                    } else {
                        self.aiTestMessage = String(localized: "DeepSeek 返回格式无法解析。")
                    }
                } else {
                    let msg = data.flatMap { String(data: $0, encoding: .utf8) }?.prefix(200) ?? ""
                    self.aiTestMessage = String(format: String(localized: "DeepSeek 返回 %lld。%@"), code, String(msg))
                }
            }
        }.resume()
    }

    /// 打开 DeepSeek 官方充值页，使用当前默认浏览器。
    func openDeepSeekTopUp() {
        guard let url = URL(string: "https://platform.deepseek.com/top_up") else { return }
        NSWorkspace.shared.open(url)
    }

    /// 汇总本机今日用量，并向 DeepSeek 查询账户余额。
    func refreshAIStats() {
        aiUsage = AIUsageLedger.today()
        syncWidgetAIControl()
        guard let key = KeychainStore.read(), !key.isEmpty else {
            aiBalance = nil
            aiStatsError = ""
            return
        }
        guard !aiStatsLoading else { return }
        guard let url = URL(string: "https://api.deepseek.com/user/balance") else { return }
        aiStatsLoading = true
        aiStatsError = ""
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.aiStatsLoading = false
                guard self.hasDeepSeekKey else { return }
                self.aiUsage = AIUsageLedger.today()
                self.syncWidgetAIControl()
                if let error {
                    self.aiStatsError = String(format: String(localized: "余额获取失败：%@"), error.localizedDescription)
                    return
                }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200, let data,
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    let msg = data.flatMap { String(data: $0, encoding: .utf8) }?.prefix(120) ?? ""
                    if code == 401 {
                        self.aiStatsError = String(localized: "API key 无效或已过期，无法查询余额。")
                    } else {
                        self.aiStatsError = String(format: String(localized: "余额获取失败：HTTP %lld。%@"), code, String(msg))
                    }
                    return
                }
                let raw = root["balance_infos"] as? [[String: Any]] ?? []
                let entries: [AIBalanceEntry] = raw.compactMap { item in
                    guard let currency = item["currency"] as? String, !currency.isEmpty else { return nil }
                    func text(_ field: String) -> String {
                        if let s = item[field] as? String { return s }
                        if let n = item[field] as? NSNumber { return n.stringValue }
                        return "0.00"
                    }
                    return AIBalanceEntry(currency: currency,
                                          total: text("total_balance"),
                                          granted: text("granted_balance"),
                                          toppedUp: text("topped_up_balance"))
                }
                guard !entries.isEmpty else {
                    self.aiStatsError = String(localized: "余额接口没有返回币种信息。")
                    return
                }
                let available: Bool
                if let flag = root["is_available"] as? Bool {
                    available = flag
                } else if let flag = root["is_available"] as? NSNumber {
                    available = flag.boolValue
                } else {
                    available = true
                }
                self.aiBalance = AIBalanceSnapshot(available: available, entries: entries, fetchedAt: Date())
                self.aiStatsRefreshedAt = Date()
                self.aiStatsError = ""
            }
        }.resume()
    }

    func clearCaches() {
        let result = CacheCleaner.clear()
        if result.count == 0 {
            cacheMessage = String(localized: "没有发现可清理的缓存。")
        } else {
            let size = ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file)
            cacheMessage = String(format: String(localized: "已清理 %lld 项缓存，释放 %@。"), result.count, size)
        }
        refreshStatus()
    }

    // MARK: - 聊天记录清理

    /// 重新检查聊天记录是否还在。清理后「整理写入的记录」卡片必须变为不可用，
    /// 下一次提取成功（产生 transcript）后才会恢复可用。
    func refreshScheduleChatLogAvailability() {
        let available = ChatLogCleaner.hasRecords()
        if scheduleChatLogsAvailable != available {
            scheduleChatLogsAvailable = available
        }
        if !available && !scheduleExtractChats && scheduleOrganizeRecords {
            scheduleOrganizeRecords = false
        }
    }

    /// 设置 → 高级 → 清理聊天记录文件。只在确实没有日程提取在运行时执行。
    func clearScheduleChatLogFiles() {
        guard !scheduleRunning else {
            chatLogCleanupMessage = String(localized: "聊天日程提取正在运行，请先等待完成或停止后再清理。")
            return
        }
        let result = ChatLogCleaner.clear()
        refreshScheduleChatLogAvailability()
        if result.failedCount > 0 {
            chatLogCleanupMessage = String(localized: "有聊天记录文件未能清理，请重试。")
        } else if result.fileCount == 0 {
            chatLogCleanupMessage = String(localized: "没有发现可清理的聊天记录文件。")
        } else {
            let size = ByteCountFormatter.string(fromByteCount: result.byteCount, countStyle: .file)
            chatLogCleanupMessage = String(format: String(localized: "已清理 %lld 个聊天记录文件，释放 %@。"), result.fileCount, size)
        }
        logEvent(chatLogCleanupMessage)
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }

    private func saveCourses() {
        if let data = try? JSONEncoder().encode(customCourses) {
            defaults.set(data, forKey: "native_customCourses")
        }
    }
}
