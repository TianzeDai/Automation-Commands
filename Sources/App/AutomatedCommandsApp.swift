// 自动化指令 · AutomatedCommandsApp

import AppIntents
import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

@main
struct AutomatedCommandsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Siri/快捷指令可以在没有 UI 的情况下冷启动 App 来执行 App Intent。
        // 依赖必须在 App.init() 注册，不能等到某个视图出现。
        // 先把 @MainActor 单例取到局部变量，再交给依赖管理器的 @Sendable
        // provider，避免它在后台读取主线程隔离的静态属性。
        let model = AppModel.shared
        AppDependencyManager.shared.add(dependency: model)
    }

    var body: some Scene {
        Window(String(localized: "自动化指令"), id: "main") {
            RootView()
                .environmentObject(appDelegate.model)
                .background(WindowAccessor())
                // 让自定义 URL 由这个已有窗口处理，system 不会另开或回收场景。
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        // 只有第一次启动用这个默认尺寸；之后一律按 AppKit 的 frame autosave
        // 恢复用户上次拖出来的大小和位置，最小尺寸由 RootView 的 minWidth/minHeight 给出。
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: ["*"])

        Settings {
            SettingsView()
                .environmentObject(appDelegate.model)
        }
        // 设置窗口保持它自己的原生尺寸（贴合内容），不跟主窗口共用默认尺寸。
        .defaultSize(width: 760, height: 680)
        .windowResizability(.contentSize)
        .windowIdealSize(.fitToContent)
    }
}

// MARK: - Models
