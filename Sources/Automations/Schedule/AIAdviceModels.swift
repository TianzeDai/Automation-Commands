// 自动化指令 · AIAdviceModels

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

enum AIAdviceFrequency: String, CaseIterable, Identifiable {
    case daily
    case weekly
    case biweekly
    case monthly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daily: return String(localized: "每天")
        case .weekly: return String(localized: "每周")
        case .biweekly: return String(localized: "每两周")
        case .monthly: return String(localized: "每月")
        }
    }

    var spanDays: Int {
        switch self {
        case .daily: return 1
        case .weekly: return 7
        case .biweekly: return 14
        case .monthly: return 30
        }
    }
}

struct AIAdviceContent: Codable {
    var schedule: String
    var mind: String
    var rhythm: String
    var generatedAt: String
    var spanDays: Int?
}

struct AIAdvicePayload: Decodable {
    var schedule: String
    var mind: String
    var rhythm: String
}

// MARK: - Schedule category settings
