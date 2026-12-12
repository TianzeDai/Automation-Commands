// 自动化指令 · CourseImportView

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct CourseImportView: View {
    @EnvironmentObject private var model: AppModel

    private func weekdayTitle(_ value: Int) -> String {
        switch value {
        case 1: return String(localized: "周日")
        case 2: return String(localized: "周一")
        case 3: return String(localized: "周二")
        case 4: return String(localized: "周三")
        case 5: return String(localized: "周四")
        case 6: return String(localized: "周五")
        case 7: return String(localized: "周六")
        default: return String(localized: "周一")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !model.courseImportMessage.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(model.courseImportMessage.hasPrefix("失败") ? Color.orange : Color.secondary)
                        Text(model.courseImportMessage)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                }
                GlassEffectContainer(spacing: 14) {
                    CardReorderArea(ids: order,
                                    axis: model.layoutMode == .grid ? .grid : .list,
                                    cardWidth: automationShelfCardWidth,
                                    spacing: 14,
                                    onMove: { source, target in
                                        model.moveCourseImportTask(source, before: target)
                                    }) { id in
                        card(id)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, rightPageMargin)
            .padding(.bottom, rightPageMargin)
        }
        .defaultScrollAnchor(.top)
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "搜索")
        .environment(\.cardNamespace, "courseImport")
    }

    private var order: [String] { model.courseImportTaskOrder }

    @ViewBuilder private func card(_ id: String) -> some View {
        switch id {
        case "schedule":
            SearchableTask(title: String(localized: "录入课表"),
                           subtitle: String(format: String(localized: "%@课程"), model.courseImportScope.title)) {
                TaskCard(
                    icon: "book.closed.fill",
                    title: String(localized: "录入课表"),
                    subtitle: model.courseImportUseAI
                        ? String(format: String(localized: "%@ · AI 识别网页"), model.courseImportScope.detail)
                        : model.courseImportScope.detail,
                    tint: CardPalette.blue.color,
                    accessory: {
                        HStack(spacing: 8) {
                            CardMenuPicker(options: CourseImportScope.allCases,
                                           title: { $0.title },
                                           selection: $model.courseImportScope,
                                           width: 112)
                            Toggle("", isOn: $model.courseImportScheduleEnabled)
                                .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                        }
                    },
                    footer: { EmptyView() }
                )
            }
        case "exam":
            SearchableTask(title: String(localized: "录入考试"), subtitle: String(localized: "未来考试安排")) {
                TaskCard(
                    icon: "graduationcap.fill",
                    title: String(localized: "录入考试"),
                    subtitle: String(localized: "可查询的考试自动写入日历"),
                    tint: CardPalette.amber.color,
                    accessory: {
                        Toggle("", isOn: $model.courseImportExamEnabled)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                    },
                    footer: { EmptyView() }
                )
            }
        case "auto":
            SearchableTask(title: String(localized: "每周自动执行"), subtitle: String(localized: "固定每周执行")) {
                TaskCard(
                    icon: "calendar.badge.clock",
                    title: String(localized: "每周自动执行"),
                    subtitle: String(format: String(localized: "每周%@ %@ 自动运行"),
                                     weekdayTitle(model.courseImportWeekday), timeText),
                    tint: CardPalette.teal.color,
                    accessory: {
                        Toggle("", isOn: $model.courseImportAutoEnabled)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                    },
                    footer: { EmptyView() }
                )
            }
        case "time":
            SearchableTask(title: String(localized: "执行时间"), subtitle: String(localized: "选择周几和时刻")) {
                TaskCard(
                    icon: "clock.fill",
                    title: String(localized: "执行时间"),
                    subtitle: String(localized: "选择每周自动运行的时间"),
                    tint: CardPalette.lightBlue.color,
                    accessory: {
                        HStack(spacing: 6) {
                            CardMenuPicker(options: [2, 3, 4, 5, 6, 7, 1],
                                           title: { weekdayTitle($0) },
                                           selection: $model.courseImportWeekday,
                                           width: 62)
                            CardTimePicker(date: $model.courseImportTime, width: 84)
                        }
                    },
                    footer: { EmptyView() }
                )
            }
        default:
            EmptyView()
        }
    }

    private var timeText: String {
        HumanDate.clock(model.courseImportTime)
    }


}
