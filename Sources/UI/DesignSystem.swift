// 自动化指令 · DesignSystem

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

struct LiquidGlassCardModifier: ViewModifier {
    let tint: Color?
    let fill: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
        let glass: Glass = tint.map { Glass.regular.tint($0) } ?? Glass.regular
        content
            .glassEffect(glass, in: shape)
            .background(fill ?? .clear, in: shape)
    }
}

/// 非液态玻璃卡片：不使用 `.glassEffect`，也不加描边，只用系统实色底。
/// 课程讨论看板的具体报告、日程看板右侧内容、监视器活动记录使用这一套平面卡片。
struct PlainCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
        content
            .background {
                // 系统原生页面灰：浅色 #F6F6F6、深色 #282828。
                // 纯白/深色底上都能看见卡片的 22pt 圆角矩形，不另加描边。
                shape.fill(Color(nsColor: .underPageBackgroundColor))
            }
    }
}

/// 胶囊玻璃：两端为真正的半圆，与窗口右上角圆形刷新键的圆角保持一致。
/// 日程看板 AI 建议的“频率 / 时刻”已改用待确认卡同款原生控件，这里仅保留通用实现。
struct LiquidGlassPillModifier: ViewModifier {
    let tint: Color?
    let fill: Color?

    func body(content: Content) -> some View {
        let shape = Capsule()
        let glass: Glass = tint.map { Glass.regular.tint($0) } ?? Glass.regular
        content
            .glassEffect(glass, in: shape)
            .background(fill ?? .clear, in: shape)
    }
}

struct ShortcutCardSurfaceModifier: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        content.shortcutCardSurface(resolved: color, palette: CardPalette.matching(color))
    }
}

struct ResolvedShortcutCardSurfaceModifier: ViewModifier {
    let color: Color
    let palette: CardPalette?
    @Environment(\.colorScheme) private var colorScheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }

    private var fill: AnyShapeStyle {
        if let palette {
            return AnyShapeStyle(palette.fill)
        }
        return AnyShapeStyle(color)
    }

    /// 和系统“快捷指令”色卡一致：阴影用卡片主色，而不是黑色。
    private var shadowColor: Color {
        (palette?.color ?? color).opacity(colorScheme == .dark ? 0.00 : 0.25)
    }

    func body(content: Content) -> some View {
        content
            .background { shape.fill(fill) }
            .clipShape(shape)
            .shadow(color: shadowColor, radius: 14, x: 0, y: 6)
    }
}

extension View {
    /// 原生液态玻璃卡片的唯一入口：22pt 连续圆角 + 系统玻璃阴影。
    func liquidGlassCard(tint: Color? = nil, fill: Color? = nil) -> some View {
        modifier(LiquidGlassCardModifier(tint: tint, fill: fill))
    }

    /// 平面卡片：与玻璃卡共享 22pt 连续圆角和布局，但不折射、不模糊背景。
    func plainCard() -> some View {
        modifier(PlainCardModifier())
    }

    /// 胶囊玻璃：圆角为控件高度的一半，与工具栏圆形刷新键一致。
    func liquidGlassPill(tint: Color? = nil, fill: Color? = nil) -> some View {
        modifier(LiquidGlassPillModifier(tint: tint, fill: fill))
    }

    func shortcutCardSurface(_ color: Color) -> some View {
        modifier(ShortcutCardSurfaceModifier(color: color))
    }

    func shortcutCardSurface(resolved color: Color, palette: CardPalette? = nil) -> some View {
        modifier(ResolvedShortcutCardSurfaceModifier(color: color, palette: palette))
    }
}

extension Font {
    // Matches the semibold title3 navigation title used by the top bar.
    static let glassCardTitle = Font.title3.weight(.semibold)
    // Caption used by card and section headings.
    static let sectionCaption = Font.caption.weight(.semibold)
}

struct CardNamespaceKey: EnvironmentKey {
    static let defaultValue = "app"
}

extension EnvironmentValues {
    var cardNamespace: String {
        get { self[CardNamespaceKey.self] }
        set { self[CardNamespaceKey.self] = newValue }
    }
}

enum CardPalette: String, CaseIterable, Identifiable {
    // 与原生「快捷指令」图标颜色面板逐项一致：15 色、两行（10 + 5）、顺序相同。
    // 色值直接取自原生面板在浅色/深色外观下的实际渲染结果（sRGB），
    // 每色带上下两档渐变端点，卡片与色板圆点共用同一组端点。
    case red, orange, amber, yellow, green, teal, lightBlue, blue, indigo, purple, lavender, pink, gray, sage, tan

