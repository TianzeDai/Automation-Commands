import AppKit
import WebKit

let silentMediaUserScript = """
(function () {
  if (window.__AL_SILENT_MEDIA__) return;
  window.__AL_SILENT_MEDIA__ = true;
  const mute = () => {
    document.querySelectorAll('video,audio').forEach((el) => {
      try { el.muted = true; el.volume = 0; el.autoplay = true; } catch (_) {}
    });
  };
  const start = () => {
    mute();
    try {
      new MutationObserver(mute).observe(document.documentElement || document, { childList: true, subtree: true });
    } catch (_) {}
    setInterval(mute, 1000);
  };
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', start, { once: true });
  } else {
    start();
  }
  const originalPlay = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () {
    try { this.muted = true; this.volume = 0; } catch (_) {}
    return originalPlay.apply(this, arguments);
  };
})();
"""

struct DirectSnapshot {
    var state: String
    var title: String
    var video: VideoDetail?
    var doc: String? = nil
    var course: CourseProgress?
}

@MainActor
final class DirectWebRunner: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    private let site: Site
    private let courseURL: URL
    private let videoEnabled: Bool
    private let docEnabled: Bool
    private let speed: Double
    private let onStatus: (DirectSnapshot) -> Void
    private let onFinish: (String) -> Void

    private var webView: WKWebView?
    private var window: NSWindow?
    private var timer: Timer?
    private var loginTimer: Timer?
    private var started = false
    private var paused = false

    init(site: Site, courseURL: URL, video: Bool, doc: Bool, speed: Double,
         onStatus: @escaping (DirectSnapshot) -> Void,
         onFinish: @escaping (String) -> Void) {
        self.site = site
        self.courseURL = courseURL
        self.videoEnabled = video
        self.docEnabled = doc
        self.speed = speed
        self.onStatus = onStatus
        self.onFinish = onFinish
        super.init()
    }

    func start() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.addUserScript(WKUserScript(
            source: silentMediaUserScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 820), configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"
        let win = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1200, height: 820),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.title = site.title
        win.contentView = web
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.orderOut(nil)
        self.webView = web
        self.window = win
        web.load(URLRequest(url: courseURL))
        onStatus(DirectSnapshot(state: "opening", title: site.title, video: nil, course: nil))
    }

    func stop() {
        timer?.invalidate(); timer = nil
        loginTimer?.invalidate(); loginTimer = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        window?.orderOut(nil)
        window = nil
        if started { onFinish(String(localized: "已停止。")) } else { onFinish(String(localized: "已停止。")) }
    }

    func togglePause() {
        paused.toggle()
        if paused { webView?.evaluateJavaScript("document.querySelectorAll('video').forEach(v=>{try{v.pause()}catch(e){}})") }
    }

    private func isLoginPage(_ url: String, title: String, text: String) -> Bool {
        let u = url.lowercased()
        if u.contains("passport") || u.contains("login") || u.contains("signin") { return true }
        if site == .yuketang && u.contains("/web/?next=") { return true }
        if title.contains("登录") && text.contains("登录") { return true }
        if text.contains("扫码登录") || text.contains("账号登录") || text.contains("密码登录") || text.contains("微信快捷登录") { return true }
        return false
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // The course page uses popups for some log items; keep everything in
        // the hidden automation webview instead of creating visible windows.
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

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
        completionHandler(nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Give SPA redirects and login overlays a moment to render before
        // deciding that the course page is ready.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.evaluateLogin()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if started || webView != nil { stop() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onStatus(DirectSnapshot(state: "error", title: String(format: String(localized: "页面加载失败：%@"), error.localizedDescription), video: nil, course: nil))
    }

    private func evaluateLogin() {
        let js = "JSON.stringify({url:location.href,title:document.title,text:(document.body&&document.body.innerText||'').slice(0,1200)})"
        webView?.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self, let s = result as? String, let d = s.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            let url = obj["url"] as? String ?? ""
            let title = obj["title"] as? String ?? ""
            let text = obj["text"] as? String ?? ""
            if self.isLoginPage(url, title: title, text: text) {
                self.started = false
                self.onStatus(DirectSnapshot(state: "login-required", title: String(localized: "等待登录"), video: nil, course: nil))
                self.startLoginPoll()
            } else {
                self.loginTimer?.invalidate(); self.loginTimer = nil
                self.hideAutomationWindow()
                self.startAutomation()
            }
        }
    }

    func loginCompleted() {
        loginTimer?.invalidate()
        loginTimer = nil
        started = false
        // Reload the course so the hidden WebKit view picks up the session
        // created by the embedded login window.
        webView?.load(URLRequest(url: courseURL))
    }

    private func startLoginPoll() {
        guard loginTimer == nil else { return }
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.evaluateLogin() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        loginTimer = t
    }

    private func hideAutomationWindow() {
        window?.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        WindowBridge.main?.makeKeyAndOrderFront(nil)
    }

    private func startAutomation() {
        guard !started else { return }
        started = true
        hideAutomationWindow()
        webView?.evaluateJavaScript("try{Object.keys(sessionStorage).forEach(function(k){if(k.indexOf('ykt_')===0||k.indexOf('al_mooc_')===0)sessionStorage.removeItem(k);});}catch(e){}")
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    private func controllerJS() -> String? {
        let name = site == .mooc ? "mooc" : "yuketang"
        let candidates = [
            Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "controllers"),
            Bundle.main.resourceURL?.appendingPathComponent("controllers/\(name).js"),
            URL(fileURLWithPath: AppPaths.scriptsDirectory + "/Controllers/\(name).js")
        ]
        for u in candidates.compactMap({ $0 }) where FileManager.default.fileExists(atPath: u.path) {
            if let text = try? String(contentsOf: u, encoding: .utf8) { return text }
        }
        return nil
    }

    private func tick() {
        guard let web = webView else { return }
        let config = "window.__AL_CONFIG={video:\(videoEnabled),doc:\(docEnabled),speed:\(speed),paused:\(paused),courseURL:\(jsonString(courseURL.absoluteString))};"
        let controller = controllerJS() ?? ""
        web.evaluateJavaScript(config + controller) { [weak self] result, _ in
            guard let self else { return }
            let state = (result as? String) ?? "running"
            self.fetchDetail(state: state)
            if state == "all-complete" || state == "done" || state == "complete" {
                self.finish(String(localized: "课程自动化已完成。"))
            }
        }
    }

    private func fetchDetail(state: String) {
        guard let web = webView else { return }
        let js = """
        (()=>{const v=document.querySelector('video');const b=document.body.innerText||'';let course=null;const m=b.match(/(?:学习|课程|总)进度[^0-9]*([0-9]+)[^0-9]*([0-9]+)/);if(m){const done=Number(m[1]),total=Number(m[2]);course={done,total,percent:total?Math.round(done*1000/total)/10:0,explicit:true};}if(!course){const its=[...document.querySelectorAll('.leaf-item')];if(its.length){const done=its.filter(e=>e.querySelector('.icon-yuanquangou-mianzhuang')||/已完成|100%/.test(e.innerText||'')).length;course={done,total:its.length,percent:Math.round(done*1000/its.length)/10,explicit:false};}}const d=document.querySelector('.mooc-docs-reader__page-status,.doc-page-status');const t=(document.title||'').trim();return JSON.stringify({title:t,video:(v&&isFinite(v.duration)&&v.duration>0)?{time:v.currentTime,duration:v.duration,paused:v.paused}:null,doc:d?d.innerText.trim():null,course});})()
        """
        web.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self, let s = result as? String, let d = s.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            let title = obj["title"] as? String ?? ""
            var video: VideoDetail?
            if let v = obj["video"] as? [String: Any] {
                video = VideoDetail(time: v["time"] as? Double, duration: v["duration"] as? Double, paused: v["paused"] as? Bool)
            }
            var course: CourseProgress?
            if let c = obj["course"] as? [String: Any] {
                course = CourseProgress(done: c["done"] as? Int, total: c["total"] as? Int, percent: c["percent"] as? Double, explicit: c["explicit"] as? Bool)
            }
            let doc = obj["doc"] as? String
            self.onStatus(DirectSnapshot(state: self.paused ? "paused" : state, title: title, video: video, doc: doc, course: course))
        }
    }

    private func finish(_ message: String) {
        timer?.invalidate(); timer = nil
        started = false
        webView?.evaluateJavaScript("document.querySelectorAll('video').forEach(v=>{try{v.pause()}catch(e){}})")
        window?.orderOut(nil)
        onFinish(message)
    }
}

