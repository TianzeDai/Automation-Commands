import Foundation

final class ScheduledTaskInstaller {
    static let shared = ScheduledTaskInstaller()

    private let defaults = UserDefaults.standard
    private let fileManager = FileManager.default
    private let chatLabel = "com.automationcommands.app.daily-chat"
    private let courseLabel = "com.automationcommands.app.weekly-course"

    private var agentDirectory: URL {
        fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    private var dataDirectory: URL {
        URL(fileURLWithPath: AppPaths.dataDirectory, isDirectory: true)
    }

    func sync() {
        guard let executable = Bundle.main.executableURL else { return }
        try? fileManager.createDirectory(at: agentDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        removeStaleAgents(executable: executable)

        if defaults.bool(forKey: "native_scheduleDailyEnabled") {
            let time = Date(timeIntervalSince1970: defaults.double(forKey: "native_scheduleDailyTime"))
            let comps = Calendar.current.dateComponents([.hour, .minute], from: time)
            write(label: chatLabel, executable: executable, task: "chat",
                  hour: comps.hour ?? 8, minute: comps.minute ?? 0, weekday: nil)
        } else {
            remove(label: chatLabel)
        }

        if defaults.bool(forKey: "native_courseImportAutoEnabled") {
            let time = Date(timeIntervalSince1970: defaults.double(forKey: "native_courseImportTime"))
            let comps = Calendar.current.dateComponents([.hour, .minute], from: time)
            let appWeekday = defaults.integer(forKey: "native_courseImportWeekday")
            // Foundation: 1 = Sunday ... 7 = Saturday.
            // launchd: 0 or 7 = Sunday, 1 = Monday ... 6 = Saturday.
            let launchWeekday = appWeekday == 1 ? 0 : max(1, min(6, appWeekday - 1))
            write(label: courseLabel, executable: executable, task: "course-import",
                  hour: comps.hour ?? 8, minute: comps.minute ?? 0, weekday: launchWeekday)
        } else {
            remove(label: courseLabel)
        }
    }

    /// 旧版本用过另一套 label。升级后把仍指向本 App 的其他代理删掉，
    /// 避免新旧两个 agent 同时触发。只处理 ProgramArguments 指向当前可执行
    /// 文件的 plist，不会碰系统里别的代理。
    private func removeStaleAgents(executable: URL) {
        guard let files = try? fileManager.contentsOfDirectory(at: agentDirectory,
                                                               includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "plist" {
            guard let data = try? Data(contentsOf: file),
                  let object = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil) as? [String: Any],
                  let label = object["Label"] as? String,
                  let arguments = object["ProgramArguments"] as? [String],
                  arguments.first == executable.path,
                  label != chatLabel, label != courseLabel else { continue }
            bootout(file)
            try? fileManager.removeItem(at: file)
        }
    }

    private func write(label: String, executable: URL, task: String, hour: Int, minute: Int, weekday: Int?) {
        let plist = agentDirectory.appendingPathComponent("\(label).plist")
        var interval: [String: Any] = ["Hour": hour, "Minute": minute]
        if let weekday { interval["Weekday"] = weekday }
        let log = dataDirectory.appendingPathComponent("scheduler-\(task).log").path
        let plistObject: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable.path, "--scheduled-task", task],
            "StartCalendarInterval": interval,
            "RunAtLoad": false,
            "ProcessType": "Background",
            "ThrottleInterval": 30,
            "StandardOutPath": log,
            "StandardErrorPath": log
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plistObject, format: .xml, options: 0) else { return }
        try? data.write(to: plist, options: .atomic)
        bootout(plist)
        bootstrap(plist)
    }

    private func remove(label: String) {
        let plist = agentDirectory.appendingPathComponent("\(label).plist")
        bootout(plist)
        try? fileManager.removeItem(at: plist)
    }

    private func bootout(_ plist: URL) {
        runLaunchctl(["bootout", "gui/\(getuid())", plist.path])
    }

    private func bootstrap(_ plist: URL) {
        runLaunchctl(["bootstrap", "gui/\(getuid())", plist.path])
    }

    private func runLaunchctl(_ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}
