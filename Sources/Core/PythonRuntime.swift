// 自动化指令 · PythonRuntime

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

enum PythonRuntime {
    static let executable: String = resolve()

    /// 解析打包脚本：先用 App 内的 Resources，源码运行时回退到 Scripts/<folder>/。
    static func script(_ name: String, in folder: String) -> URL? {
        let fm = FileManager.default
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent(name),
            URL(fileURLWithPath: AppPaths.scriptsDirectory + "/\(folder)/\(name)")
        ]
        return candidates.compactMap { $0 }.first { fm.fileExists(atPath: $0.path) }
    }

    private static func resolve() -> String {
        if let override = ProcessInfo.processInfo.environment["AUTOMATION_PYTHON"],
           !override.isEmpty,
           FileManager.default.isExecutableFile(atPath: override) {
            return override
        }
        let candidates = [
            "/usr/bin/python3",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/python3"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["-c", "import sys, json, subprocess, urllib.request"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 { return path }
            } catch {
                continue
            }
        }
        return candidates[0]
    }
}
