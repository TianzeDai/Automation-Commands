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
    private var didReplay = false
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
        if !didReplay {
            // 很多教务页面用 ksrq/jsrq 之类日期参数只请求“本周”。
            // 在页面上下文里把日期范围放宽后重放一次，拿到整学期数据。
            didReplay = true
            web.evaluateJavaScript(Self.replayScript) { _, _ in }
            scheduleExtract(after: 3.0)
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

    /// 把页面已经请求过的日期范围接口放宽到前后半年重放一次。
    private static let replayScript = """
    (() => {
      try {
        window.__alWide = window.__alWide || [];
        const fmt = (d) => d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
        const now = new Date();
        const start = fmt(new Date(now.getTime() - 180 * 86400000));
        const end = fmt(new Date(now.getTime() + 180 * 86400000));
        const seen = new Set();
        const urls = performance.getEntriesByType('resource').map((e) => e.name);
        for (const raw of urls) {
          if (!/(ksrq|jsrq|startDate|endDate)=/.test(raw) || seen.has(raw)) continue;
          seen.add(raw);
          const url = raw
            .replace(/(ksrq|startDate)=[^&]*/g, '$1=' + start)
            .replace(/(jsrq|endDate)=[^&]*/g, '$1=' + end);
          fetch(url, { credentials: 'include' })
            .then((response) => response.text())
            .then((text) => {
              if (text && text.length > 40 && text.length < 200000) {
                window.__alWide.push({ url: url.slice(0, 300), text: text });
              }
            })
            .catch(() => {});
        }
      } catch (e) {}
      return 'started';
    })()
    """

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
      const items = [];
      const seenItems = new Set();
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
        // 课表卡片通常把“节次 + 周次 + 地点”放在一个单元格里，单独抽出来
        // 比整张 table 的纯文本更容易让模型正确读取周次。
        const weekdayFor = (node) => {
          try {
            const td = node.closest('td');
            if (!td) return 0;
            const table = td.closest('table');
            if (table) {
              const map = {};
              const rows = Array.from(table.querySelectorAll('tr')).slice(0, 3);
              for (const row of rows) {
                for (const cell of Array.from(row.children)) {
                  const match = clean(cell.innerText).match(/(?:星期|周)([一二三四五六日])/);
                  if (match && cell.cellIndex >= 0) {
                    map[cell.cellIndex] = '一二三四五六日'.indexOf(match[1]) + 1;
                  }
                }
              }
              if (map[td.cellIndex]) return map[td.cellIndex];
            }
            if (td.cellIndex >= 1 && td.cellIndex <= 7) return td.cellIndex;
            if (td.cellIndex >= 0 && td.cellIndex <= 6) return td.cellIndex + 1;
          } catch (e) {}
          return 0;
        };
        let courseNodes = [];
        try {
          courseNodes = Array.from(doc.querySelectorAll(
            '.course-item, .courseItem, [class*="course-item"], [class*="courseItem"], [class*="course_list"] li'
          )).slice(0, 500);
        } catch (e) {}
        for (const node of courseNodes) {
          // 很多课表把详情放在隐藏的 tooltip/popover 里，innerText 读不到；
          // textContent 能拿到每个 <p> 的课程名、节次/周次和地点。
          const parts = Array.from(node.querySelectorAll('p'))
            .map((p) => clean(p.textContent))
            .filter(Boolean);
          const text = (parts.length ? parts.join(' | ') : clean(node.textContent))
            .replace(/\\s+/g, ' ')
            .trim();
          if (text.length >= 6 && text.length <= 400) {
            const weekday = weekdayFor(node);
            const prefix = weekday >= 1 && weekday <= 7 ? ('星期' + '一二三四五六日'[weekday - 1] + '：') : '';
            const line = prefix + text;
            if (!seenItems.has(line)) {
              seenItems.add(line);
              items.push(line);
            }
          }
        }
      }
      return JSON.stringify({
        url: document.URL || location.href,
        final_url: location.href,
        title: document.title || '',
        text: texts.join('\\n\\n').slice(0, 80000),
        tables: tables.join('\\n\\n').slice(0, 90000),
        items: items.slice(0, 400),
        api: (window.__alWide || []).slice(0, 12)
      });
    })()
    """
}
