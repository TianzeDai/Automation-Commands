// 自动化指令 · AutomationPackages
// “安装 / 卸载”的真实语义：
//   · 内置自动化的脚本文件在 App 包 Contents/Resources 与本地暂存目录之间搬移；
//   · 外部自动化是 ~/Documents/auto-command/Automations 下的一个文件夹（可带 manifest.json），
//     卸载时整个文件夹搬到 Uninstalled，重新添加时再搬回来。
// 搬动会破坏 ad-hoc 签名，所以每次搬完都重新签名；签名失败就把文件搬回去。

import Foundation

/// 一个外部自动化包（设备文件夹里发现的自动化项目）。
struct AutomationPackage: Identifiable, Hashable {
    let id: String          // 文件夹名，作为稳定标识
    let name: String
    let symbol: String
    let subtitle: String
    let directory: URL
}

enum AutomationInstallStore {
    /// 每个内置自动化在 App 包 Resources 里的文件（相对路径）。
    static let builtinPayload: [String: [String]] = [
        "mooc": ["controllers/mooc.js"],
        "yuketang": ["controllers/yuketang.js"],
        "schedule": [
            "chatlib.py", "export_chats.py", "schedule_agent.py", "schedule_ai_lookup.py",
            "schedule_config.py", "schedule_confirm.py", "schedule_edit.py", "schedule_prompt.py",
            "schedule_rules.py", "schedule_suppress.py", "scroll_chat.py"
        ],
        "courseImport": ["course_importer.py"]
    ]

    /// 设备上的自动化项目目录：放子文件夹即为「未安装 / 待添加」的自动化。
    static var automationsDirectory: URL {
        URL(fileURLWithPath: AppPaths.supportDirectory + "/Automations", isDirectory: true)
    }

    /// 暂存根目录：内置自动化的脚本放 Builtin/<id>，外部自动化包放 Packages/<id>。
    static var uninstalledDirectory: URL {
        URL(fileURLWithPath: AppPaths.supportDirectory + "/Uninstalled", isDirectory: true)
    }

    static var builtinStashDirectory: URL {
        uninstalledDirectory.appendingPathComponent("Builtin", isDirectory: true)
    }

    static var packagesStashDirectory: URL {
        uninstalledDirectory.appendingPathComponent("Packages", isDirectory: true)
    }

    // MARK: - 内置自动化

    static func isBuiltinInstalled(_ id: String) -> Bool {
        guard let resources = Bundle.main.resourceURL,
              let files = builtinPayload[id] else { return true }
        return files.contains { FileManager.default.fileExists(atPath: resources.appendingPathComponent($0).path) }
    }

