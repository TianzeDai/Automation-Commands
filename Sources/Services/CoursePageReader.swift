// 自动化指令 · 任意课表网页读取器
//
// 在应用内的隐藏 WKWebView 里打开用户填写的课表网址，等页面渲染完成后
// 取出可见文字和 table 行文本，交给 AI 识别。和登录窗口共用默认
// WKWebsiteDataStore，所以登录态可以直接复用；不会打开或激活 Safari。

import AppKit
import WebKit

final class CoursePageReader: NSObject, WKNavigationDelegate {
    enum ReaderError: LocalizedError {
        case invalidURL
        case loadFailed(String)
        case timedOut
        case emptyPage

        var errorDescription: String? {
            switch self {
            case .invalidURL: return String(localized: "课表网址无效。")
            case .loadFailed(let detail): return String(format: String(localized: "网页加载失败：%@"), detail)
            case .timedOut: return String(localized: "网页加载超时，请确认网络和登录状态后重试。")
            case .emptyPage: return String(localized: "网页没有可读取的文字或表格，可能需要登录或页面还没加载完。")
            }
        }
    }

    private var webView: WKWebView?
    private var window: NSWindow?
    private var completion: ((Result<[String: Any], Error>) -> Void)?
    private var timeoutTimer: Timer?
    private var retryTimer: Timer?
    private var startedAt = Date()
    private var attempts = 0
    private var finished = false
    private let timeout: TimeInterval = 45

    func read(url: URL, completion: @escaping (Result<[String: Any], Error>) -> Void) {
        cancel()
        self.completion = completion
        startedAt = Date()
        attempts = 0
        finished = false

        let config = WKWebViewConfiguration()
        // 和“打开登录窗口…”共用会话，用户登录过的教务系统这里直接带 Cookie。
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        web.navigationDelegate = self
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

        // 放在屏幕外：WKWebView 需要窗口才能稳定渲染，但不能抢用户焦点。
        let win = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1280, height: 900),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = web
        win.isReleasedWhenClosed = false
        win.orderOut(nil)

        self.webView = web
        self.window = win

        let timer = Timer(timeInterval: timeout, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.finish(.failure(ReaderError.timedOut)) }
        }
        RunLoop.main.add(timer, forMode: .common)
        timeoutTimer = timer

        web.load(URLRequest(url: url))
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        completion = nil
        teardown()
    }

    private func teardown() {
        timeoutTimer?.invalidate(); timeoutTimer = nil
        retryTimer?.invalidate(); retryTimer = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        window?.orderOut(nil)
        window = nil
    }

    // MARK: - Navigation

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // SPA 课表和教学周数据通常在首屏后再渲染一会儿。
        scheduleExtract(after: 2.0)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(ReaderError.loadFailed(error.localizedDescription)))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(ReaderError.loadFailed(error.localizedDescription)))
    }

    private func scheduleExtract(after delay: TimeInterval) {
        retryTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.extract() }
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    private func extract() {
        guard !finished, let web = webView else { return }
        if Date().timeIntervalSince(startedAt) > timeout {
            finish(.failure(ReaderError.timedOut))
            return
        }
        web.evaluateJavaScript(Self.pageScript) { [weak self] result, error in
            guard let self, !self.finished else { return }
            if error != nil {
                self.retryOrFail()
                return
            }
            guard let text = result as? String,
                  let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                self.retryOrFail()
                return
            }
            let body = (object["text"] as? String) ?? ""
            let tables = (object["tables"] as? String) ?? ""
            if body.trimmingCharacters(in: .whitespacesAndNewlines).count < 30 && tables.isEmpty {
                self.retryOrFail()
                return
            }
            self.finish(.success(object))
        }
    }

    private func retryOrFail() {
        attempts += 1
        if attempts >= 12 {
            finish(.failure(ReaderError.emptyPage))
        } else {
            scheduleExtract(after: 1.0)
        }
    }

    private func finish(_ result: Result<[String: Any], Error>) {
        guard !finished else { return }
        finished = true
        let callback = completion
        completion = nil
        teardown()
        DispatchQueue.main.async { callback?(result) }
    }

    /// 读取页面可见文字、同源 iframe 和表格行。只返回纯文本，不返回脚本和样式。
    private static let pageScript = """
    (() => {
      const clean = (value) => String(value || '')
        .replace(/\\u00a0/g, ' ')
        .replace(/[ \\t]+/g, ' ')
        .replace(/\\n{3,}/g, '\\n\\n')
        .trim();
      const docs = [document];
      for (const frame of document.querySelectorAll('iframe')) {
        try {
          const doc = frame.contentDocument;
          if (doc) docs.push(doc);
        } catch (e) {}
      }
      const tables = [];
      const texts = [];
      for (const doc of docs) {
        try {
          if (doc.body) texts.push(clean(doc.body.innerText || ''));
        } catch (e) {}
        let nodes = [];
        try { nodes = Array.from(doc.querySelectorAll('table')).slice(0, 30); } catch (e) {}
        for (const table of nodes) {
          let rows = [];
          try { rows = Array.from(table.querySelectorAll('tr')).slice(0, 400); } catch (e) {}
          const lines = rows.map((row) => {
            let cells = [];
            try { cells = Array.from(row.querySelectorAll('th,td')); } catch (e) {}
            return cells.map((cell) => clean(cell.innerText).replace(/\\s+/g, ' ')).join(' | ');
          }).filter((line) => line.trim());
          if (lines.length) tables.push(lines.join('\\n'));
        }
      }
      return JSON.stringify({
        url: document.URL || location.href,
        final_url: location.href,
        title: document.title || '',
        text: texts.join('\\n\\n').slice(0, 80000),
        tables: tables.join('\\n\\n').slice(0, 90000)
      });
    })()
    """
}
