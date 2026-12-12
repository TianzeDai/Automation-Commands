// 自动化指令 · 应用内讨论浏览器
//
// 无人值守讨论通道：在应用内的隐藏 WKWebView 里打开中国大学MOOC论坛并执行 JS，
// 不打开、不激活、也不抬升 Safari。
//
// 讨论的 AI 与报告逻辑仍在 discussion_agent.py 里，这里只当浏览器执行器：
// Python 往 stdout 写请求行，这里在页面里执行，再把结果写回它的 stdin。
//   {"id":1,"op":"open","url":"https://..."}  打开页面并等加载完成
//   {"id":2,"op":"js","code":"..."}           在页面里执行 JS，返回字符串结果

import AppKit
import WebKit

final class DiscussionInAppRunner: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var webView: WKWebView?
    private var window: NSWindow?
    private var process: Process?
    private var stdoutBuffer = Data()
    private var pendingOpen: (() -> Void)?
    private var openTimer: DispatchWorkItem?
    private var finished = false
    private var stderrTail = ""
    private let logPath: String
    private let onFinish: (Int32, String) -> Void

    init(onFinish: @escaping (Int32, String) -> Void) {
        self.onFinish = onFinish
        self.logPath = AppPaths.dataDirectory + "/discussion.log"
        super.init()
    }

    var isRunning: Bool { process?.isRunning == true }

    func start(scriptPath: URL, courseURL: String, courseName: String,
               scope: String = "teacher", myName: String = "", dryRun: Bool = false) {
        let config = WKWebViewConfiguration()
        // 和「登录」窗口共用默认数据存储，用户登录过慕课后这里直接带会话。
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"
        let win = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1280, height: 900),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = web
        win.isReleasedWhenClosed = false
        // 隐藏窗口会被 WebKit 节流，论坛的异步模块一直停在「正在加载讨论区」，
        // 所以这里在屏幕右下角显示一个不激活的窗口（不抢当前 App 焦点）。
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 1000, height: 720)
        win.setFrame(NSRect(x: screen.maxX - size.width - 24,
                            y: screen.minY + 24,
                            width: size.width, height: size.height), display: false)
        win.orderFrontRegardless()
        webView = web
        window = win

        appendLog("\n== \(courseName) ==\n")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: PythonRuntime.executable)
        var arguments = [scriptPath.path, "--course-url", courseURL,
                         "--course-name", courseName, "--app-browser",
                         "--scope", scope]
        if !myName.isEmpty { arguments += ["--my-name", myName] }
        if dryRun { arguments.append("--dry-run") }
        p.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        let input = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = input
        process = p

        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.appendLog(text)
                self.stderrTail = String((self.stderrTail + text).suffix(2000))
            }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.finish(code: proc.terminationStatus) }
        }
        do {
            try p.run()
        } catch {
            appendLog("启动讨论脚本失败：\(error.localizedDescription)\n")
            finish(code: -1)
        }
    }

    func stop() {
        process?.terminate()
        finish(code: -2)
    }

    // MARK: - 行协议

    private func consume(_ data: Data) {
        stdoutBuffer.append(data)
        while let index = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer[stdoutBuffer.startIndex..<index]
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...index)
            guard !line.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let id = object["id"] as? Int else { continue }
            handle(object, id: id)
        }
    }

    private func handle(_ request: [String: Any], id: Int) {
        let op = request["op"] as? String ?? ""
        switch op {
        case "open":
            guard let raw = request["url"] as? String, let url = URL(string: raw) else {
                reply(id: id, ok: false, result: "", error: "无效的页面地址")
                return
            }
            appendLog("open \(url.absoluteString)\n")
            load(url) { [weak self] error in
                self?.appendLog("open-done \(error ?? "ok")\n")
                self?.reply(id: id, ok: error == nil, result: "", error: error)
            }
        case "js":
            let code = request["code"] as? String ?? ""
            evaluate(code) { [weak self] result, error in
                self?.appendLog("js \(code.prefix(40)) -> \(error ?? "ok") len=\(result.count)\n")
                self?.reply(id: id, ok: error == nil, result: result, error: error)
            }
        default:
            reply(id: id, ok: false, result: "", error: "未知操作：\(op)")
        }
    }

    private func reply(id: Int, ok: Bool, result: String, error: String?) {
        var payload: [String: Any] = ["id": id, "ok": ok, "result": result]
        if let error { payload["error"] = error }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        (process?.standardInput as? Pipe)?.fileHandleForWriting.write(Data(line.utf8))
    }

    private func load(_ url: URL, completion: @escaping (String?) -> Void) {
        // didFinish 和超时只回调一次
        var done = false
        let finishOnce: (String?) -> Void = { [weak self] error in
            guard !done else { return }
            done = true
            self?.openTimer?.cancel()
            self?.openTimer = nil
            self?.pendingOpen = nil
            completion(error)
        }
        pendingOpen = { finishOnce(nil) }
        let timeout = DispatchWorkItem { finishOnce("页面加载超时") }
        openTimer?.cancel()
        openTimer = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 40, execute: timeout)
        webView?.load(URLRequest(url: url))
    }

    private func evaluate(_ code: String, completion: @escaping (String, String?) -> Void) {
        guard let webView else {
            completion("", "浏览器已关闭")
            return
        }
        // WebKit 偶尔不回调（页面正在跳转或 web 进程卡住），这里兜一个超时，
        // 否则 Python 会一直等 stdin。
        var done = false
        let finishOnce: (String, String?) -> Void = { value, error in
            guard !done else { return }
            done = true
            completion(value, error)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            finishOnce("", "页面脚本执行超时")
        }
        webView.evaluateJavaScript(code) { value, error in
            if let error {
                finishOnce("", error.localizedDescription)
                return
            }
            finishOnce(Self.text(from: value), nil)
        }
    }

    // 页面弹窗一律自动放行/取消，避免 WebKit 等用户确认而卡住脚本。
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(false)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        completionHandler(defaultText)
    }

    private static func text(from value: Any?) -> String {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            // JS 布尔值经 evaluateJavaScript 变成 NSNumber；直接 stringValue 会得到
            // "1"/"0"，而 Safari 的 do JavaScript 返回的是 "true"/"false"，
            // 讨论脚本按 "true" 判断页面就绪，这里必须转回同样的文本。
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        case .none:
            return ""
        case let other?:
            return String(describing: other)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        openTimer?.cancel()
        openTimer = nil
        pendingOpen?()
    }

    // MARK: - 收尾

    private func finish(code: Int32) {
        guard !finished else { return }
        finished = true
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        (process?.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        window?.orderOut(nil)
        window = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
        onFinish(code, stderrTail)
    }

    private func appendLog(_ text: String) {
        let path = logPath
        let fm = FileManager.default
        try? fm.createDirectory(atPath: AppPaths.dataDirectory, withIntermediateDirectories: true)
        guard let data = text.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: path)) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}
