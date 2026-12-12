// 自动化指令 · CourseImportModels

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct CourseImportExam: Identifiable, Codable {
    var title: String
    var start: String?
    var location: String?
    var id: String { [title, start ?? "", location ?? ""].joined(separator: "|") }
}

enum CourseImportScope: String, CaseIterable, Identifiable {
    case week1
    case threeWeeks
    case semester
    case all

    var id: String { rawValue }
    var title: String {
        switch self {
        case .week1: return String(localized: "未来一周")
        case .threeWeeks: return String(localized: "未来三周")
        case .semester: return String(localized: "本学期剩余")
        case .all: return String(localized: "全部可查询")
        }
    }
    var detail: String {
        switch self {
        case .week1: return String(localized: "未来一周的课程自动写入日历")
        case .threeWeeks: return String(localized: "未来三周的课程自动写入日历")
        case .semester: return String(localized: "本学期所有剩余课程自动写入日历")
        case .all: return String(localized: "教务系统能查询到的所有剩余课程写入日历")
        }
    }
}

struct CourseImportResult: Codable {
    var ok: Bool
    var course_added: Int
    var course_skipped: Int
    var exam_added: Int
    var exams: [CourseImportExam]
    var message: String
}
