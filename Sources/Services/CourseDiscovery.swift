// 自动化指令 · 课程检索
//
// 检索在应用自己的隐藏 WKWebView 里完成，直接复用「登录」窗口建立的
// WebKit 会话；不再依赖 Safari 当前标签页，也不再把课程清单写死在代码里。
// 每个平台的课程 URL 都从平台页面/接口实时解析，检索结果就是唯一来源。

import AppKit
import WebKit

enum CourseDiscoveryError: LocalizedError {
    case loginRequired
    case empty
    case loadFailed
    case cancelled

    var errorDescription: String? {
        switch self {
        case .loginRequired:
            return String(localized: "登录已过期，请先登录后再检索。")
        case .empty:
            return String(localized: "没有检索到课程，请确认课程列表可以正常打开。")
        case .loadFailed:
            return String(localized: "课程列表页面加载失败。")
        case .cancelled:
            return String(localized: "已停止。")
        }
    }
}

@MainActor
final class CourseDiscovery: NSObject, WKNavigationDelegate {
    typealias Completion = (Result<[Course], Error>) -> Void

    private let site: Site
    private let completion: Completion
    private var webView: WKWebView?
    private var window: NSWindow?
    private var pollTimer: Timer?
    private var timeoutTimer: Timer?
    private var didStartHarvest = false
    private var sawEmptyState = false
    private var finished = false
    private var startedAt = Date()

    private static let timeout: TimeInterval = 45

    init(site: Site, completion: @escaping Completion) {
        self.site = site
        self.completion = completion
        super.init()
    }

    /// 每个平台的课程列表页。只用于打开用户自己的课程列表，不包含任何课程数据。
    static func listURL(for site: Site) -> URL {
        switch site {
        case .yuketang:
            return URL(string: "https://changjiang.yuketang.cn/v2/web/index")!
        case .mooc:
            return URL(string: "https://www.icourse163.org/home.htm#/home/course")!
        }
    }

    func start() {
        startedAt = Date()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.addUserScript(WKUserScript(
            source: Self.harvestScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))

        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        web.navigationDelegate = self
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

        // 和 DirectWebRunner 一样放在屏幕外：WKWebView 需要窗口才能稳定渲染，
        // 但检索过程不应该抢走用户正在用的窗口。
        let win = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1280, height: 900),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.title = site.title
        win.contentView = web
        win.isReleasedWhenClosed = false
        win.orderOut(nil)

        self.webView = web
        self.window = win

        let timer = Timer(timeInterval: Self.timeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.finish(.failure(CourseDiscoveryError.loadFailed))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        timeoutTimer = timer

        web.load(URLRequest(url: Self.listURL(for: site)))
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        teardown()
    }

    // MARK: - Navigation

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // SPA 首屏渲染和登录态跳转都需要一点时间，先等两秒再轮询。
        schedulePoll(after: 2.0)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    private func schedulePoll(after delay: TimeInterval) {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func poll() {
        guard !finished, let web = webView else { return }
        if Date().timeIntervalSince(startedAt) > Self.timeout {
            finish(.failure(CourseDiscoveryError.loadFailed))
            return
        }
        let probe = """
        (function () {
          var text = (document.body && document.body.innerText) || '';
          var cards = document.querySelectorAll('.course-card-wrapper, .lesson-cardS, a[href*="/studentLog/"], a[href*="/learn/"], a[href*="/mooc/learn/"]').length;
          return JSON.stringify({
            url: location.href,
            title: document.title || '',
            cards: cards,
            text: text.slice(0, 800)
          });
        })()
        """
        web.evaluateJavaScript(probe) { [weak self] result, _ in
            guard let self, !self.finished else { return }
            guard let text = result as? String,
                  let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                self.schedulePoll(after: 1.5)
                return
            }
            let url = (object["url"] as? String) ?? ""
            let title = (object["title"] as? String) ?? ""
            let body = (object["text"] as? String) ?? ""
            let cards = (object["cards"] as? Int) ?? 0

            if self.isLoginPage(url: url, title: title, body: body, cards: cards) {
                self.finish(.failure(CourseDiscoveryError.loginRequired))
                return
            }

            let ready: Bool
            switch self.site {
            case .yuketang:
                // 接口比 DOM 更可靠：只要已经落到学生端页面，就直接拉课程接口。
                ready = url.contains("/v2/web/") || cards > 0
            case .mooc:
                ready = cards > 0
                    || body.contains("还未学习任何课程")
                    || body.contains("暂无课程")
                    || body.contains("没有课程")
            }
            if ready {
                if body.contains("还未学习任何课程") || body.contains("暂无课程") || body.contains("没有课程") {
                    self.sawEmptyState = true
                }
                self.harvest()
            } else {
                self.schedulePoll(after: 1.5)
            }
        }
    }

    private func isLoginPage(url: String, title: String, body: String, cards: Int) -> Bool {
        let lower = url.lowercased()
        if lower.contains("passport") || lower.contains("/login") || lower.contains("signin") { return true }
        if site == .yuketang && lower.contains("/web/?next=") { return true }
        if title.contains("登录") && cards == 0 { return true }
        if cards > 0 { return false }
        return body.contains("扫码登录")
            || body.contains("账号登录")
            || body.contains("密码登录")
            || body.contains("立即登录")
            || body.contains("登录 | 注册")
    }

