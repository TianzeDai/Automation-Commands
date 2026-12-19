// 自动化指令 · MOOC 自动化任务卡
// 从 PlatformView 的共享 switch 中分装，站点专属卡片各自成文件。

import AppKit
import SwiftUI

extension PlatformView {
    /// 中国大学MOOC 专属任务卡。
    private var browserSubtitle: String {
        if model.aiDiscussion {
            return model.moocUseSafari
                ? String(localized: "通过 Safari 执行讨论")
                : String(localized: "应用内浏览器执行讨论，不打开 Safari")
        }
        return model.moocUseSafari
            ? String(localized: "通过 Safari 执行自动化")
            : String(localized: "直接访问运行，不打开本地浏览器")
    }

    @ViewBuilder func moocTask(_ id: String) -> some View {
        switch id {
        case "discover":
            SearchableTask(title: String(localized: "自动检索课程"), subtitle: String(localized: "自动检索慕课课程")) {
                TaskCard(
                    icon: "sparkle.magnifyingglass",
                    title: String(localized: "自动检索课程"),
                    subtitle: model.discoveryMessage.isEmpty ? String(localized: "检索并更新课程选择菜单") : model.discoveryMessage,
                    tint: CardPalette.purple.color,
                    accessory: {
                        Toggle("", isOn: Binding(get: { model.moocDiscover }, set: { model.setMoocDiscover($0) }))
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(model.aiDiscussion)
                    },
                    footer: {
                        if model.aiDiscussion {
                            TaskDependencyHint(String(localized: "需先取消勾选“AI 讨论”"))
                        }
                    }
                )
            }
        case "browser":
            SearchableTask(title: String(localized: "使用Safari浏览器"), subtitle: String(localized: "通过 Safari 执行自动化")) {
                TaskCard(
                    icon: "safari.fill",
                    title: String(localized: "使用Safari浏览器"),
                    subtitle: browserSubtitle,
                    tint: CardPalette.lightBlue.color,
                    accessory: {
                        Toggle("", isOn: Binding(get: { model.moocUseSafari }, set: { model.moocUseSafari = $0 }))
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(model.moocBrowserLocked)
                    },
                    footer: {
                        if model.moocBrowserLocked, let hint = model.moocLockedHint {
                            TaskDependencyHint(hint)
                        }
                    }
                )
            }
        case "video":
            SearchableTask(title: String(localized: "自动播放视频"), subtitle: String(localized: "按所选倍速播放 视频")) {
                TaskCard(
                    icon: "play.rectangle.fill",
                    title: String(localized: "自动播放视频"),
                    subtitle: String(localized: "按所选倍速播放，结束后继续下一项"),
                    tint: CardPalette.blue.color,
                    accessory: {
                        Toggle("", isOn: Binding(get: { model.moocVideo }, set: { model.moocVideo = $0 }))
                            .labelsHidden()
                            .toggleStyle(CircleCheckToggleStyle())
                            .disabled(model.moocLocked)
                    },
                    footer: {
                        if let hint = model.moocLockedHint {
                            TaskDependencyHint(hint)
                        }
                    }
                )
            }
        case "doc":
            SearchableTask(title: String(localized: "自动浏览文档"), subtitle: String(localized: "自动浏览文档 翻页")) {
                TaskCard(
                    icon: "doc.text.fill",
                    title: String(localized: "自动浏览文档"),
                    subtitle: String(localized: "翻到最后一页，等待平台确认"),
                    tint: CardPalette.blue.color,
                    accessory: {
                        Toggle("", isOn: Binding(get: { model.moocDoc }, set: { model.moocDoc = $0 }))
                            .labelsHidden()
                            .toggleStyle(CircleCheckToggleStyle())
                            .disabled(model.moocLocked)
                    },
                    footer: {
                        if let hint = model.moocLockedHint {
                            TaskDependencyHint(hint)
                        }
                    }
                )
            }
        case "speed":
            SearchableTask(title: String(localized: "视频倍速"), subtitle: String(localized: "慕课倍速")) {
                SpeedCard(site: .mooc)
            }
        case "ai":
            DiscussionCard()
        default:
            EmptyView()
        }
    }
}
