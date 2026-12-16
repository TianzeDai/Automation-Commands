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
        .task { model.reloadScheduleReport() }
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
                    forcedPalette: model.scheduleExtractChats ? nil : .gray,
                    accessory: {
                        Toggle("", isOn: unattendedBinding)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(!model.scheduleExtractChats)
                    },
                    footer: {
                        if !model.scheduleExtractChats {
                            Text("需先勾选“提取聊天记录”")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.82))
                                .lineLimit(1)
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
                            .disabled(!model.scheduleExtractChats)
                    },
                    footer: { EmptyView() }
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
                            .disabled(!model.scheduleExtractChats)
                    },
                    footer: { EmptyView() }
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
                            .disabled(!model.scheduleExtractChats)
                    },
                    footer: { EmptyView() }
                )
            }
        case "organize":
            SearchableTask(title: String(localized: "整理写入的记录"), subtitle: String(localized: "分类 查重 写入日历")) {
                TaskCard(
                    icon: "calendar.badge.plus",
                    title: String(localized: "整理写入的记录"),
                    subtitle: model.scheduleExtractChats ? String(localized: "提取时必须整理并写入对应日历") : String(localized: "分类、查重并写入对应日历"),
                    tint: CardPalette.green.color,
                    accessory: {
                        Toggle("", isOn: $model.scheduleOrganizeRecords)
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(model.scheduleExtractChats)
                    },
                    footer: { EmptyView() }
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
                    },
                    footer: { EmptyView() }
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
                    footer: { EmptyView() }
                )
            }
        default:
            EmptyView()
        }
    }

}
