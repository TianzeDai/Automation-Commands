// 自动化指令 · 聊天窗口停放助手
//
// 无人值守读取聊天时，窗口既不能出现在用户眼前，又必须保持“可见”才能
// 被 screencapture -l 截图、被后台事件点击。这里把窗口移到屏幕顶端只留
// 1px（藏在菜单栏后面），窗口仍然是 WindowServer 的正常窗口，截图和
// 点击都正常，但用户看不到内容。
//
// 用法：
//   winmove <bundleID> park
//   winmove <bundleID> restore <state.json>
//
// park 会把该 App 的所有正常窗口移到 y = 1 - height，并输出原始位置 JSON；
// restore 按保存的位置移回去。窗口隐藏时也可以移动，所以可以先移好再
// unhide，避免窗口在旧位置闪一下。

import AppKit
import ApplicationServices

let args = CommandLine.arguments
guard args.count >= 3 else {
    FileHandle.standardError.write(Data("usage: winmove <bundleID> park|restore [state.json]\n".utf8))
    exit(2)
}
let bundleID = args[1]
let action = args[2]

guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
    exit(3)
}
let axApp = AXUIElementCreateApplication(app.processIdentifier)

func copyValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

func windowList() -> [AXUIElement] {
    (copyValue(axApp, kAXWindowsAttribute as String) as? [AXUIElement]) ?? []
}

func point(of window: AXUIElement) -> CGPoint? {
    guard let raw = copyValue(window, kAXPositionAttribute as String),
          CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    guard AXValueGetValue(raw as! AXValue, .cgPoint, &point) else { return nil }
    return point
}

func size(of window: AXUIElement) -> CGSize? {
    guard let raw = copyValue(window, kAXSizeAttribute as String),
          CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    var size = CGSize.zero
    guard AXValueGetValue(raw as! AXValue, .cgSize, &size) else { return nil }
    return size
}

func title(of window: AXUIElement) -> String {
    (copyValue(window, kAXTitleAttribute as String) as? String) ?? ""
}

func setPosition(_ window: AXUIElement, _ point: CGPoint) {
    var point = point
    guard let value = AXValueCreate(.cgPoint, &point) else { return }
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
}

switch action {
case "park":
    var states: [[String: Any]] = []
    for (index, window) in windowList().enumerated() {
        guard let position = point(of: window), let size = size(of: window),
              size.width >= 120, size.height >= 80 else { continue }
        states.append([
            "index": index,
            "title": title(of: window),
            "x": Double(position.x),
            "y": Double(position.y),
            "w": Double(size.width),
            "h": Double(size.height),
        ])
        // 1px 留在屏幕顶部，正好被菜单栏挡住；窗口仍然参与合成，
        // screencapture -l 能拿到完整内容。
        // Always park on the primary display's top edge.  Keeping the old x
        // put the 1px sliver on a secondary display, which looked like the
        // window had been moved there.
        setPosition(window, CGPoint(x: 0, y: 1 - size.height))
    }
    guard !states.isEmpty else { exit(4) }
    let data = try! JSONSerialization.data(withJSONObject: states, options: [])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
    exit(0)

case "restore":
    guard args.count >= 4,
          let data = try? Data(contentsOf: URL(fileURLWithPath: args[3])),
          let states = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        exit(5)
    }
    var used = Set<Int>()
    let windows = windowList()
    for state in states {
        guard let x = state["x"] as? Double, let y = state["y"] as? Double,
              let width = state["w"] as? Double, let height = state["h"] as? Double else { continue }
        let wantedTitle = state["title"] as? String ?? ""
        let wantedIndex = state["index"] as? Int ?? -1
        func matches(_ index: Int) -> Bool {
            guard index >= 0, index < windows.count, !used.contains(index),
                  let size = size(of: windows[index]) else { return false }
            return abs(size.width - width) < 2 && abs(size.height - height) < 2
        }
        var chosen: Int?
        if matches(wantedIndex), title(of: windows[wantedIndex]) == wantedTitle {
            chosen = wantedIndex
        } else if matches(wantedIndex) {
            chosen = wantedIndex
        } else if let fallback = windows.indices.first(where: {
            matches($0) && (wantedTitle.isEmpty || title(of: windows[$0]) == wantedTitle)
        }) {
            chosen = fallback
        }
        guard let index = chosen else { continue }
        used.insert(index)
        setPosition(windows[index], CGPoint(x: x, y: y))
    }
    exit(0)

default:
    FileHandle.standardError.write(Data("unknown action \(action)\n".utf8))
    exit(2)
}
