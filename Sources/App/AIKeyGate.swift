// 自动化指令 · AIKeyGate
//
// 所有「带 AI」的功能都从这里过一道闸：没有 DeepSeek 密钥时不再只发一条
// 系统通知，而是弹出系统原生窗口，点「去配置」直接落在「设置 → AI」。
// 弹窗只在用户主动点击时出现；每日定时、无人值守等后台运行保持静默失败。

import AppKit
import SwiftUI
import WidgetKit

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

/// 今日用量上限 / AI 调用被禁用的原生确认框，同一时间只弹一个。
@MainActor
private enum AIUsageAlertState {
    static var isPresenting = false
}

extension AppModel {
    /// 是否已经达到用户设置的每日消耗上限（人民币）。
    /// 只有打开「设置每日限额」才算达到；没有 0 = 不限制的特殊规则。
    var aiDailyLimitReached: Bool {
        guard aiDailyLimitEnabled else { return false }
        return AIUsageLedger.today().costCNY >= aiDailyCostLimit
    }

    /// 桌面小组件是独立进程：把「启用 AI 调用」「降低 AI 调用次数」和
    /// 「今天是否已达上限」写入 Application Support，让小组件遵守同一套限制。
    func syncWidgetAIControl() {
        let control = AIWidgetAIControl(
            version: 1,
            enabled: !aiDisabled,
            reducedFrequency: aiReducedFrequency,
            dailyLimitReached: aiDailyLimitReached)
        if AIAdviceCache.writeWidgetAIControl(control) {
            WidgetCenter.shared.reloadTimelines(ofKind: AIAdviceCache.widgetKind)
        }
    }

    /// 所有需要调用 DeepSeek 的入口都先过这里。
    /// - 「启用 AI 调用」已关闭：直接拒绝，不调用 AI。
    /// - 今日用量已达上限：`interactive` 时弹出原生确认框，
    ///   用户点「仍要运行」才继续；后台请求静默返回 false，不弹窗。
    @discardableResult
    func requireAIUsagePermit(for feature: String, interactive: Bool = true) -> Bool {
        if aiDisabled {
            guard interactive else { return false }
            presentAIDisabledAlert(for: feature)
            return false
        }
        guard aiDailyLimitReached else { return true }
        guard interactive else { return false }
        return presentAIDailyLimitAlert(for: feature)
    }

    /// Siri 等不能弹窗的入口使用：可以调用返回 nil，否则返回一句可朗读的原因。
    func aiUsageBlockedMessage() -> String? {
        if aiDisabled {
            return String(localized: "AI 调用已禁用。请到“设置 → AI”打开“启用 AI 调用”。")
        }
        if aiDailyLimitReached {
            return String(localized: "已到达每日AI调用上限。请到“设置 → AI → 限额”调整，或在应用里手动运行并选择“仍要运行”。")
        }
        return nil
    }

    /// 「已到达每日AI调用上限」：右侧默认蓝键「好」取消，左侧「仍要运行」继续。
    private func presentAIDailyLimitAlert(for feature: String) -> Bool {
        guard !AIUsageAlertState.isPresenting else { return false }
        AIUsageAlertState.isPresenting = true
        defer { AIUsageAlertState.isPresenting = false }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "已到达每日AI调用上限")
        alert.informativeText = String(
            format: String(localized: "“%@”需要调用 AI。今日已消耗 %@，每日消耗上限 %@；仍要运行会继续调用 DeepSeek 并消耗额度。"),
            feature,
            AIUsageFormat.cost(AIUsageLedger.today().costCNY),
            AIUsageFormat.cost(aiDailyCostLimit))
        alert.addButton(withTitle: String(localized: "好"))
        alert.addButton(withTitle: String(localized: "仍要运行"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// 「启用 AI 调用」关闭时的提示。彻底禁用，不提供「仍要运行」。
    private func presentAIDisabledAlert(for feature: String) {
        guard !AIUsageAlertState.isPresenting else { return }
        AIUsageAlertState.isPresenting = true
        defer { AIUsageAlertState.isPresenting = false }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "AI 功能已禁用")
        alert.informativeText = String(
            format: String(localized: "“%@”需要调用 AI。请到“设置 → AI”打开“启用 AI 调用”后再试。"),
            feature)
        alert.addButton(withTitle: String(localized: "好"))
        _ = alert.runModal()
    }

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
            withAnimation(settingsWindowResizeAnimation) { self.settingsTab = .ai }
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
