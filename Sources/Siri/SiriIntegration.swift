// 自动化指令 · Siri Integration
// 把两个真实动作暴露成 Siri 工具，并同时提供零配置的 App Shortcuts：
//   1. 运行用户在「自动化中心」里已经安装的自动化；
//   2. 读取日程看板里由 AI 给出的「当下行动建议」。
// Siri 模型只能看到 App Intents 元数据里的标题、说明、参数和实体属性；
// 因此这里把“做什么、影响什么、什么时候不能用”写在共享元数据里。

import AppIntents
import Foundation

// MARK: - 错误

/// Siri 会原样读出 `CustomLocalizedStringResourceConvertible` 的错误文本；
/// 模型本身已经是 App 里已经本地化好的句子。
@available(macOS 27.3, *)
struct SiriIntentFailure: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: message)
    }
}

// MARK: - 已安装自动化实体

@available(macOS 27.3, *)
struct AutomationEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "自动化"
    static let defaultQuery = AutomationEntityQuery()

    /// 内置自动化的稳定 id：mooc / yuketang / schedule / courseImport。
    var id: String
    var automationName: String
    var purpose: String

    /// 只用于 Siri 卡片上的图标，不需要给模型当作文字内容读取。
    var symbol: String

    @ComputedProperty(title: "名称",
                      description: "自动化在“自动化指令”里的显示名称，例如“聊天日程提取”。")
    var name: String { automationName }

    @ComputedProperty(title: "用途",
                      description: "这个自动化在“自动化指令”里会做什么，例如播放课程视频或把课表写入日历。")
    var summary: String { purpose }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)",
                              subtitle: "\(summary)",
                              image: .init(systemName: symbol))
    }
}

/// 自动化数量很少且有固定上限，用枚举查询让 Siri 在需要时直接拿到
/// “此刻已经安装”的全部候选，而不是让模型编一个名字。
@available(macOS 27.3, *)
struct AutomationEntityQuery: EnumerableEntityQuery {
    @Dependency private var model: AppModel

    func allEntities() async throws -> [AutomationEntity] {
        await MainActor.run {
            model.installedAutomationEntries.compactMap { entry -> AutomationEntity? in
                guard case .builtin(let id) = entry.kind,
                      model.installedAutomations.contains(id),
                      AutomationInstallStore.isBuiltinInstalled(id) else { return nil }
                return AutomationEntity(id: id,
                                        automationName: model.automationName(id),
                                        purpose: model.automationSubtitle(id),
                                        symbol: model.automationIcon(id))
            }
        }
    }

    func entities(for identifiers: [String]) async throws -> [AutomationEntity] {
        let all = try await allEntities()
        let wanted = Set(identifiers)
        return all.filter { wanted.contains($0.id) }
    }
}

// MARK: - 运行自动化

@available(macOS 27.3, *)
struct AutomationRunResultEntity: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "自动化运行结果"

    var id: String = ""
    var automationName: String = ""
    var started: Bool = false
    var resultMessage: String = ""

    @ComputedProperty(title: "自动化", description: "本次启动的自动化名称。")
    var automation: String { automationName }

    @ComputedProperty(title: "已启动", description: "为真表示启动请求已经发出，自动化开始运行。")
    var didStart: Bool { started }

    @ComputedProperty(title: "说明", description: "给用户的简短结果说明。")
    var message: String { resultMessage }

    init() {}

    init(id: String, automationName: String, started: Bool, message: String) {
        self.id = id
        self.automationName = automationName
        self.started = started
        self.resultMessage = message
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(automationName)", subtitle: "\(message)")
    }
}

@available(macOS 27.3, *)
@AppIntent(.tool)
struct RunAutomationIntent {
    static let title: LocalizedStringResource = "运行自动化"
    static let description = IntentDescription(
        "启动“自动化指令”里已经安装的一个自动化。所选自动化会按用户保存的设置在本机打开 Safari、播放课程视频，或读取聊天记录、课表并写入系统日历；具体做什么由参数里选中的自动化及其“用途”决定。同一时间只能运行一个自动化，已有任务时会说明原因。",
        searchKeywords: ["自动化", "运行", "开始", "课程", "播放", "日程", "run", "start"]
    )

    static var parameterSummary: some ParameterSummary {
        Summary("运行 \(\.$automation)")
    }

    @Parameter(title: "自动化",
               description: "要运行的已安装自动化，例如“聊天日程提取”“中国大学MOOC”或“课程录入”。")
    var automation: AutomationEntity

    @Dependency private var model: AppModel

