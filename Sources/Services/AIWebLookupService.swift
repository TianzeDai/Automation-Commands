import AppKit
import WebKit

let silentAIWebMediaScript = """
(function () {
  if (window.__AL_SILENT_MEDIA__) return;
  window.__AL_SILENT_MEDIA__ = true;
  const mute = () => document.querySelectorAll('video,audio').forEach((el) => {
    try { el.muted = true; el.volume = 0; } catch (_) {}
  });
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', mute, { once: true });
  else mute();
  const originalPlay = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () {
    try { this.muted = true; this.volume = 0; } catch (_) {}
    return originalPlay.apply(this, arguments);
  };
})();
"""

@MainActor
final class AIWebLookupService: NSObject, WKNavigationDelegate {
    static let shared = AIWebLookupService()

    private let dataDir = URL(fileURLWithPath: AppPaths.dataDirectory, isDirectory: true)
    private var requestURL: URL { dataDir.appendingPathComponent("ai_web_request.json") }
    private var resultURL: URL { dataDir.appendingPathComponent("ai_web_result.json") }
    private var timer: Timer?
    private var webView: WKWebView?
    private var window: NSWindow?
    private var currentID = ""
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func poll() {
        guard currentID.isEmpty,
              let data = try? Data(contentsOf: requestURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String,
              let urlString = obj["url"] as? String,
              let url = URL(string: urlString),
              let scheme = url.scheme, ["http", "https"].contains(scheme) else { return }
        try? FileManager.default.removeItem(at: requestURL)
        currentID = id

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController.addUserScript(WKUserScript(
            source: silentAIWebMediaScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 850), configuration: config)
        web.navigationDelegate = self
        let win = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1200, height: 850),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = web
        win.isReleasedWhenClosed = false
        win.orderOut(nil)
        webView = web
        window = win
        web.load(URLRequest(url: url))
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, self.currentID == id, let web = self.webView else { return }
            self.finish(web: web)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let expected = currentID
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self, !expected.isEmpty, self.currentID == expected, let web = self.webView else { return }
            self.finish(web: web)
        }
    }

    private func finish(web: WKWebView) {
        let js = "JSON.stringify({url:location.href,title:document.title,text:(document.body&&document.body.innerText||'').slice(0,12000)})"
        web.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self, let s = result as? String, let d = s.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { self?.close(); return }
            let url = obj["url"] as? String ?? ""
            let title = obj["title"] as? String ?? ""
            let text = obj["text"] as? String ?? ""
            let login = url.lowercased().contains("login") || url.lowercased().contains("passport")
                || title.contains("登录") || text.contains("扫码登录")
            let payload: [String: Any] = [
                "id": self.currentID,
                "ok": true,
                "url": url,
                "title": title,
                "text": text,
                "login_required": login
            ]
            if let out = try? JSONSerialization.data(withJSONObject: payload) {
                try? out.write(to: self.resultURL, options: .atomic)
            }
            self.close()
        }
    }

    private func close() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        window?.orderOut(nil)
        window = nil
        currentID = ""
    }
}
