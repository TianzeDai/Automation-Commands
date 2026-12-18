// 自动化指令 · Models

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

enum Site: String, CaseIterable, Codable, Identifiable {
    case mooc
    case yuketang

    var id: String { rawValue }
    var title: String {
        self == .mooc ? String(localized: "中国大学MOOC") : String(localized: "长江雨课堂")
    }
}

enum TaskLayout: String, CaseIterable {
    case grid
    case list
}

/// 窗口唯一的页面路由：菜单栏和代码都只改这个值。
enum Page: Hashable {
    case site(Site)
    case schedule
    case courseImport
    case scheduleReport
    case status
    case report
    case automationCenter
    case externalAutomation(String)
}

/// 侧栏「所有自动化」里的一个条目：内置自动化或外部自动化包。
/// id 带前缀，避免内置 id 和包文件夹重名时撞 identity。
struct SidebarAutomation: Identifiable {
    enum Kind {
        case builtin(String)
        case package(AutomationPackage)
    }

    let kind: Kind

    var id: String {
        switch kind {
        case .builtin(let id): return "builtin:" + id
        case .package(let package): return "package:" + package.id
        }
    }

    var builtinID: String? {
        if case .builtin(let id) = kind { return id }
        return nil
    }
}

/// 侧栏「所有自动化」里的顶层项：单个自动化，或“课程平台”收纳组。
/// 课程平台组在视觉和拖拽排序上都作为一个整体，内部的慕课/雨课堂仍是普通 SidebarAutomation。
enum SidebarTopLevelAutomation: Identifiable {
    case single(SidebarAutomation)
    case coursePlatforms([SidebarAutomation])

    var id: String {
        switch self {
        case .single(let entry): return entry.id
        case .coursePlatforms: return "group:coursePlatforms"
        }
    }

    var automations: [SidebarAutomation] {
        switch self {
        case .single(let entry): return [entry]
        case .coursePlatforms(let entries): return entries
        }
    }
}

struct Course: Identifiable, Hashable, Codable {
    var site: Site
    var name: String
    var url: String
    var isCustom: Bool = false
    var id: String { url }
}

struct VideoDetail: Decodable, Equatable {
    var time: Double?
    var duration: Double?
    var paused: Bool?
}

struct CourseProgress: Decodable, Equatable {
    var done: Int?
    var total: Int?
    var percent: Double?
    // true when the percentage came from the site's own total-progress label;
    // false when it was derived from the course item list.
    var explicit: Bool? = nil
}

struct EngineDetail: Decodable, Equatable {
    var title: String?
    var video: VideoDetail?
    var doc: String?
    var completion: Double?
    var course: CourseProgress?
}

struct EngineStatus: Equatable {
    var connected: Bool = false
    var running: Bool = false
    var paused: Bool = false
    var site: String = ""
    var video: Bool = false
    var doc: Bool = false
    var speed: Double = 1.5
    var state: String = ""
    var updated: Double = 0
    var detail: EngineDetail?
    var stale: Bool = false
}

struct StatusEvent: Identifiable {
    let id = UUID()
    let date: Date
    let text: String
}

final class CustomCourseDraft: ObservableObject {
    @Published var name = ""
    @Published var url = ""
}


/// AI 讨论的选题范围。
enum DiscussionScope: String, CaseIterable, Identifiable {
    case teacher
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .teacher: return String(localized: "教师主题")
        case .all: return String(localized: "所有主题")
        }
    }
}