    var id: String { rawValue }

    var title: String {
        switch self {
        case .red: return String(localized: "红色")
        case .orange: return String(localized: "橙色")
        case .amber: return String(localized: "琥珀色")
        case .yellow: return String(localized: "黄色")
        case .green: return String(localized: "绿色")
        case .teal: return String(localized: "青绿色")
        case .lightBlue: return String(localized: "浅蓝色")
        case .blue: return String(localized: "蓝色")
        case .indigo: return String(localized: "靛蓝色")
        case .purple: return String(localized: "紫色")
        case .lavender: return String(localized: "淡紫色")
        case .pink: return String(localized: "粉色")
        case .gray: return String(localized: "灰色")
        case .sage: return String(localized: "灰绿色")
        case .tan: return String(localized: "棕褐色")
        }
    }

    /// 色板中位色（图标中段、色板圆点中心的实际颜色）。
    var color: Color {
        Color(nsColor: Self.dynamicBase[self] ?? .systemGray)
    }

    /// 原生快捷指令图标的填充：顶部略亮、底部略深，整块卡片与 17pt 色板圆点共用。
    var fill: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: Color(nsColor: Self.dynamicTop[self] ?? .systemGray), location: 0),
                .init(color: color, location: 0.5),
                .init(color: Color(nsColor: Self.dynamicBottom[self] ?? .systemGray), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private struct Tones {
        let lightTop: RGB
        let lightBottom: RGB
        let darkTop: RGB
        let darkBottom: RGB
        let lightBase: RGB
        let darkBase: RGB
    }

    private struct RGB {
        let r: Int
        let g: Int
        let b: Int

        init(_ hex: UInt32) {
            r = Int((hex >> 16) & 0xFF)
            g = Int((hex >> 8) & 0xFF)
            b = Int(hex & 0xFF)
        }

        var nsColor: NSColor {
            NSColor(srgbRed: CGFloat(r) / 255.0,
                    green: CGFloat(g) / 255.0,
                    blue: CGFloat(b) / 255.0,
                    alpha: 1)
        }
    }

    /// 依次为：浅色渐变上端、浅色渐变下端、深色渐变上端、深色渐变下端、浅色中位、深色中位。
    private var tones: Tones {
        switch self {
        case .red:
            return Tones(lightTop: RGB(0xFB6B77), lightBottom: RGB(0xFA5967),
                         darkTop: RGB(0xF0686C), darkBottom: RGB(0xED545A),
                         lightBase: RGB(0xFA606C), darkBase: RGB(0xEE5B61))
        case .orange:
            return Tones(lightTop: RGB(0xFF8B70), lightBottom: RGB(0xFF7E60),
                         darkTop: RGB(0xFD8568), darkBottom: RGB(0xFC7555),
                         lightBase: RGB(0xFF8365), darkBase: RGB(0xFC7B5C))
        case .amber:
            return Tones(lightTop: RGB(0xF8AC5D), lightBottom: RGB(0xF7A249),
                         darkTop: RGB(0xF4A552), darkBottom: RGB(0xF39B3B),
                         lightBase: RGB(0xF7A34A), darkBase: RGB(0xF29A39))
        case .yellow:
            return Tones(lightTop: RGB(0xFBC13B), lightBottom: RGB(0xFAB911),
                         darkTop: RGB(0xE8C228), darkBottom: RGB(0xE5BB00),
                         lightBase: RGB(0xFABD25), darkBase: RGB(0xE6BE00))
        case .green:
            return Tones(lightTop: RGB(0x56CC69), lightBottom: RGB(0x3EC657),
                         darkTop: RGB(0x46C35D), darkBottom: RGB(0x26BC48),
                         lightBase: RGB(0x46C85E), darkBase: RGB(0x33BF4F))
        case .teal:
            return Tones(lightTop: RGB(0x00D0B1), lightBottom: RGB(0x00CCA8),
                         darkTop: RGB(0x00C9AB), darkBottom: RGB(0x00C3A2),
                         lightBase: RGB(0x00CEAC), darkBase: RGB(0x00C5A5))
        case .lightBlue:
            return Tones(lightTop: RGB(0x10B8F8), lightBottom: RGB(0x00B0F6),
                         darkTop: RGB(0x70C7ED), darkBottom: RGB(0x5EC1EA),
                         lightBase: RGB(0x00B3F7), darkBase: RGB(0x65C3EB))
        case .blue:
            return Tones(lightTop: RGB(0x398FFF), lightBottom: RGB(0x1B83FF),
                         darkTop: RGB(0x3793FF), darkBottom: RGB(0x1686FF),
                         lightBase: RGB(0x2888FF), darkBase: RGB(0x258BFF))
        case .indigo:
            return Tones(lightTop: RGB(0x5170C6), lightBottom: RGB(0x3E5FBF),
                         darkTop: RGB(0x5170C6), darkBottom: RGB(0x3E5FBF),
                         lightBase: RGB(0x4665C2), darkBase: RGB(0x4665C2))
        case .purple:
            return Tones(lightTop: RGB(0x8E60C6), lightBottom: RGB(0x814EBF),
                         darkTop: RGB(0x8458B8), darkBottom: RGB(0x7644AF),
                         lightBase: RGB(0x8655C2), darkBase: RGB(0x7B4BB3))
        case .lavender:
            return Tones(lightTop: RGB(0xBE81E6), lightBottom: RGB(0xB773E3),
                         darkTop: RGB(0xB376DB), darkBottom: RGB(0xAA67D6),
                         lightBase: RGB(0xBB7BE4), darkBase: RGB(0xAF6FD8))
        case .pink:
            return Tones(lightTop: RGB(0xF791D7), lightBottom: RGB(0xF585D3),
                         darkTop: RGB(0xEB84CB), darkBottom: RGB(0xE975C5),
                         lightBase: RGB(0xF68CD5), darkBase: RGB(0xEA7CC8))
        case .gray:
            return Tones(lightTop: RGB(0x8C96A1), lightBottom: RGB(0x808B96),
                         darkTop: RGB(0x86919B), darkBottom: RGB(0x79848F),
                         lightBase: RGB(0x87919C), darkBase: RGB(0x808B95))
        case .sage:
            return Tones(lightTop: RGB(0x96AD9B), lightBottom: RGB(0x8AA58F),
                         darkTop: RGB(0x96AD9B), darkBottom: RGB(0x8AA58F),
                         lightBase: RGB(0x90A995), darkBase: RGB(0x90A995))
        case .tan:
            return Tones(lightTop: RGB(0xB1987B), lightBottom: RGB(0xA88C6C),
                         darkTop: RGB(0xBDA489), darkBottom: RGB(0xB49A7A),
                         lightBase: RGB(0xAC9274), darkBase: RGB(0xB89F81))
        }
    }

    private func base(dark: Bool) -> NSColor {
        let tones = tones
        return (dark ? tones.darkBase : tones.lightBase).nsColor
    }

    private func top(dark: Bool) -> NSColor {
        let tones = tones
        return (dark ? tones.darkTop : tones.lightTop).nsColor
    }

    private func bottom(dark: Bool) -> NSColor {
        let tones = tones
        return (dark ? tones.darkBottom : tones.lightBottom).nsColor
    }

    private static func dynamicColor(_ key: String,
                                     _ resolve: @escaping (CardPalette, Bool) -> NSColor) -> [CardPalette: NSColor] {
        var result: [CardPalette: NSColor] = [:]
        for palette in allCases {
            let name = NSColor.Name("CardPalette.\(key).\(palette.rawValue)")
            result[palette] = NSColor(name: name) { appearance in
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return resolve(palette, dark)
            }
        }
        return result
    }

    private static let dynamicBase = CardPalette.dynamicColor("Base") { $0.base(dark: $1) }
    private static let dynamicTop = CardPalette.dynamicColor("Top") { $0.top(dark: $1) }
    private static let dynamicBottom = CardPalette.dynamicColor("Bottom") { $0.bottom(dark: $1) }

    static func matching(_ color: Color) -> CardPalette? {
        allCases.first { $0.color == color }
    }

    /// 兼容旧版本写入 UserDefaults 的色板名（mint / cyan / brown）。
    static func stored(_ rawValue: String) -> CardPalette? {
        if let palette = CardPalette(rawValue: rawValue) { return palette }
        switch rawValue {
        case "mint": return .teal
        case "cyan": return .lightBlue
        case "brown": return .tan
        default: return nil
        }
    }
}
