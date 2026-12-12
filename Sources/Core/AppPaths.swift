// 自动化指令 · AppPaths
// 数据、报告、源码脚本的统一路径，避免各文件重复拼接。

import Foundation

enum AppPaths {
    static let supportDirectory = NSHomeDirectory() + "/Documents/auto-command"
    static let dataDirectory = supportDirectory + "/data"
    static let reportsDirectory = supportDirectory + "/reports"
    static let projectDirectory = supportDirectory + "/automated-commands"
    static let scriptsDirectory = projectDirectory + "/Scripts"
}
