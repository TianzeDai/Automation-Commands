// 自动化指令 · AIAdviceModels

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct AIAdviceContent: Codable {
    /// 日程的 `scheduleKey`，按 AI 建议的优先级排序。
    var picks: [String]
    var generatedAt: String
    /// 生成时的日程窗口签名，用来判断是否需要自动重新分析。
    var windowSignature: String?
}

struct AIAdvicePayload: Decodable {
    var picks: [Int]
}

// MARK: - Schedule category settings
