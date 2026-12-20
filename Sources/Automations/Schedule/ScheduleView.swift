// 自动化指令 · ScheduleView

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct ScheduleView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GlassEffectContainer(spacing: 14) {
                    CardReorderArea(ids: order,
                                    axis: model.layoutMode == .grid ? .grid : .list,
                                    cardWidth: automationShelfCardWidth,
                                    spacing: 14,
                                    onMove: { source, target in
                                        model.moveScheduleTask(source, before: target)
                                    }) { id in
                        scheduleCard(id)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, rightPageMargin)
            .padding(.bottom, rightPageMargin)
        }
        .defaultScrollAnchor(.top)
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "搜索")
        .environment(\.cardNamespace, "schedule")
        .task {
            model.refreshScheduleChatLogAvailability()
            model.reloadScheduleReport()
        }
    }

    /// 「整理写入的记录」只有在上次提取留下聊天文本、或本次仍会提取时才可用；
    /// 聊天记录文件被清理后不能单独运行，需要重新提取。
    private var organizeSubtitle: String {
        if !model.scheduleChatLogsAvailable {
            return String(localized: "聊天记录已清理，需重新提取后才能整理")
        }
        return model.scheduleExtractChats
            ? String(localized: "提取时必须整理并写入对应日历")
            : String(localized: "分类、查重并写入对应日历")
    }

    /// 「整理写入的记录」圆形勾选键被禁用时的提示。
    /// 勾选「提取聊天记录」时它随提取一并执行；取消提取后，聊天记录文件
    /// 已被清理或从未提取过，则不能单独运行，需要先重新提取。
    private var organizeHint: String? {
        if model.scheduleExtractChats {
            return String(localized: "提取时必须整理并写入对应日历")
        }
        if !model.scheduleChatLogsAvailable {
            return String(localized: "需先勾选“提取聊天记录”并重新提取")
        }
        return nil
    }

    /// 微信 / QQ / 企业微信的勾选提示。提取时需要先选「提取聊天记录」；
    /// 只整理上次留下的记录时，勾选「整理写入的记录」后也能筛选聊天软件。
    private var chatAppHint: String? {
        if model.scheduleCanChooseChatApps { return nil }
        return model.scheduleChatLogsAvailable
            ? String(localized: "需先勾选“提取聊天记录”或“整理写入的记录”")
            : String(localized: "需先勾选“提取聊天记录”")
    }

    /// 只有「提取聊天记录」勾选时才允许改动「无人值守」；
    /// 母卡关闭后立即回到未勾选，不能留下一个悬空的已勾选状态。
    private var unattendedBinding: Binding<Bool> {
        Binding(
            get: { model.scheduleExtractChats && model.scheduleUnattended },
            set: { newValue in
                guard model.scheduleExtractChats else {
                    model.scheduleUnattended = false
                    return
                }
                model.scheduleUnattended = newValue
            }
        )
    }

    private var order: [String] { model.scheduleTaskOrder }

    @ViewBuilder private func scheduleCard(_ id: String) -> some View {
        switch id {
        case "extract":
            SearchableTask(title: String(localized: "提取聊天记录"), subtitle: String(localized: "读取微信 QQ 企业微信 最近聊天")) {
                TaskCard(
                    icon: "tray.and.arrow.down.fill",
                    title: String(localized: "提取聊天记录"),
                    subtitle: String(localized: "读取最近 24 小时的聊天导出"),
                    tint: CardPalette.blue.color,
                    accessory: {
                        Toggle("", isOn: $model.scheduleExtractChats)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                    },
                    footer: { EmptyView() }
                )
            }
        case "unattended":
            SearchableTask(title: String(localized: "无人值守"), subtitle: String(localized: "后台提取，不打断前台操作")) {
                TaskCard(
                    icon: "moon.zzz.fill",
                    title: String(localized: "无人值守"),
                    subtitle: String(localized: "后台提取，不打断前台操作"),
                    tint: CardPalette.indigo.color,
                    accessory: {
                        Toggle("", isOn: unattendedBinding)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(!model.scheduleExtractChats)
                    },
                    footer: {
                        if !model.scheduleExtractChats {
                            TaskDependencyHint(String(localized: "需先勾选“提取聊天记录”"))
                        }
                    }
                )
            }
        case "wechat":
            SearchableTask(title: String(localized: "微信"), subtitle: String(localized: "提取微信最近聊天")) {
                TaskCard(
                    icon: "message.fill",
                    title: String(localized: "微信"),
                    subtitle: String(localized: "读取微信最近 24 小时的聊天"),
                    tint: CardPalette.green.color,
                    accessory: {
                        Toggle("", isOn: $model.extractWechat)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(!model.scheduleCanChooseChatApps)
                    },
                    footer: {
                        if let hint = chatAppHint {
                            TaskDependencyHint(hint)
                        }
                    }
                )
            }
        case "qq":
            SearchableTask(title: String(localized: "QQ"), subtitle: String(localized: "提取 QQ 最近聊天")) {
                TaskCard(
                    icon: "bubble.left.and.bubble.right.fill",
                    title: String(localized: "QQ"),
                    subtitle: String(localized: "读取 QQ 最近 24 小时的聊天"),
                    tint: CardPalette.blue.color,
                    accessory: {
                        Toggle("", isOn: $model.extractQQ)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(!model.scheduleCanChooseChatApps)
                    },
                    footer: {
                        if let hint = chatAppHint {
                            TaskDependencyHint(hint)
                        }
                    }
                )
            }
        case "wecom":
            SearchableTask(title: String(localized: "企业微信"), subtitle: String(localized: "只读取消息会话")) {
                TaskCard(
                    icon: "briefcase.fill",
                    title: String(localized: "企业微信"),
                    subtitle: String(localized: "只读取“消息”，不进入文档、邮件和工作台"),
                    tint: CardPalette.teal.color,
                    accessory: {
                        Toggle("", isOn: $model.extractWecom)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(!model.scheduleCanChooseChatApps)
                    },
                    footer: {
                        if let hint = chatAppHint {
                            TaskDependencyHint(hint)
                        }
                    }
                )
            }
        case "organize":
            SearchableTask(title: String(localized: "整理写入的记录"), subtitle: String(localized: "分类 查重 写入日历")) {
                TaskCard(
                    icon: "calendar.badge.plus",
                    title: String(localized: "整理写入的记录"),
                    subtitle: organizeSubtitle,
                    tint: CardPalette.green.color,
                    accessory: {
                        Toggle("", isOn: $model.scheduleOrganizeRecords)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(model.scheduleExtractChats || !model.scheduleChatLogsAvailable)
                    },
                    footer: {
                        if let hint = organizeHint {
                            TaskDependencyHint(hint)
                        }
                    }
                )
            }
        case "ai":
            SearchableTask(title: String(localized: "AI分析"), subtitle: String(localized: "把提取到的聊天记录都交给 AI 提取日程，不再由本机规则自行判断；“不读取的群聊关键词”仍会跳过。")) {
                TaskCard(
                    icon: "sparkles",
                    title: String(localized: "AI分析"),
                    subtitle: String(localized: "把提取到的聊天记录都交给 AI 提取日程，不再由本机规则自行判断；“不读取的群聊关键词”仍会跳过。"),
                    tint: CardPalette.teal.color,
                    accessory: {
                        Toggle("", isOn: $model.scheduleAIAnalysis)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(model.aiDisabled || model.aiReducedFrequency)
                    },
                    footer: {
                        if model.aiDisabled {
                            TaskDependencyHint(String(localized: "已关闭“启用 AI 调用”，不可勾选"))
                        } else if model.aiReducedFrequency {
                            TaskDependencyHint(String(localized: "已开启“降低 AI 调用次数”，不可勾选"))
                        }
                    }
                )
            }
        case "daily":
            SearchableTask(title: String(localized: "每日自动执行"), subtitle: String(localized: "每天固定时间自动提取")) {
                TaskCard(
                    icon: "clock.arrow.circlepath",
                    title: String(localized: "每日自动执行"),
                    subtitle: String(localized: "App 运行期间每天固定时间执行"),
                    tint: CardPalette.teal.color,
                    accessory: {
                        Toggle("", isOn: $model.scheduleDailyEnabled)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                    },
                    footer: { EmptyView() }
                )
            }
        case "time":
            SearchableTask(title: String(localized: "执行时间"), subtitle: String(localized: "每天固定执行时间")) {
                TaskCard(
                    icon: "clock.fill",
                    title: String(localized: "执行时间"),
                    subtitle: String(localized: "每天固定时间执行日程提取"),
                    tint: CardPalette.lightBlue.color,
                    accessory: {
                        CardTimePicker(date: $model.scheduleDailyTime, width: 94)
                            .disabled(!model.scheduleDailyEnabled)
                    },
                    footer: {
                        if !model.scheduleDailyEnabled {
                            TaskDependencyHint(String(localized: "需先勾选“每日自动执行”"))
                        }
                    }
                )
            }
        default:
            EmptyView()
        }
    }

}