    @MainActor
    func perform() async throws -> some ReturnsValue<AutomationRunResultEntity> & ProvidesDialog {
        if let failure = model.startAutomationForSiri(automation.id) {
            throw SiriIntentFailure(message: failure)
        }
        let message: LocalizedStringResource = "已开始运行\(automation.name)。"
        let result = AutomationRunResultEntity(id: automation.id,
                                               automationName: automation.name,
                                               started: true,
                                               message: String(localized: message))
        return .result(value: result, dialog: IntentDialog(message))
    }
}

// MARK: - 当下 AI 建议

@available(macOS 27.3, *)
struct AdviceReportEntity: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "当下行动建议"

    /// 用生成时间作为本次建议的标识；它是系统生成的稳定字符串。
    var id: String = ""
    var suggestionTexts: [String] = []
    var generatedAtValue: String = ""
    var stale: Bool = false
    var warningText: String = ""

    @ComputedProperty(title: "建议",
                      description: "按“最该先做”到“其次”的顺序排列的 AI 建议，最多三条，每条是一句可以立刻执行的行动。")
    var suggestions: [String] { suggestionTexts }

    @ComputedProperty(title: "生成时间",
                      description: "这条建议生成时的时间，格式为 yyyy-MM-dd'T'HH:mm:ss，使用用户本地时区。")
    var generatedAt: String { generatedAtValue }

    @ComputedProperty(title: "是否较旧",
                      description: "为真表示这次没能生成新建议，返回的是上一次保存在本机日程看板里的建议。")
    var isStale: Bool { stale }

    @ComputedProperty(title: "提示",
                      description: "没有生成新建议时给用户的原因说明；新建议生成成功时为空。")
    var warning: String { warningText }

    init() {}

    init(id: String, suggestions: [String], generatedAt: String, isStale: Bool, warning: String) {
        self.id = id
        self.suggestionTexts = suggestions
        self.generatedAtValue = generatedAt
        self.stale = isStale
        self.warningText = warning
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(suggestions.first ?? "")")
    }
}

@available(macOS 27.3, *)
@AppIntent(.tool)
struct GetCurrentAdviceIntent {
    static let title: LocalizedStringResource = "查看当下建议"
    static let description = IntentDescription(
        "读取“自动化指令”日程看板里由 AI 给出的当下行动建议，按最该先做的顺序返回。它会根据系统日历中过去七天到未来七天的日程和当前时刻生成建议；不会修改日历。没有可用的新建议时会返回上一次保存的建议并说明原因。",
        searchKeywords: ["建议", "现在该做什么", "下一步", "日程", "计划", "advice", "what should I do"]
    )

    @Dependency private var model: AppModel

    @MainActor
    func perform() async throws -> some ReturnsValue<AdviceReportEntity> & ProvidesDialog {
        let outcome = await model.adviceForSiri()
        guard let content = outcome.content else {
            throw SiriIntentFailure(message: outcome.error
                ?? String(localized: "还没有当下建议。请打开“自动化指令”的日程看板后再试。"))
        }
        let suggestions = content.suggestions.map(\.text)
        let warning = outcome.error ?? ""
        let report = AdviceReportEntity(id: content.generatedAt,
                                        suggestions: suggestions,
                                        generatedAt: content.generatedAt,
                                        isStale: outcome.isStale,
                                        warning: warning)
        let numbered = suggestions.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")
        let dialog: LocalizedStringResource
        if outcome.isStale && !warning.isEmpty {
            dialog = "以下是最新一次保存的建议（\(warning)）：\n\(numbered)"
        } else if outcome.isStale {
            dialog = "以下是最新一次保存的建议：\n\(numbered)"
        } else {
            dialog = "现在的行动建议：\n\(numbered)"
        }
        return .result(value: report, dialog: IntentDialog(dialog))
    }
}

// MARK: - App Shortcuts（Siri 与“快捷指令”的零配置入口）

@available(macOS 27.3, *)
struct AutomationCommandsShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunAutomationIntent(),
            phrases: [
                "在\(.applicationName)中运行\(\.$automation)",
                "用\(.applicationName)运行\(\.$automation)"
            ],
            shortTitle: "运行自动化",
            systemImageName: "play.circle"
        )
        AppShortcut(
            intent: GetCurrentAdviceIntent(),
            phrases: [
                "问问\(.applicationName)现在该做什么",
                "看看\(.applicationName)的当下建议"
            ],
            shortTitle: "当下建议",
            systemImageName: "sparkles"
        )
    }

    static var shortcutTileColor: ShortcutTileColor { .lightBlue }
}

/// 安装/卸载内置自动化后，让系统重新展开 App Shortcut 里的动态实体参数。
@available(macOS 27.3, *)
enum SiriShortcutUpdater {
    static func refresh() {
        AutomationCommandsShortcuts.updateAppShortcutParameters()
    }
}
