// 自动化指令 · 自动化中心
// 侧栏最前面的单列页面：管理已安装的自动化，添加设备文件夹里的自动化项目。
// 只有「已安装」的自动化才会进入侧栏、菜单和监视器；卸载会把对应脚本搬到
// ~/Documents/auto-command/Uninstalled，节省 App 包体积。
//
// 界面只有两条货架：「已安装」「可添加」，卡片沿用 App 自带的颜色卡片，
// 右上角沿用配置页统一标准：32×32 圆形 SF Symbol，层次渲染，圆形加号=添加，圆形垃圾桶=卸载。

import AppKit
import SwiftUI

struct AutomationCenterView: View {
    @EnvironmentObject private var model: AppModel

    /// 一个货架条目。id 带前缀，避免内置 id 跟外部文件夹重名时撞 identity。
    private enum Entry: Identifiable {
        case builtin(String, installed: Bool)
        case package(AutomationPackage, installed: Bool)

        var id: String {
            switch self {
            case .builtin(let id, _): return "builtin:" + id
            case .package(let package, _): return "package:" + package.id
            }
        }
    }

    private var installedEntries: [Entry] {
        // 与侧栏、监视器共用同一份用户调整后的顺序，外部包也要按拖动位置穿插。
        filtered(model.installedAutomationEntries.map { entry in
            switch entry.kind {
            case .builtin(let id): return .builtin(id, installed: true)
            case .package(let package): return .package(package, installed: true)
            }
        })
    }

    private var availableEntries: [Entry] {
        filtered(model.uninstalledBuiltinOrder.map { .builtin($0, installed: false) }
                 + model.availablePackages.map { .package($0, installed: false) })
    }

    private var query: String {
        model.automationSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func filtered(_ entries: [Entry]) -> [Entry] {
        guard !query.isEmpty else { return entries }
        return entries.filter { spec(for: $0).title.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        // 和其它页面同一套容器：ScrollView + 统一页边距 + 顶部交给 DetailView。
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                shelf(title: String(localized: "已安装"), entries: installedEntries)
                shelf(title: String(localized: "可添加"), entries: availableEntries)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, rightPageMargin)
        }
        .defaultScrollAnchor(.top)
        .searchable(text: $model.automationSearchText, placement: .toolbar, prompt: "搜索")
        .task { model.reloadAutomationPackages() }
    }

    private func shelf(title: String, entries: [Entry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .padding(.horizontal, rightPageMargin)
            AutomationShelf {
                ForEach(entries) { entry in
                    card(for: entry)
                }
            }
        }
    }

    // MARK: - 卡片

    private struct CardSpec {
        let title: String
        let symbol: String
        let tint: Color
        let namespace: String
    }

    private func spec(for entry: Entry) -> CardSpec {
        switch entry {
        case .builtin(let id, _):
            return CardSpec(title: model.automationName(id),
                            symbol: model.automationSymbol(id),
                            tint: defaultTint(for: id),
                            namespace: "monitor")
        case .package(let package, _):
            return CardSpec(title: package.name,
                            symbol: package.symbol,
                            tint: CardPalette.purple.color,
                            namespace: "automationCenter")
        }
    }

    private func defaultTint(for id: String) -> Color {
        switch id {
        case "mooc": return CardPalette.blue.color
        case "yuketang": return CardPalette.indigo.color
        case "schedule": return CardPalette.amber.color
        case "courseImport": return CardPalette.blue.color
        default: return CardPalette.gray.color
        }
    }

    private func card(for entry: Entry) -> some View {
        let spec = spec(for: entry)
        let installed = isInstalled(entry)
        return AutomationCenterCard(icon: spec.symbol,
                                    title: spec.title,
                                    tint: spec.tint,
                                    namespace: spec.namespace,
                                    customizable: installed) {
            actionButton(for: entry, installed: installed)
        }
    }

    private func isInstalled(_ entry: Entry) -> Bool {
        switch entry {
        case .builtin(_, let installed), .package(_, let installed): return installed
        }
    }

