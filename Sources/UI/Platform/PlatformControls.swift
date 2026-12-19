// 自动化指令 · PlatformControls

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct SpeedCard: View {
    @EnvironmentObject private var model: AppModel
    let site: Site

    var body: some View {
        TaskCard(
            icon: "speedometer",
            title: String(localized: "视频倍速"),
            subtitle: String(localized: "中国大学MOOC 播放倍速"),
            tint: CardPalette.purple.color,
            accessory: {
                CardMenuPicker(options: [1.0, 1.25, 1.5, 1.75, 2.0],
                               title: { speedLabel($0) },
                               selection: Binding(get: { model.moocSpeed }, set: { model.moocSpeed = $0 }),
                               width: 92)
                    .disabled(model.moocLocked)
            },
            footer: {
                if let hint = model.moocLockedHint {
                    TaskDependencyHint(hint)
                }
            }
        )
    }
}

struct CourseSelectionModule: View {
    @EnvironmentObject private var model: AppModel
    let site: Site

    var body: some View {
        TaskCard(
            icon: "book.closed.fill",
            title: String(localized: "课程选择"),
            subtitle: model.course(for: site)?.name ?? String(localized: "未选择课程"),
            tint: CardPalette.blue.color,
            accessory: {
                CourseMenu(site: site)
            },
            footer: { EmptyView() }
        )
    }
}

struct CourseMenu: View {
    @EnvironmentObject private var model: AppModel
    let site: Site

    private var selection: Binding<String> {
        Binding(
            get: { model.course(for: site)?.url ?? "" },
            set: { url in
                if let course = model.courses(for: site).first(where: { $0.url == url }) {
                    model.selectCourse(course)
                }
            }
        )
    }

    var body: some View {
        CardMenuPicker(options: model.courses(for: site).map(\.url),
                       title: { url in
                           model.courses(for: site).first(where: { $0.url == url })?.name ?? String(localized: "选择课程")
                       },
                       selection: selection,
                       width: 150)
            .help("选择课程")
    }
}

// MARK: - Components

struct SearchableTask<Content: View>: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let subtitle: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        if model.matchesSearch(title, subtitle) {
            content()
        }
    }
}

struct CircleCheckToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.16)) {
                configuration.isOn.toggle()
            }
        } label: {
            Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                .font(.title.weight(.medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(configuration.isOn ? Color.white : Color.white.opacity(0.55))
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityLabel(Text("开关"))
        .accessibilityValue(configuration.isOn ? String(localized: "已开启") : String(localized: "已关闭"))
        .help(configuration.isOn ? String(localized: "关闭") : String(localized: "开启"))
    }
}

/// 所有原生 Liquid Glass 卡片共用同一套圆角与系统阴影。
/// 圆角统一为 `cardCornerRadius`；阴影完全交给 SwiftUI / `.glassEffect` 默认值，
/// 不叠加任何自绘 `.shadow`。
