// 自动化指令 · StatusLabel

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

func statusLabel(_ code: String) -> String {
    let labels: [String: String] = [
        "idle": String(localized: "空闲"), "starting": String(localized: "正在启动"),
        "opened": String(localized: "已打开课程"),
        "resumed": String(localized: "已恢复播放"), "playing": String(localized: "正在播放视频"),
        "video-playing": String(localized: "正在播放视频"),
        "video-play": String(localized: "正在开始播放"), "video-paused": String(localized: "视频暂停"),
        "video-starting": String(localized: "正在启动视频"),
        "video-ended": String(localized: "视频结束，等待完成标记"),
        "video-check": String(localized: "等待平台确认完成"),
        "video-not-complete": String(localized: "视频完成标记未出现"),
        "completion-wait": String(localized: "等待平台完成标记"),
        "completion-reload": String(localized: "刷新页面确认完成标记"),
        "completion-missing": String(localized: "缺少平台完成标记"),
        "waiting-video": String(localized: "正在等待视频加载"),
        "doc-paging": String(localized: "正在浏览文档"), "doc-end": String(localized: "文档已到最后一页"),
        "doc-check": String(localized: "等待平台确认文档完成"),
        "doc-not-complete": String(localized: "文档完成标记未出现"),
        "next": String(localized: "正在打开下一项"), "advanced": String(localized: "正在打开下一节"),
        "section-menu": String(localized: "正在切换章节"), "next-section": String(localized: "正在进入下一节"),
        "next-chapter": String(localized: "正在进入下一讲"), "done": String(localized: "已到课程末尾"),
        "stopped": String(localized: "已停止"), "waiting": String(localized: "正在等待页面加载"),
        "waiting-target": String(localized: "等待课程标签页"),
        "engine-down": String(localized: "后台引擎未连接"),
        "error": String(localized: "页面脚本错误"), "incomplete": String(localized: "平台完成度不足"),
        "login-required": String(localized: "等待登录"),
        "novideo": String(localized: "没有可播放视频"), "all-complete": String(localized: "课程已全部完成"),
        "resume-incomplete": String(localized: "已定位未完成内容"),
        "resume-none": String(localized: "没有未完成内容"),
        "skip-test": String(localized: "已跳过随堂测试"), "paused": String(localized: "已暂停"),
        "waiting-list": String(localized: "等待课程目录"),
        "opening": String(localized: "正在打开课程内容"),
        "open-content": String(localized: "正在打开课程内容"),
        "doc-reload": String(localized: "刷新后重新检索文档"),
        "video-reload": String(localized: "刷新后重新检索视频"),
        "course-reload": String(localized: "正在刷新课程目录")
    ]
    return labels[code] ?? (code.isEmpty ? "—" : code)
}
