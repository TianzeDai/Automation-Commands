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

enum AIAdviceCache {
    /// WidgetKit 的 kind，和 AdviceWidget.swift 里的 StaticConfiguration 保持一致。
    static let widgetKind = "AutomationAdviceWidget"

    /// 主应用把建议写在这里（和原来的缓存是同一份内容）。
    static let sourceURL = dataURL(home: realHome)
        .appendingPathComponent("ai_advice.json")

    /// 桌面小组件读的共享快照。它在 `~/Library/Application Support` 下，
    /// 不受 TCC 对“文稿”目录的保护，沙盒小组件用 home-relative 例外即可读取。
    static let widgetSnapshotURL = URL(fileURLWithPath: realHome)
        .appendingPathComponent("Library/Application Support/自动化指令/ai_advice.json")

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
