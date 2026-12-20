// 自动化指令 · AIAdviceCache
// 「建议」的模型，以及桌面小组件读取的共享快照。
// 主应用和小组件扩展都会编译这个文件，所以这里只依赖 Foundation。

import Foundation

/// 一条“建议”卡片里的具体行动。它不是日程条目，因此独立于 ScheduleEntry。
struct AIAdviceSuggestion: Codable, Equatable {
    var text: String
    /// 从 CardSymbolCatalog 的 500 个 SF Symbols 中选出的图标名。
    var symbol: String
}

struct AIAdviceContent: Codable {
    var suggestions: [AIAdviceSuggestion]
    var generatedAt: String
    /// 生成时的日程窗口 + 当前时刻分桶签名，用来判断是否需要自动重新分析。
    var windowSignature: String?
}

struct AIAdvicePayload: Decodable {
    var suggestions: [AIAdviceSuggestion]
}

/// 桌面小组件大号布局里显示的「截止事项倒计时」条目。
struct AIWidgetDeadlineItem: Codable, Equatable {
    var title: String
    /// 到期时间（yyyy-MM-dd'T'HH:mm:ss），小组件按当前时间实时算倒计时。
    var deadline: String
    /// 到期时间的可读文案，例如「今天 16:00」。
    var timeText: String
    var isCompleted: Bool
}

enum AIAdviceCache {
    /// 建议小组件的 kind，和 AdviceWidget.swift 里的 StaticConfiguration 保持一致。
    static let widgetKind = "AutomationAdviceWidget"

    /// 独立的「倒计时」中号小组件 kind。
    static let deadlineWidgetKind = "AutomationDeadlineWidget"

    /// 主应用把建议写在这里（和原来的缓存是同一份内容）。
    static let sourceURL = dataURL(home: realHome)
        .appendingPathComponent("ai_advice.json")

    /// 桌面小组件读的共享快照。它在 `~/Library/Application Support` 下，
    /// 不受 TCC 对“文稿”目录的保护，沙盒小组件用 home-relative 例外即可读取。
    static let widgetSnapshotURL = URL(fileURLWithPath: realHome)
        .appendingPathComponent("Library/Application Support/自动化指令/ai_advice.json")

    /// 大号小组件和独立「倒计时」小组件共用的截止事项快照。
    static let widgetDeadlinesURL = URL(fileURLWithPath: realHome)
        .appendingPathComponent("Library/Application Support/自动化指令/widget_deadlines.json")

    /// 桌面小组件在 App 未运行时重新请求 AI 建议所需的日程上下文。
    static let widgetAdviceInputURL = URL(fileURLWithPath: realHome)
        .appendingPathComponent("Library/Application Support/自动化指令/widget_advice_input.json")

    /// 主 App 写给桌面小组件的 AI 开关、降频和每日限额状态。
    static let widgetAIControlURL = URL(fileURLWithPath: realHome)
        .appendingPathComponent("Library/Application Support/自动化指令/widget_ai_control.json")

    /// 小组件独立生成建议时读取的 API key。文件只允许当前用户读写（0600），
    /// 位于小组件沙盒已有的只读例外目录内；不会写入文稿目录。
    static let widgetKeyURL = URL(fileURLWithPath: realHome)
        .appendingPathComponent("Library/Application Support/自动化指令/widget_api_key.txt")