func jsonString(_ value: String) -> String {
    let data = try? JSONSerialization.data(withJSONObject: [value])
    let s = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    return String(s.dropFirst().dropLast())
}


@MainActor
final class EmbeddedLoginWindow: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private static var active: EmbeddedLoginWindow?
    private let titleText: String
    private let home: URL
    private let completion: (([HTTPCookie]) -> Void)?
    private var window: NSWindow?
    private var webView: WKWebView?
    private var didReadCookies = false

    private init(title: String, home: URL, completion: (([HTTPCookie]) -> Void)?) {
        self.titleText = title
        self.home = home
        self.completion = completion
        super.init()
    }

    /// 账号和密码输入已从设置页移除：登录窗口只加载登录页，由用户手动登录。
    static func present(site: Site) {
        active?.close()
        let url = site == .yuketang
            ? "https://changjiang.yuketang.cn/v2/web/index"
            : "https://www.icourse163.org/"
        let login = EmbeddedLoginWindow(title: String(format: String(localized: "登录 %@"), site.title),
                                        home: URL(string: url)!,
                                        completion: nil)
        active = login
        login.show()
    }

    /// 教务系统登录窗口：关闭时把 WKWebView 的 Cookie 交给调用方，
    /// 课程录入脚本用这份会话代替账号密码。
    static func presentCourseImport(url: URL, completion: @escaping ([HTTPCookie]) -> Void) {
        active?.close()
        let login = EmbeddedLoginWindow(title: String(localized: "登录教务系统"), home: url, completion: completion)
        active = login
        login.show()
    }

    private func show() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.addUserScript(WKUserScript(
            source: silentMediaUserScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 860), configuration: config)
        web.navigationDelegate = self
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        win.title = titleText
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 900))
        web.frame = NSRect(x: 0, y: 48, width: 1200, height: 852)
        web.autoresizingMask = [.width, .height]
        container.addSubview(web)
        let done = NSButton(title: String(localized: "登录完成，关闭"), target: self, action: #selector(close))
        done.bezelStyle = .rounded
        done.controlSize = .large
        done.frame = NSRect(x: 20, y: 10, width: 180, height: 30)
        container.addSubview(done)
        win.contentView = container
        win.delegate = self
        win.isReleasedWhenClosed = false
        // 登录窗口也按用户上次调整的大小和位置打开：AppKit 的 frame autosave 在
        // 窗口创建时就把上次的 frame 恢复好，只有第一次打开（没有存档）才居中。
        win.animationBehavior = .none
        win.setFrameAutosaveName("login-window")
        if UserDefaults.standard.string(forKey: "NSWindow Frame login-window") == nil {
            win.center()
        }
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
        self.webView = web
        web.load(URLRequest(url: home))
    }

    private func finish() {
        guard !didReadCookies else { return }
        didReadCookies = true
        guard let completion else { return }
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            DispatchQueue.main.async { completion(cookies) }
        }
    }

    @objc private func close() {
        window?.close()
        EmbeddedLoginWindow.active = nil
        finish()
    }

    func windowWillClose(_ notification: Notification) {
        EmbeddedLoginWindow.active = nil
        webView = nil
        window = nil
        finish()
    }
}
