// 自动化指令 · CustomCourseSheet

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct CustomCourseSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var draft: CustomCourseDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加自定义课程").font(.headline)
            Text("粘贴长江雨课堂 studycontent 或中国大学MOOC content 页面 URL。")
                .font(.sectionCaption)
                .foregroundStyle(.secondary)
            TextField("课程名称", text: $draft.name)
                .textFieldStyle(.roundedBorder)
            TextField("课程 URL", text: $draft.url)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("添加") {
                    model.addCustomCourse(name: draft.name, url: draft.url)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
