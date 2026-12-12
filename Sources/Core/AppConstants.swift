// 自动化指令 · AppConstants

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

/// 卡片圆角只属于卡片本身，不参与分栏结构。
let cardCornerRadius: CGFloat = 24
/// 所有页面统一的页面边距：左、右、下用这个值。
let rightPageMargin: CGFloat = 24
/// 顶部内容 inset 是单独的值，不跟着页边距走；所有页面共用这一个值。
let rightPageTopInset: CGFloat = 13
let uiIdleThreshold: TimeInterval = 60

// MARK: - 自动化货架

/// 自动化专属页网格卡片与自动化中心卡片的统一高度（保持不变）。
let automationCardHeight: CGFloat = 110
/// 颜色卡片：高度保持不变，长度统一放宽到黄金分割长度的 1.2 倍，
/// 给选择器、开关等控件留出足够空间（0.618 的原始长度装不下内容）。
/// 自动化专属页 / 自动化中心：110 高、213.6 长（178 × 1.2）。
let automationShelfCardWidth: CGFloat = 213.6
/// 所有颜色卡片统一的上下留白：图标顶边到卡片顶边、最后一行文字底边到
/// 卡片底边都使用这个距离。
let automationCardVerticalInset: CGFloat = 18
/// 监视器不运行时的货架：高度保持它原本的内容高度 124 不变，
/// 长度按同样的放大倍数跟随，因此仍是专属页卡片的等比例放大（约 1.127 倍）。
let monitorCardHeight: CGFloat = 124
let monitorShelfCardWidth: CGFloat = monitorCardHeight * automationShelfCardWidth / automationCardHeight
/// 颜色卡片阴影（radius 14、y 偏移 6）向外扩散约 26pt，上下各留出裁切余量。
let automationShelfShadowTopInset: CGFloat = 22
let automationShelfShadowBottomInset: CGFloat = 34

// MARK: - Split column widths

/// 日程看板分类栏的宽度只记住用户自己拖过的值：
/// 拖动结束时写回 UserDefaults，启动时在第一次布局前同步读回，
/// 作为原生 `.navigationSplitViewColumnWidth(ideal:)` 的 ideal，
/// 这样第一帧就是上次的宽度，启动不闪。
