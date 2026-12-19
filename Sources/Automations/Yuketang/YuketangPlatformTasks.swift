// 自动化指令 · Yuketang 自动化任务卡
// 从 PlatformView 的共享 switch 中分装，站点专属卡片各自成文件。

import AppKit
import SwiftUI

extension PlatformView {
    /// 长江雨课堂 专属任务卡。
    @ViewBuilder func yktTask(_ id: String) -> some View {
        switch id {
        case "discover":
            SearchableTask(title: String(localized: "自动检索课程"), subtitle: String(localized: "自动检索长江雨课堂课程")) {
                TaskCard(
                    icon: "sparkle.magnifyingglass",
                    title: String(localized: "自动检索课程"),
                    subtitle: model.discoveryMessage.isEmpty ? String(localized: "检索并更新课程选择菜单") : model.discoveryMessage,
                    tint: CardPalette.purple.color,
                    accessory: {
                        Toggle("", isOn: Binding(get: { model.yktDiscover }, set: { model.setYktDiscover($0) }))
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                    },
                    footer: { EmptyView() }
                )
            }
        case "browser":
            SearchableTask(title: String(localized: "使用Safari浏览器"), subtitle: String(localized: "通过 Safari 执行自动化")) {
                TaskCard(
                    icon: "safari.fill",
                    title: String(localized: "使用Safari浏览器"),
                    subtitle: model.yktUseSafari ? String(localized: "通过 Safari 执行自动化") : String(localized: "通过内部"),
                    tint: CardPalette.lightBlue.color,
                    accessory: {
                        Toggle("", isOn: Binding(get: { model.yktUseSafari }, set: { model.yktUseSafari = $0 }))
                            .labelsHidden().toggleStyle(CircleCheckToggleStyle())
                            .disabled(model.yktLocked)
                    },
                    footer: {
                        if let hint = model.yktLockedHint {
                            TaskDependencyHint(hint)
                        }
                    }
                )
            }
        case "video":
            SearchableTask(title: String(localized: "自动播放视频"), subtitle: String(localized: "长江雨课堂 自动播放视频")) {
                TaskCard(
                    icon: "play.rectangle.fill",
                    title: String(localized: "自动播放视频"),
                    subtitle: String(localized: "暂停恢复，播完自动下一节"),
                    tint: CardPalette.blue.color,
                    accessory: {
                        Toggle("", isOn: Binding(get: { model.yktVideo }, set: { model.yktVideo = $0 }))
                            .labelsHidden()
                            .toggleStyle(CircleCheckToggleStyle())
                            .disabled(model.yktLocked)
                    },
                    footer: {
                        if let hint = model.yktLockedHint {
                            TaskDependencyHint(hint)
                        }
                    }
                )
            }
        case "speed":
            SearchableTask(title: String(localized: "视频倍速"), subtitle: String(localized: "长江雨课堂 倍速")) {
                TaskCard(
                    icon: "speedometer",
                    title: String(localized: "视频倍速"),
                    subtitle: String(localized: "使用长江雨课堂播放器自带的倍速菜单"),
                    tint: CardPalette.purple.color,
                    accessory: {
                        CardMenuPicker(options: [1.0, 1.25, 1.5, 2.0],
                                       title: { speedLabel($0) },
                                       selection: Binding(get: { model.yktSpeed }, set: { model.yktSpeed = $0 }),
                                       width: 92)
                            .disabled(model.yktLocked)
                    },
                    footer: {
                        if let hint = model.yktLockedHint {
                            TaskDependencyHint(hint)
                        }
                    }
                )
            }
        default:
            EmptyView()
        }
    }
}