    private func harvest() {
        guard !finished, !didStartHarvest, let web = webView else { return }
        didStartHarvest = true
        let script = site == .yuketang ? Self.yuketangScript : Self.moocScript
        web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self, !self.finished else { return }
            switch result {
            case .success(let value):
                let courses = self.parse(value)
                if courses.isEmpty {
                    if self.sawEmptyState {
                        self.finish(.failure(CourseDiscoveryError.empty))
                        return
                    }
                    // 页面可能还在更新分页；短时间内重试，超时后按“没有课程”处理。
                    if Date().timeIntervalSince(self.startedAt) < Self.timeout - 5 {
                        self.didStartHarvest = false
                        self.schedulePoll(after: 1.5)
                    } else {
                        self.finish(.failure(CourseDiscoveryError.empty))
                    }
                } else {
                    self.finish(.success(courses))
                }
            case .failure(let error):
                self.finish(.failure(error))
            }
        }
    }

    private func parse(_ value: Any?) -> [Course] {
        guard let text = value as? String,
              let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["courses"] as? [[String: Any]] else { return [] }

        var seen = Set<String>()
        var courses: [Course] = []
        for item in items {
            guard let rawName = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawName.isEmpty,
                  var href = (item["href"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !href.isEmpty else { continue }
            if href.hasPrefix("//") {
                href = "https:" + href
            } else if !href.lowercased().hasPrefix("http") {
                let host = site == .yuketang ? "https://changjiang.yuketang.cn" : "https://www.icourse163.org"
                href = host + (href.hasPrefix("/") ? href : "/" + href)
            }
            guard seen.insert(href).inserted else { continue }
            courses.append(Course(site: site, name: rawName, url: href))
        }
        return courses
    }

    private func finish(_ result: Result<[Course], Error>) {
        guard !finished else { return }
        finished = true
        teardown()
        completion(result)
    }

    private func teardown() {
        pollTimer?.invalidate(); pollTimer = nil
        timeoutTimer?.invalidate(); timeoutTimer = nil
        let web = webView
        webView = nil
        web?.stopLoading()
        web?.navigationDelegate = nil
        web?.removeFromSuperview()
        window?.orderOut(nil)
        window?.contentView = nil
        window?.delegate = nil
        window = nil
    }

    // MARK: - 页面采集脚本

    /// 页面一加载就挂上 XHR 监听，记录平台自己请求到的课程列表。
    /// 这是 DOM 结构变化时的兜底，不额外发请求、不伪造接口签名。
    private static let harvestScript = """
    (function () {
      if (window.__alCourseHarvest) return;
      window.__alCourseHarvest = [];
      var push = function (text) {
        try {
          var json = JSON.parse(text);
          if (json && json.result && Array.isArray(json.result.list)) json = json.result;
          if (json && Array.isArray(json.list)) window.__alCourseHarvest.push(json);
        } catch (e) {}
      };
      var open = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__alURL = String(url || '');
        return open.apply(this, arguments);
      };
      var send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function () {
        var xhr = this;
        xhr.addEventListener('load', function () {
          try {
            var url = xhr.__alURL || xhr.responseURL || '';
            if (!/learnerCourseRpcBean|getMyLearnedCoursePanelList|getOtherLearnedCoursePagination/i.test(url)) return;
            if (xhr.responseType && xhr.responseType !== 'text') return;
            push(xhr.responseText);
          } catch (e) {}
        });
        return send.apply(this, arguments);
      };
    })();
    """

    private static let yuketangScript = """
    const courses = [];
    const clean = function (s) { return String(s || '').replace(/\\s+/g, ' ').trim(); };

    try {
      const response = await fetch('/v2/api/web/courses/list?identity=2', {
        credentials: 'include',
        headers: { 'Accept': 'application/json' }
      });
      const payload = await response.json();
      const list = payload && payload.data && payload.data.list;
      if (Array.isArray(list)) {
        for (const item of list) {
          const course = item.course || {};
          const classroomID = item.classroom_id || course.classroom_id;
          const universityID = course.university_id !== null && course.university_id !== undefined ? course.university_id : '';
          let platform = course.platform;
          if (platform === null || platform === undefined || platform === '') {
            platform = /^\\d+$/.test(String(universityID)) ? '3' : '';
          }
          const name = clean(course.name || item.name || item.short_name);
          if (!classroomID || !name) continue;
          courses.push({
            name: name,
            href: 'https://changjiang.yuketang.cn/v2/web/studentLog/' + classroomID
              + '?university_id=' + encodeURIComponent(universityID)
              + '&platform_id=' + encodeURIComponent(platform)
              + '&classroom_id=' + classroomID
              + '&content_url='
          });
        }
      }
    } catch (e) {}

    if (!courses.length) {
      for (const element of document.querySelectorAll('.lesson-cardS')) {
        let view = element.__vue__;
        let card = null;
        for (let depth = 0; view && depth < 10; depth++, view = view.$parent) {
          const props = view.$props || {};
          if (props.cardData) { card = props.cardData; break; }
          if (props.courseData) { card = props.courseData; break; }
          if (view.cardData) { card = view.cardData; break; }
        }
        if (!card) continue;
        const course = card.course || {};
        const classroomID = card.classroom_id || course.classroom_id;
        const universityID = course.university_id !== null && course.university_id !== undefined ? course.university_id : '';
        let platform = course.platform;
        if (platform === null || platform === undefined || platform === '') {
          platform = /^\\d+$/.test(String(universityID)) ? '3' : '';
        }
        const name = clean(course.name || card.name || element.innerText);
        if (!classroomID || !name) continue;
        courses.push({
          name: name,
          href: 'https://changjiang.yuketang.cn/v2/web/studentLog/' + classroomID
            + '?university_id=' + encodeURIComponent(universityID)
            + '&platform_id=' + encodeURIComponent(platform)
            + '&classroom_id=' + classroomID
            + '&content_url='
        });
      }
    }

    if (!courses.length) {
      for (const link of document.querySelectorAll('a[href*="/studentLog/"]')) {
        const name = clean(link.getAttribute('title') || link.innerText);
        if (name && link.href) courses.push({ name: name, href: link.href });
      }
    }

    return JSON.stringify({ courses: courses });
    """

    private static let moocScript = """
    const courses = [];
    const clean = function (s) { return String(s || '').replace(/\\s+/g, ' ').trim(); };
    const absolute = function (value) {
      if (!value) return '';
      if (value.indexOf('//') === 0) return 'https:' + value;
      if (/^https?:/i.test(value)) return value;
      try { return new URL(value, location.href).href; } catch (e) { return ''; }
    };
    const titleOf = function (card) {
      const image = card.querySelector('img[alt]');
      if (image && clean(image.alt)) return clean(image.alt);
      const node = card.querySelector('.title .text > .text')
        || card.querySelector('.title .text')
        || card.querySelector('.title');
      return clean(node && node.innerText);
    };

    // 课程卡片用的是页面自己的 window.open 跳转，没有 href。
    // 临时接管 window.open，点一下卡片就能拿到平台自己算好的学习页地址。
    let lastSignature = null;
    for (let page = 0; page < 20; page++) {
      const cards = Array.from(document.querySelectorAll('.course-card-wrapper'));
      if (!cards.length) break;
      // 只有一页时“下一页”按钮可能仍然可点但没有任何效果；
      // 用卡片标题签名判断是否真的翻页，避免空点 20 次。
      const signature = cards.map(titleOf).join('|');
      if (lastSignature !== null && signature === lastSignature) break;
      lastSignature = signature;
      const originalOpen = window.open;
      const captured = [];
      window.open = function (url) { captured.push(String(url || '')); return null; };
      try {
        for (const card of cards) {
          const name = titleOf(card);
          const link = card.querySelector('a.j-course-card-box') || card.querySelector('a');
          if (!link) continue;
          const before = captured.length;
          try { link.dispatchEvent(new MouseEvent('click', { bubbles: false, cancelable: true })); } catch (e) {}
          if (captured.length > before) {
            const href = absolute(captured[captured.length - 1]);
            if (href) courses.push({ name: name, href: href });
          }
        }
      } finally {
        window.open = originalOpen;
      }

      const next = document.querySelector('.ux-pager_btn__next');
      const disabled = !next || next.classList.contains('z-dis') || next.getAttribute('aria-disabled') === 'true';
      if (disabled) break;
      const clickable = next.querySelector('a') || next;
      clickable.click();
      await new Promise(function (resolve) { setTimeout(resolve, 1600); });
    }

    // 兜底：用页面自己请求到的课程接口响应拼出学习页地址。
    if (!courses.length && Array.isArray(window.__alCourseHarvest)) {
      for (const payload of window.__alCourseHarvest) {
        for (const item of (payload.list || [])) {
          const course = item.course || item;
          const term = course.termPanel || {};
          const school = (course.schoolPanel && course.schoolPanel.shortName)
            || course.schoolShortName
            || item.schoolShortName
            || '';
          const courseID = course.id || item.courseId;
          const termID = term.id || item.termId;
          if (!courseID) continue;
          const name = clean(course.name || item.courseName);
          if (!name) continue;
          courses.push({
            name: name,
            href: 'https://www.icourse163.org/mooc/learn/'
              + encodeURIComponent(school) + '-' + encodeURIComponent(courseID)
              + '/content' + (termID ? '?tid=' + encodeURIComponent(termID) : '')
          });
        }
      }
    }

    if (!courses.length) {
      for (const link of document.querySelectorAll('a[href*="/mooc/learn/"], a[href*="/learn/"]')) {
        const name = clean(link.getAttribute('title') || link.innerText);
        const href = absolute(link.href);
        if (name && href) courses.push({ name: name, href: href });
      }
    }

    return JSON.stringify({ courses: courses });
    """
}
