// 自动化指令 · AIKeyGate
//
// 所有「带 AI」的功能都从这里过一道闸：没有 DeepSeek 密钥时不再只发一条
// 系统通知，而是弹出系统原生窗口，点「去配置」直接落在「设置 → AI」。
// 弹窗只在用户主动点击时出现；每日定时、无人值守等后台运行保持静默失败。

import AppKit
import SwiftUI

/// 打开本 App 的设置窗口，并能先指定落在哪一页。
/// 优先使用 SwiftUI 注入的 `openSettings` 动作；主窗口还没出现时退回
/// AppKit 的设置窗口选择器（SwiftUI 的 Settings 场景自带）。
@MainActor
enum SettingsLauncher {
    private static var openAction: (() -> Void)?

    static func register(_ action: @escaping () -> Void) {
        openAction = action
    }

    static func open() {
        if let openAction {
            openAction()
            return
        }
        if NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) { return }
        _ = NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
    }
}

/// 挂在主窗口层级里的零尺寸视图：把 SwiftUI 的 `openSettings` 动作登记给
/// `SettingsLauncher`，这样模型层（弹窗按钮）也能打开设置窗口。
struct SettingsLaunchBridge: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear { SettingsLauncher.register { openSettings() } }
    }
}

/// 同一时间只允许一个「去配置」弹窗，避免连点堆出好几层 sheet。
@MainActor
private enum AIKeyAlertState {
    static var isPresenting = false
}

extension AppModel {
    /// 带 AI 的功能入口统一调用：返回 false 时调用方必须直接中止。
    /// 密钥以钥匙串为准（`hasDeepSeekKey` 只是缓存，重装后可能与钥匙串不同步）。
    @discardableResult
    func requireDeepSeekKey(for feature: String) -> Bool {
        let key = (KeychainStore.read() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            if !hasDeepSeekKey {
                hasDeepSeekKey = true
                UserDefaults.standard.set(true, forKey: "native_hasDeepSeekKey")
            }
            return true
        }
        guard !AIKeyAlertState.isPresenting else { return false }
        AIKeyAlertState.isPresenting = true
        // 让当前这次点击/开关先落定，再挂 sheet，避免在视图更新过程中弹窗。
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                AIKeyAlertState.isPresenting = false
                return
            }
            self.presentAIConfigurationAlert(for: feature)
        }
        return false
    }

    /// 原生提示：「去配置」= 切到设置页 AI 页并打开设置窗口。
    private func presentAIConfigurationAlert(for feature: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "尚未配置 DeepSeek API 密钥")
        alert.informativeText = String(
            format: String(localized: "“%@”由 AI 完成，请先在“设置 → AI”里填写 DeepSeek API 密钥。密钥只保存在本机钥匙串。"),
            feature)
        alert.addButton(withTitle: String(localized: "去配置"))
        alert.addButton(withTitle: String(localized: "取消"))

        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            AIKeyAlertState.isPresenting = false
            guard response == .alertFirstButtonReturn, let self else { return }
            self.settingsTab = .ai
            SettingsLauncher.open()
        }

        // 窗口正挂着别的 sheet、或暂时没有可用窗口时，退回应用模态，保证提示一定出现。
        if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }),
           window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }
}