    /// 沙盒进程里的 `NSHomeDirectory()` 是容器目录，桌面小组件必须用真实用户目录。
    static var realHome: String {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return String(cString: directory)
        }
        return NSHomeDirectory()
    }

    private static func dataURL(home: String) -> URL {
        URL(fileURLWithPath: home).appendingPathComponent("Documents/auto-command/data")
    }

    static func loadSource() -> AIAdviceContent? {
        guard let data = try? Data(contentsOf: sourceURL) else { return nil }
        return try? JSONDecoder().decode(AIAdviceContent.self, from: data)
    }

    static func loadWidgetSnapshot() -> AIAdviceContent? {
        guard let data = try? Data(contentsOf: widgetSnapshotURL) else { return nil }
        return try? JSONDecoder().decode(AIAdviceContent.self, from: data)
    }

    static func loadWidgetDeadlines() -> [AIWidgetDeadlineItem] {
        guard let data = try? Data(contentsOf: widgetDeadlinesURL) else { return [] }
        return (try? JSONDecoder().decode([AIWidgetDeadlineItem].self, from: data)) ?? []
    }

    static func loadWidgetAdviceInput() -> AIWidgetAdviceInput? {
        guard let data = try? Data(contentsOf: widgetAdviceInputURL) else { return nil }
        return try? JSONDecoder().decode(AIWidgetAdviceInput.self, from: data)
    }

    static func loadWidgetAIControl() -> AIWidgetAIControl? {
        guard let data = try? Data(contentsOf: widgetAIControlURL) else { return nil }
        return try? JSONDecoder().decode(AIWidgetAIControl.self, from: data)
    }

    @discardableResult
    static func writeWidgetAIControl(_ control: AIWidgetAIControl) -> Bool {
        if loadWidgetAIControl() == control { return false }
        guard let data = try? JSONEncoder().encode(control) else { return false }
        return writeSharedFile(data, to: widgetAIControlURL)
    }

    @discardableResult
    static func writeWidgetAdviceInput(_ input: AIWidgetAdviceInput) -> Bool {
        guard input.version == AIAdviceWidgetSupport.currentVersion,
              let data = try? JSONEncoder().encode(input) else { return false }
        return writeSharedFile(data, to: widgetAdviceInputURL)
    }

    /// 主 App 把 key 写入小组件可读的 0600 文件；小组件不直接碰钥匙串，
    /// 这样 App 退出后仍能按当前时间重新请求建议。
    @discardableResult
    static func writeWidgetKey(_ key: String) -> Bool {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let data = value.data(using: .utf8) else { return false }
        if let current = loadWidgetKey(), current == value { return true }
        return writeSharedFile(data, to: widgetKeyURL)
    }

    static func loadWidgetKey() -> String? {
        guard let data = try? Data(contentsOf: widgetKeyURL),
              let value = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func removeWidgetKey() {
        try? FileManager.default.removeItem(at: widgetKeyURL)
    }

    private static func writeSharedFile(_ data: Data, to url: URL) -> Bool {
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                  ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    /// 把建议镜像给桌面小组件。失败不打断主流程。
    @discardableResult
    static func writeWidgetSnapshot(_ content: AIAdviceContent) -> Bool {
        guard let data = try? JSONEncoder().encode(content) else { return false }
        let directory = widgetSnapshotURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            try data.write(to: widgetSnapshotURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 把「截止事项倒计时」镜像给大号小组件；内容没变就不写盘、不刷时间线。
    @discardableResult
    static func writeWidgetDeadlinesIfChanged(_ items: [AIWidgetDeadlineItem]) -> Bool {
        if let data = try? Data(contentsOf: widgetDeadlinesURL),
           let existing = try? JSONDecoder().decode([AIWidgetDeadlineItem].self, from: data),
           existing == items {
            return false
        }
        guard let data = try? JSONEncoder().encode(items) else { return false }
        let directory = widgetDeadlinesURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            try data.write(to: widgetDeadlinesURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 主应用加载缓存时顺手同步一次，保证小组件和看板看到的是同一份内容。
    @discardableResult
    static func syncWidgetSnapshotFromSource() -> Bool {
        guard let cached = loadSource() else { return false }
        if let snapshot = loadWidgetSnapshot(), snapshot.generatedAt == cached.generatedAt,
           snapshot.windowSignature == cached.windowSignature,
           snapshot.suggestions == cached.suggestions {
            return false
        }
        return writeWidgetSnapshot(cached)
    }
}
