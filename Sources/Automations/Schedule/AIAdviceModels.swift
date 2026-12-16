// 自动化指令 · AIAdviceModels

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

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

// MARK: - Schedule category settings
