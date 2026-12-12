// 自动化指令 · 聊天 App 可见性助手
//
// 无人值守提取时，用户没有开着的聊天 App 不应该在提取结束后留一个窗口在眼前。
// 这里只做两件事：
//   apphide <bundleID> hide   把 App 收进后台（进程继续运行，窗口不再显示）
//   apphide <bundleID> show   让 App 重新可见（不主动抢前台，抢了有 FrontGuard 兜）
//
// 没有走 System Events：那会额外触发「自动化」权限弹窗，而 NSRunningApplication
// 足够用，三种聊天软件都支持。

import AppKit

let args = CommandLine.arguments
guard args.count >= 3 else {
    FileHandle.standardError.write(Data("usage: apphide <bundleID> state|hide|show\n".utf8))
    exit(2)
}
let bundleID = args[1]
let action = args[2]

guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
    print("state=not-running")
    exit(action == "state" ? 0 : 3)
}

switch action {
case "state":
    print("state=\(app.isHidden ? "hidden" : "visible")")
    exit(0)
case "hide":
    app.hide()
    // hide() 是异步的，等状态落定再返回，调用方拿到结论才可靠。
    let deadline = Date().addingTimeInterval(3)
    while !app.isHidden && Date() < deadline { usleep(50_000) }
    print("hidden=\(app.isHidden)")
    exit(app.isHidden ? 0 : 1)
case "show":
    if app.isHidden { app.unhide() }
    let deadline = Date().addingTimeInterval(3)
    while app.isHidden && Date() < deadline { usleep(50_000) }
    print("hidden=\(app.isHidden)")
    exit(app.isHidden ? 1 : 0)
default:
    FileHandle.standardError.write(Data("unknown action \(action)\n".utf8))
    exit(2)
}
