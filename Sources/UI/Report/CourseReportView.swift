// 自动化指令 · CourseReportView

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct ReportTopic: Identifiable {
    let id = UUID()
    var title: String
    var question: String
    var body: String
    var link: String
    var note: String
    var time: String
}

struct ReportSection: Identifiable {
    let id = UUID()
    var course: String
    var topics: [ReportTopic]
}

struct CourseReportView: View {
    @EnvironmentObject private var model: AppModel

    private var generated: String {
        let raw = model.reportText.split(separator: "\n").first(where: { $0.hasPrefix("生成时间：") })
            .map { String($0).replacingOccurrences(of: "生成时间：", with: "") } ?? "—"
        return HumanDate.parse(raw) != nil ? HumanDate.dateTime(raw) : raw
    }

    private var modified: String {
        guard let date = try? model.discussionReportURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return "—" }
        return HumanDate.time(date)
    }

    private var sections: [ReportSection] {
        var result: [ReportSection] = []
        var course = ""
        var current: ReportTopic?
        var topics: [ReportTopic] = []

        func flushTopic() {
            if let current { topics.append(current) }
            current = nil
        }
        func flushCourse() {
            flushTopic()
            if !course.isEmpty || !topics.isEmpty {
                result.append(ReportSection(course: course, topics: topics))
            }
            topics = []
        }

        for raw in model.reportText.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") && !line.hasPrefix("### ") {
                flushCourse()
                course = String(line.dropFirst(3))
            } else if line.hasPrefix("### ") {
                flushTopic()
                current = ReportTopic(title: String(line.dropFirst(4)), question: "", body: "", link: "", note: "", time: "")
            } else if line.hasPrefix("问题：") {
                current?.question = String(line.dropFirst(3))
            } else if line.hasPrefix("链接：") {
                current?.link = String(line.dropFirst(3))
            } else if line.hasPrefix("时间：") {
                current?.time = String(line.dropFirst(3))
            } else if line.hasPrefix("> ") {
                current?.note = String(line.dropFirst(2))
            } else if !line.isEmpty, current != nil {
                if current!.body.isEmpty {
                    current!.body = line
                } else {
                    current!.body += "\n" + line
                }
            }
        }
        flushCourse()
        let query = model.searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return result }
        return result.compactMap { section in
            let topics = section.topics.filter { topic in
                let haystack = [section.course, topic.title, topic.question, topic.body, topic.note, topic.time].joined(separator: " ")
                return haystack.localizedCaseInsensitiveContains(query)
            }
            return topics.isEmpty ? nil : ReportSection(course: section.course, topics: topics)
        }
    }

    private var courseNames: [String] {
        var seen = Set<String>()
        return sections.compactMap { section in
            let name = section.course.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name).inserted else { return nil }
            return name
        }
    }

    private var effectiveCourse: String {
        courseNames.contains(model.reportSelectedCourse) ? model.reportSelectedCourse : (courseNames.first ?? "")
    }

    private var displayedTopics: [ReportTopic] {
        guard !effectiveCourse.isEmpty else { return sections.flatMap(\.topics) }
        return sections.filter { $0.course == effectiveCourse }.flatMap(\.topics)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    ReportInfoCard(icon: "clock", title: String(localized: "生成时间"), value: generated,
                                   tint: CardPalette.blue.color)
                    ReportInfoCard(icon: "doc.badge.clock", title: String(localized: "文件更新"), value: modified,
                                   tint: CardPalette.teal.color)
                    CourseReportFilterCard(courses: courseNames,
                                           selection: Binding(get: { effectiveCourse },
                                                              set: { model.reportSelectedCourse = $0 }))
                }
                if model.reportText.isEmpty {
                    ContentUnavailableView("暂无讨论报告", systemImage: "doc.text.magnifyingglass", description: Text("运行 AI 讨论后，报告会显示在这里。"))
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    ForEach(displayedTopics) { topic in
                        VStack(alignment: .leading, spacing: 8) {
                                    Text(topic.title)
                                        .font(.glassCardTitle)
                                    if !topic.question.isEmpty {
                                        Text("问题")
                                            .font(.sectionCaption)
                                            .foregroundStyle(.secondary)
                                        Text(topic.question)
                                            .font(.callout)
                                            .textSelection(.enabled)
                                    }
                                    if !topic.time.isEmpty {
                                        Text(String(format: String(localized: "时间：%@"), topic.time))
                                            .font(.sectionCaption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if !topic.note.isEmpty {
                                        Text(topic.note)
                                            .font(.sectionCaption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if !topic.body.isEmpty {
                                        Text(topic.body)
                                            .font(.body)
                                            .lineSpacing(3)
                                            .textSelection(.enabled)
                                    }
                                    if let url = URL(string: topic.link), !topic.link.isEmpty {
                                        Link("打开原帖", destination: url)
                                            .font(.sectionCaption)
                                    }
                                }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .plainCard()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, rightPageMargin)
            .padding(.bottom, rightPageMargin)
        }
        .defaultScrollAnchor(.top)
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "搜索")
        .task { model.reloadReport() }
    }

}

// MARK: - Chat schedule extraction