    /// 把内置自动化的文件搬出 App 包。返回 nil 表示成功，否则返回可读错误。
    static func uninstallBuiltin(_ id: String) -> String? {
        guard let resources = Bundle.main.resourceURL,
              let files = builtinPayload[id] else { return nil }
        let store = builtinStashDirectory.appendingPathComponent(id, isDirectory: true)
        var moved: [String] = []
        do {
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
            for relative in files {
                let source = resources.appendingPathComponent(relative)
                guard FileManager.default.fileExists(atPath: source.path) else { continue }
                let destination = store.appendingPathComponent(relative)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: destination.path) {
                    try? FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: source, to: destination)
                moved.append(relative)
            }
        } catch {
            restore(moved, from: store, to: resources)
            return String(format: String(localized: "卸载失败：%@"), error.localizedDescription)
        }
        if let signing = resignApp() {
            restore(moved, from: store, to: resources)
            _ = resignApp()
            return signing
        }
        return nil
    }

    /// 把内置自动化的文件搬回 App 包。
    static func installBuiltin(_ id: String) -> String? {
        guard let resources = Bundle.main.resourceURL,
              let files = builtinPayload[id] else { return nil }
        let store = builtinStashDirectory.appendingPathComponent(id, isDirectory: true)
        var moved: [String] = []
        do {
            for relative in files {
                let source = store.appendingPathComponent(relative)
                guard FileManager.default.fileExists(atPath: source.path) else { continue }
                let destination = resources.appendingPathComponent(relative)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: destination.path) {
                    try? FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: source, to: destination)
                moved.append(relative)
            }
        } catch {
            restore(moved, from: resources, to: store)
            return String(format: String(localized: "安装失败：%@"), error.localizedDescription)
        }
        if let signing = resignApp() {
            restore(moved, from: resources, to: store)
            _ = resignApp()
            return signing
        }
        return nil
    }

    /// 启动时对齐：期望未安装却还在包里的搬出去，期望已安装但被搬走的搬回来。
    /// 只在真有差异时动文件，避免每次启动都重新签名。
    static func reconcileBuiltins(installed: Set<String>) {
        guard let resources = Bundle.main.resourceURL else { return }
        var changed = false
        migrateLegacyStash()
        for (id, files) in builtinPayload {
            let store = builtinStashDirectory.appendingPathComponent(id, isDirectory: true)
            let inBundle = files.contains {
                FileManager.default.fileExists(atPath: resources.appendingPathComponent($0).path)
            }
            let hasStash = files.contains {
                FileManager.default.fileExists(atPath: store.appendingPathComponent($0).path)
            }
            if installed.contains(id), !inBundle, hasStash {
                for relative in files {
                    let source = store.appendingPathComponent(relative)
                    guard FileManager.default.fileExists(atPath: source.path) else { continue }
                    let destination = resources.appendingPathComponent(relative)
                    try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                             withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: destination.path) {
                        try? FileManager.default.removeItem(at: destination)
                    }
                    if (try? FileManager.default.moveItem(at: source, to: destination)) != nil {
                        changed = true
                    }
                }
            } else if !installed.contains(id), inBundle {
                for relative in files {
                    let source = resources.appendingPathComponent(relative)
                    guard FileManager.default.fileExists(atPath: source.path) else { continue }
                    let destination = store.appendingPathComponent(relative)
                    try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                             withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: destination.path) {
                        try? FileManager.default.removeItem(at: destination)
                    }
                    if (try? FileManager.default.moveItem(at: source, to: destination)) != nil {
                        changed = true
                    }
                }
            }
        }
        if changed { _ = resignApp() }
    }

    // MARK: - 外部自动化包

    static func scanInstalledPackages() -> [AutomationPackage] {
        scan(in: automationsDirectory)
    }

    static func scanUninstalledPackages() -> [AutomationPackage] {
        scan(in: packagesStashDirectory)
    }

    /// 「可添加」= 暂存区里的包 + 用户额外添加的搜索文件夹里发现的包。
    static func scanAvailablePackages(in extraFolders: [URL]) -> [AutomationPackage] {
        var result = scan(in: packagesStashDirectory)
        var seen = Set(result.map(\.id))
        for folder in extraFolders {
            for package in scan(in: folder) where !seen.contains(package.id) {
                result.append(package)
                seen.insert(package.id)
            }
        }
        return result
    }

    static func uninstallPackage(_ package: AutomationPackage) -> String? {
        do {
            try FileManager.default.createDirectory(at: packagesStashDirectory, withIntermediateDirectories: true)
            let destination = packagesStashDirectory.appendingPathComponent(package.id, isDirectory: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: package.directory, to: destination)
            return nil
        } catch {
            return String(format: String(localized: "卸载失败：%@"), error.localizedDescription)
        }
    }

    /// 添加一个外部自动化：暂存区里的包直接搬进来，搜索文件夹里发现的包复制进来。
    static func installPackage(_ package: AutomationPackage) -> String? {
        do {
            try FileManager.default.createDirectory(at: automationsDirectory, withIntermediateDirectories: true)
            let destination = automationsDirectory.appendingPathComponent(package.id, isDirectory: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.removeItem(at: destination)
            }
            let parent = package.directory.deletingLastPathComponent().standardizedFileURL
            if parent.path == packagesStashDirectory.standardizedFileURL.path {
                try FileManager.default.moveItem(at: package.directory, to: destination)
            } else {
                try FileManager.default.copyItem(at: package.directory, to: destination)
            }
            return nil
        } catch {
            return String(format: String(localized: "安装失败：%@"), error.localizedDescription)
        }
    }

    // MARK: - 私有

    /// 旧版本把内置自动化的脚本直接放在 Uninstalled/<id>，这里挪到 Builtin/<id>。
    private static func migrateLegacyStash() {
        let fm = FileManager.default
        for id in builtinPayload.keys {
            let legacy = uninstalledDirectory.appendingPathComponent(id, isDirectory: true)
            let modern = builtinStashDirectory.appendingPathComponent(id, isDirectory: true)
            guard fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: modern.path) else { continue }
            try? fm.createDirectory(at: builtinStashDirectory, withIntermediateDirectories: true)
            try? fm.moveItem(at: legacy, to: modern)
        }
    }

    private static func scan(in directory: URL) -> [AutomationPackage] {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let names = (try? fm.contentsOfDirectory(atPath: directory.path))?
            .filter { !$0.hasPrefix(".") && $0 != "README.md" }
            .sorted() ?? []
        return names.compactMap { name in
            let url = directory.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return nil
            }
            let manifest = manifest(in: url)
            return AutomationPackage(id: name,
                                     name: manifest.name ?? name,
                                     symbol: manifest.symbol ?? "shippingbox",
                                     subtitle: manifest.subtitle ?? String(localized: "设备上的自动化项目"),
                                     directory: url)
        }
    }

    private static func manifest(in directory: URL) -> (name: String?, symbol: String?, subtitle: String?) {
        let url = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil, nil)
        }
        return (object["name"] as? String,
                object["symbol"] as? String,
                object["subtitle"] as? String)
    }

    /// 文件签名：App 是 ad-hoc 签名，搬动 Resources 后必须重签才能通过 `codesign --verify`。
    private static func resignApp() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--force", "--deep", "--sign", "-", Bundle.main.bundleURL.path]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = Pipe()
        do {
            try process.run()
        } catch {
            return String(format: String(localized: "重新签名失败：%@"), error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            return String(format: String(localized: "重新签名失败：%@"),
                          text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func restore(_ files: [String], from source: URL, to destination: URL) {
        for relative in files {
            let from = source.appendingPathComponent(relative)
            let to = destination.appendingPathComponent(relative)
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            try? FileManager.default.createDirectory(at: to.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? FileManager.default.moveItem(at: from, to: to)
        }
    }
}
