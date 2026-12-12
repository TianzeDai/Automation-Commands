// 自动化指令 · PlatformView

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct PlatformView: View {
    @EnvironmentObject var model: AppModel
    let site: Site

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GlassEffectContainer(spacing: 14) {
                    CardReorderArea(ids: order,
                                    axis: model.layoutMode == .grid ? .grid : .list,
                                    cardWidth: automationShelfCardWidth,
                                    spacing: 14,
                                    onMove: { source, target in
                                        model.moveTask(source, before: target, for: site)
                                    }) { id in
                        taskView(id)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, rightPageMargin)
            .padding(.bottom, rightPageMargin)
        }
        .defaultScrollAnchor(.top)
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "搜索")
        .environment(\.cardNamespace, site.rawValue)
    }

    private var order: [String] { model.taskOrder(for: site) }

    @ViewBuilder private func taskView(_ id: String) -> some View {
        switch id {
        case "course":
            SearchableTask(title: String(localized: "课程选择"), subtitle: String(localized: "选择当前课程")) {
                CourseSelectionModule(site: site)
            }
        default:
            if site == .mooc {
                moocTask(id)
            } else {
                yktTask(id)
            }
        }
    }
}