    private func actionButton(for entry: Entry, installed: Bool) -> some View {
        let busy = model.automationBusyIDs.contains(busyID(entry))
        return Button {
            switch entry {
            case .builtin(let id, _):
                if installed { model.uninstallAutomation(id) } else { model.installAutomation(id) }
            case .package(let package, _):
                if installed { model.uninstallPackage(package) } else { model.installPackage(package) }
            }
        } label: {
            // 与配置页右上角圆形勾选键使用同一套 32×32 尺寸和对齐；
            // 自动化中心保留层次渲染，圆形底与垃圾桶 / 加号分为深浅两层。
            Image(systemName: installed ? "trash.circle.fill" : "plus.circle.fill")
                .font(.title.weight(.medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: 32, height: 32)
        .disabled(busy)
        .opacity(busy ? 0.4 : 1)
        .accessibilityLabel(Text(installed ? String(localized: "卸载") : String(localized: "添加")))
        .help(installed ? String(localized: "卸载") : String(localized: "添加"))
    }

    private func busyID(_ entry: Entry) -> String {
        switch entry {
        case .builtin(let id, _): return id
        case .package(let package, _): return package.id
        }
    }
}

/// 自动化中心里的卡片：沿用 App 的颜色卡片样式（和监视器卡片同一套配色 key），
/// 右上角与配置页右上角勾选键同尺寸、同对齐：32×32 圆形层次版 SF Symbol，
/// 圆形加号表示可添加，圆形垃圾桶表示已安装。
///
/// 规则：只有「已安装」货架上的卡片可以右键自定义图标/颜色；
/// 「可添加」货架上的卡片是待安装的候选项，不提供自定义入口。
/// 其余位置的自动化卡片（平台页、监视器、运行卡片）都可以自定义。
struct AutomationCenterCard<Accessory: View>: View {
    @EnvironmentObject private var model: AppModel
    let icon: String
    let title: String
    let tint: Color
    let namespace: String
    let customizable: Bool
    private let accessory: Accessory

    init(icon: String, title: String, tint: Color, namespace: String,
         customizable: Bool,
         @ViewBuilder accessory: () -> Accessory) {
        self.icon = icon
        self.title = title
        self.tint = tint
        self.namespace = namespace
        self.customizable = customizable
        self.accessory = accessory()
    }

    private var appearanceKey: String { "\(namespace).\(title)" }
    private var effectiveIcon: String { model.cardIcon(icon, key: appearanceKey) }
    private var selectedPalette: CardPalette? {
        model.cardColors[appearanceKey].flatMap(CardPalette.stored)
    }
    private var effectivePalette: CardPalette? {
        selectedPalette ?? CardPalette.matching(tint)
    }
    private var resolvedTint: Color {
        effectivePalette?.color ?? model.cardTint(tint, key: appearanceKey)
    }

    @ViewBuilder
    var body: some View {
        if customizable {
            cardContent
                .contentShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
                .overlay {
                    RightClickCatcher {
                        model.cardIconSearch = ""
                        model.cardEditorKey = appearanceKey
                    }
                }
                .popover(isPresented: Binding(
                    get: { model.cardEditorKey == appearanceKey },
                    set: { if !$0 && model.cardEditorKey == appearanceKey { model.cardEditorKey = nil } }
                ), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                    CardAppearancePopover(defaultIcon: icon, cardKey: appearanceKey,
                                          cardTitle: title, cardSubtitle: "",
                                          resolvedPreviewColor: resolvedTint)
                        .environmentObject(model)
                }
        } else {
            cardContent
        }
    }

    private var cardContent: some View {
        // 和自动化专属页网格色卡完全同一套尺寸与分布：
        // 110pt 高、上下各 18pt、图标到标题之间的剩余空间由 Spacer 均分。
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top) {
                Image(systemName: effectiveIcon)
                    .resizable()
                    .scaledToFit()
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .frame(width: 24, height: 24)
                Spacer(minLength: 8)
                accessory.frame(minHeight: 32)
            }
            Spacer(minLength: 6)
            Text(title)
                .font(.glassCardTitle)
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, automationCardVerticalInset)
        .frame(minWidth: automationShelfCardWidth,
               maxWidth: automationShelfCardWidth,
               minHeight: automationCardHeight,
               maxHeight: automationCardHeight,
               alignment: .topLeading)
        .shortcutCardSurface(resolved: resolvedTint, palette: effectivePalette)
    }
}

/// 外部自动化包还没有界面实现，这里给一个说明页 + 卸载入口。
struct ExternalAutomationView: View {
    @EnvironmentObject private var model: AppModel
    let folderName: String

    private var package: AutomationPackage? {
        model.installedPackages.first(where: { $0.id == folderName })
    }

    var body: some View {
        VStack(spacing: 14) {
            if let package {
                Image(systemName: package.symbol)
                    .font(.system(size: 34, weight: .regular))
                    .foregroundStyle(.secondary)
                Text(package.name)
                    .font(.system(size: 17, weight: .semibold))
                Text(package.directory.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                Text(String(localized: "这个自动化还没有界面实现，先作为设备上的项目显示在这里。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                Button(String(localized: "卸载")) {
                    model.uninstallPackage(package)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                ContentUnavailableView(String(localized: "自动化项目不存在"),
                                       systemImage: "shippingbox",
                                       description: Text(String(localized: "它可能已经被卸载了。")))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(rightPageMargin)
    }
}
