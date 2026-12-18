// 自动化指令 · 企业微信后台可访问性控制
//
// 企业微信会把自己窗口的位置夹在屏幕内：用 AX 把窗口设到屏幕外会被它
// 拉回 (0, 33)，所以「把窗口停到菜单栏后面」这一招对它无效（窗口会一直
// 留在用户眼前）。企业微信隐藏时仍能被 ScreenCaptureKit 截图，但隐藏窗口
// 收不到后台注入的鼠标 / 滚轮事件。
//
// 这里的两个动作走辅助功能 API，和窗口是否可见无关，于是企业微信可以
// 全程保持隐藏：选中会话行（AXSelected），或拨动滚动条的 AXValue 翻页。
//
// 用法：
//   wecomax <pid> select <x> <y>      选中屏幕点所在的行（会话 / 左侧导航）
//   wecomax <pid> scroll <x> <y> <up|down|top|bottom>
//   wecomax <pid> info                打印各滚动区状态（调试用）

import AppKit
import ApplicationServices

let args = CommandLine.arguments
guard args.count >= 3, let pid = Int32(args[1]) else {
    FileHandle.standardError.write(Data("usage: wecomax <pid> select|scroll|info ...\n".utf8))
    exit(2)
}
let command = args[2]
let axApp = AXUIElementCreateApplication(pid)

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return error == .success ? value : nil
}

func frame(of element: AXUIElement) -> CGRect {
    var point = CGPoint.zero
    var size = CGSize.zero
    if let raw = attribute(element, kAXPositionAttribute as String) {
        AXValueGetValue(raw as! AXValue, .cgPoint, &point)
    }
    if let raw = attribute(element, kAXSizeAttribute as String) {
        AXValueGetValue(raw as! AXValue, .cgSize, &size)
    }
    return CGRect(origin: point, size: size)
}

func elements(_ element: AXUIElement, role: String, depth: Int = 0) -> [AXUIElement] {
    if depth > 20 { return [] }
    var result: [AXUIElement] = []
    if (attribute(element, kAXRoleAttribute as String) as? String) == role {
        result.append(element)
    }
    if let children = attribute(element, kAXChildrenAttribute as String) as? [AXUIElement] {
        for child in children {
            result += elements(child, role: role, depth: depth + 1)
        }
    }
    return result
}

let windows = (attribute(axApp, kAXWindowsAttribute as String) as? [AXUIElement]) ?? []

func rows(at point: CGPoint) -> [AXUIElement] {
    var hits: [AXUIElement] = []
    for window in windows {
        for row in elements(window, role: "AXRow") {
            let rect = frame(of: row)
            if rect.width > 1, rect.height > 1, rect.contains(point) {
                hits.append(row)
            }
        }
    }
    // 嵌套时取最里面（面积最小）的那一行。
    return hits.sorted { frame(of: $0).width * frame(of: $0).height
        < frame(of: $1).width * frame(of: $1).height }
}

func scrollAreas(at point: CGPoint) -> [AXUIElement] {
    var hits: [AXUIElement] = []
    for window in windows {
        for area in elements(window, role: "AXScrollArea") {
            let rect = frame(of: area)
            if rect.width > 1, rect.height > 1, rect.contains(point) {
                hits.append(area)
            }
        }
    }
    return hits.sorted { frame(of: $0).width * frame(of: $0).height
        < frame(of: $1).width * frame(of: $1).height }
}

switch command {
case "select":
    guard args.count >= 5, let x = Double(args[3]), let y = Double(args[4]) else { exit(2) }
    let point = CGPoint(x: x, y: y)
    guard let row = rows(at: point).first else {
        FileHandle.standardError.write(Data("no row at \(x),\(y)\n".utf8))
        exit(4)
    }
    let error = AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue)
    if error != .success {
        FileHandle.standardError.write(Data("select failed: \(error.rawValue)\n".utf8))
        exit(1)
    }
    exit(0)

case "scroll":
    guard args.count >= 6, let x = Double(args[3]), let y = Double(args[4]) else { exit(2) }
    let direction = args[5]
    let point = CGPoint(x: x, y: y)
    guard let area = scrollAreas(at: point).first else {
        FileHandle.standardError.write(Data("no scroll area at \(x),\(y)\n".utf8))
        exit(4)
    }
    guard let rawBar = attribute(area, "AXVerticalScrollBar") else {
        FileHandle.standardError.write(Data("no vertical scroll bar\n".utf8))
        exit(4)
    }
    let bar = rawBar as! AXUIElement
    let current = (attribute(bar, kAXValueAttribute as String) as? NSNumber)?.doubleValue ?? 0
    var contentHeight = frame(of: area).height
    if let raw = attribute(area, "AXContentSize") {
        var size = CGSize.zero
        if AXValueGetValue(raw as! AXValue, .cgSize, &size), size.height > 1 {
            contentHeight = size.height
        }
    }
    let viewport = max(1, frame(of: area).height)
    // 一页大约 85% 的视口高度；换算成滚动条 0…1 的进度。
    let page = max(0.01, min(0.9, viewport * 0.85 / max(contentHeight, viewport)))
    var next: Double
    switch direction {
    case "top": next = 0
    case "bottom": next = 1
    case "up": next = max(0, current - page)
    case "down": next = min(1, current + page)
    default: exit(2)
    }
    let error = AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: next))
    if error != .success {
        FileHandle.standardError.write(Data("scroll failed: \(error.rawValue)\n".utf8))
        exit(1)
    }
    exit(0)

case "info":
    for window in windows {
        for area in elements(window, role: "AXScrollArea") {
            let rect = frame(of: area)
            var value = "?"
            if let raw = attribute(area, "AXVerticalScrollBar"),
               let number = attribute(raw as! AXUIElement, kAXValueAttribute as String) as? NSNumber {
                value = number.stringValue
            }
            print("\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height)) value=\(value)")
        }
    }
    exit(0)

default:
    exit(2)
}
