import Darwin
import Foundation
import Observation
import UIKit
import WebKit

/// Native iOS / iPadOS 27 `WKWebView` browser dedicated to Workspace Pilot's AI Agent, plus a
/// lightweight single-sheet reader when the user taps a URL inside a chat message.
///
/// - Normal web tasks (`browser_open`, `browser_read`, `browser_click`, `browser_type`,
///   `browser_scroll`, `browser_back`) run silently in the background.
/// - Whenever a site requires user login / 2FA / verification, the AI calls blocking
///   `browser_request_user(reason)`, popping `AgentBrowserTakeoverSheet` inside the app
///   and resuming automatically once the user taps "完成并交回 AI".
@MainActor
@Observable
final class InAppBrowserEngine: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = InAppBrowserEngine()

    private static let agentWorld = WKContentWorld.world(name: "workspacepilot-agent")

    private(set) var currentURL: URL?
    private(set) var pageTitle: String = "AI 內置瀏覽器"
    private(set) var progress: Double = 0
    private(set) var isLoading: Bool = false
    private(set) var canGoBack: Bool = false
    private(set) var canGoForward: Bool = false
    private(set) var loadError: String?

    /// True while the AI agent is actively browsing a webpage.
    private(set) var isAgentBrowsing: Bool = false
    private(set) var agentBannerTitle: String = ""

    /// Controls presentation of the blocking AI login/verification takeover sheet.
    var isAgentTakeoverPresented: Bool = false
    private(set) var takeoverReason: String = ""

    /// Lightweight user link preview URL (when user taps a link inside a chat reply).
    var previewURL: URL?

    private var _webView: WKWebView?
    private var progressObs: NSKeyValueObservation?
    private var loadingObs: NSKeyValueObservation?
    private var titleObs: NSKeyValueObservation?
    private var urlObs: NSKeyValueObservation?
    private var backObs: NSKeyValueObservation?
    private var forwardObs: NSKeyValueObservation?
    private var loadContinuation: CheckedContinuation<Void, Never>?
    private var loadToken: UInt64 = 0
    private var loadTimeoutTask: Task<Void, Never>?
    private var handoffContinuation: CheckedContinuation<Void, Never>?
    private var handoffToken: UInt64 = 0
    private var handoffTimeoutTask: Task<Void, Never>?
    private var activeNavigation: WKNavigation?
    private var isAwaitingUserHandoff = false
    private var didHandoffTimeOut = false
    private var browserLeaseOwner: UUID?
    private let browserOpLimiter = AsyncConcurrencyLimiter(maxConcurrent: 1)

    var webView: WKWebView {
        if let existing = _webView { return existing }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        // Keep target="_blank" and window.open() links inside Workspace Pilot rather than escaping to Safari.
        let keepInAppSource = """
        (function() {
          if (window.__workspacePilotInAppPatched) return;
          window.__workspacePilotInAppPatched = true;
          try {
            window.open = function(u) { if (typeof u === 'string' && u.length > 0) { window.location.href = u; } return window; };
            document.addEventListener('click', function(e) {
              var el = e.target;
              while (el && el.tagName !== 'A') el = el.parentElement;
              if (el && el.href && el.target === '_blank') { el.target = '_self'; }
            }, true);
          } catch (_) {}
        })();
        """
        config.userContentController.addUserScript(
            WKUserScript(source: keepInAppSource, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        )

        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 852), configuration: config)
        view.isOpaque = true
        view.backgroundColor = UIColor.secondarySystemBackground
        view.underPageBackgroundColor = UIColor.systemBackground
        view.scrollView.backgroundColor = UIColor.secondarySystemBackground
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 27_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Workspace Pilot/3.7.1 Mobile/15E148 Safari/604.1"

        progressObs = view.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.progress = wv.estimatedProgress
                self.isLoading = wv.isLoading
            }
        }
        loadingObs = view.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self] in
                self?.isLoading = wv.isLoading
            }
        }
        titleObs = view.observe(\.title, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let t = wv.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                    self.pageTitle = t
                }
            }
        }
        urlObs = view.observe(\.url, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self] in
                guard let self, let u = wv.url else { return }
                self.currentURL = u
            }
        }
        backObs = view.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self] in self?.canGoBack = wv.canGoBack }
        }
        forwardObs = view.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self] in self?.canGoForward = wv.canGoForward }
        }

        _webView = view
        return view
    }

    /// Pre-warms WebKit content process off the critical path.
    func prewarm() {
        _ = webView
    }

    // MARK: - URL Policy (Zero Safari Escape for HTTP/HTTPS)

    nonisolated static func shouldOpenInApp(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    nonisolated static func isAllowedPublicAgentURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), shouldOpenInApp(url),
              let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return nil
        }
        // Strip IPv6 brackets and trailing DNS root dot.
        let unbracketed = rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
            ? String(rawHost.dropFirst().dropLast())
            : rawHost
        let host = unbracketed.hasSuffix(".") ? String(unbracketed.dropLast()) : unbracketed
        guard !host.isEmpty else { return nil }

        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal") {
            return nil
        }
        if isPrivateOrReservedIPv4(host) || isPrivateOrReservedIPv6(host) {
            return nil
        }
        return url
    }

    private nonisolated static func isPrivateOrReservedIPv4(_ host: String) -> Bool {
        var addr = in_addr()
        // Use inet_aton so shorthand/octal/hex/decimal IPv4 literals (e.g. 127.1, 0x7f000001) are also caught.
        let parsed = inet_pton(AF_INET, host, &addr) == 1 || inet_aton(host, &addr) == 1
        guard parsed else { return false }
        let ip = UInt32(bigEndian: addr.s_addr)
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        if b0 == 0 || b0 == 10 || b0 == 127 { return true }
        if b0 == 100 && (64...127).contains(b1) { return true }   // Tailscale / CGNAT 100.64.0.0/10
        if b0 == 169 && b1 == 254 { return true }                  // Link-local
        if b0 == 172 && (16...31).contains(b1) { return true }     // RFC1918
        if b0 == 192 && b1 == 168 { return true }                  // RFC1918
        if b0 >= 224 { return true }                               // Multicast / reserved
        return false
    }

    private nonisolated static func isPrivateOrReservedIPv6(_ host: String) -> Bool {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, host, &addr) == 1 else { return false }
        let bytes: [UInt8] = withUnsafeBytes(of: &addr) { Array($0) }
        guard bytes.count == 16 else { return true }
        // :: or ::1
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) {
            return true
        }
        // fe80::/10 link-local, fec0::/10 deprecated site-local
        if bytes[0] == 0xFE && ((bytes[1] & 0xC0) == 0x80 || (bytes[1] & 0xC0) == 0xC0) { return true }
        // fc00::/7 unique local (ULA), ff00::/8 multicast
        if (bytes[0] & 0xFE) == 0xFC || bytes[0] == 0xFF { return true }
        // 64:ff9b::/96 NAT64 embedded IPv4
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B &&
            bytes[4..<12].allSatisfy({ $0 == 0 }) {
            let v4 = "\(bytes[12]).\(bytes[13]).\(bytes[14]).\(bytes[15])"
            return isPrivateOrReservedIPv4(v4)
        }
        // IPv4-mapped ::ffff:a.b.c.d
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = "\(bytes[12]).\(bytes[13]).\(bytes[14]).\(bytes[15])"
            return isPrivateOrReservedIPv4(v4)
        }
        return false
    }

    // MARK: - User Controls (Takeover Sheet & Link Tap Preview)

    func openUserPreview(url: URL) {
        guard Self.shouldOpenInApp(url) else {
            UIApplication.shared.open(url)
            return
        }
        previewURL = url
    }

    func goBack() {
        if webView.canGoBack { webView.goBack() }
    }

    func goForward() {
        if webView.canGoForward { webView.goForward() }
    }

    func reloadOrStop() {
        if isLoading {
            webView.stopLoading()
            isLoading = false
        } else {
            loadError = nil
            webView.reload()
        }
    }

    /// Completes the human-in-the-loop takeover session and resumes any blocked AI tool call.
    func completeUserHandoff() {
        isAgentTakeoverPresented = false
        takeoverReason = ""
        guard isAwaitingUserHandoff else { return }
        isAwaitingUserHandoff = false
        handoffTimeoutTask?.cancel()
        handoffTimeoutTask = nil
        if let pending = handoffContinuation {
            handoffContinuation = nil
            pending.resume()
        }
    }

    // MARK: - AI Agent Browser Tools

    struct PageSnapshot: Sendable {
        let url: String
        let title: String
        let text: String
        let links: [(text: String, url: String)]

        var formattedForModel: String {
            var lines: [String] = []
            if !title.isEmpty { lines.append("標題: \(title)") }
            if !url.isEmpty { lines.append("網址: \(url)") }
            if !text.isEmpty {
                lines.append("")
                lines.append(text)
            }
            if !links.isEmpty {
                lines.append("")
                lines.append("頁面主要連結:")
                for item in links.prefix(12) {
                    lines.append("- [\(item.text)](\(item.url))")
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    func agentOpen(url raw: String, maxChars: Int = 7500, ownerSessionID: UUID? = nil) async -> String {
        guard let url = Self.isAllowedPublicAgentURL(raw) else {
            return "拒絕存取：內置瀏覽器僅允許開啟公網 http/https 網址，禁止存取本機或內網位址。"
        }
        await browserOpLimiter.acquire()
        defer { Task { await browserOpLimiter.release() } }
        guard !Task.isCancelled else { return "已取消開啟網頁。" }
        browserLeaseOwner = ownerSessionID
        isAgentBrowsing = true
        agentBannerTitle = url.host ?? url.absoluteString
        currentURL = url
        loadError = nil

        let wv = webView
        let cancelFlag = JSCancelFlag()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if cancelFlag.isCancelled {
                    cont.resume()
                    return
                }
                loadTimeoutTask?.cancel()
                loadContinuation?.resume()
                loadToken &+= 1
                let activeToken = loadToken
                loadContinuation = cont
                activeNavigation = wv.load(URLRequest(url: url, timeoutInterval: 18))
                loadTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(12))
                    guard let self, !Task.isCancelled, self.loadToken == activeToken,
                          let pending = self.loadContinuation else { return }
                    self.loadContinuation = nil
                    self.activeNavigation = nil
                    pending.resume()
                }
            }
        } onCancel: {
            cancelFlag.cancel()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.loadTimeoutTask?.cancel()
                self.loadTimeoutTask = nil
                self.activeNavigation = nil
                self._webView?.stopLoading()
                if let pending = self.loadContinuation {
                    self.loadContinuation = nil
                    pending.resume()
                }
            }
        }
        guard !Task.isCancelled else { return "已取消開啟網頁。" }
        try? await Task.sleep(for: .milliseconds(550))
        let snap = await readCurrentPage(maxChars: maxChars)
        agentBannerTitle = snap.title.isEmpty ? (url.host ?? url.absoluteString) : snap.title
        return snap.formattedForModel
    }

    func agentRead(maxChars: Int = 7500) async -> String {
        let snap = await readCurrentPage(maxChars: maxChars)
        return snap.formattedForModel
    }

    func agentClick(selector: String?, text: String?) async -> String {
        let selLiteral = Self.jsString(selector ?? "")
        let txtLiteral = Self.jsString((text ?? "").lowercased())
        let js = """
        (function() {
          var target = null;
          var sel = \(selLiteral);
          var txt = \(txtLiteral);
          if (sel) { try { target = document.querySelector(sel); } catch (_) {} }
          if (!target && txt) {
            var els = document.querySelectorAll('a, button, [role="button"], input[type="submit"]');
            for (var i = 0; i < els.length; i++) {
              var s = (els[i].innerText || els[i].value || els[i].getAttribute('aria-label') || '').trim().toLowerCase();
              if (s.indexOf(txt) >= 0) { target = els[i]; break; }
            }
          }
          if (!target) return 'NOT_FOUND';
          target.scrollIntoView({block: 'center'});
          target.click();
          return 'CLICKED';
        })();
        """
        let clickResult = await evalAgentJS(js)
        if clickResult == "NOT_FOUND" || clickResult == nil {
            let desc = [selector, text].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " / ")
            return "未找到相符的互動元素（\(desc.isEmpty ? "無條件" : desc)），請先調用 browser_read 確認頁面按鈕或連結文字。"
        }
        try? await Task.sleep(for: .milliseconds(550))
        let snap = await readCurrentPage(maxChars: 6000)
        return snap.formattedForModel
    }

    func agentType(selector: String?, label: String?, text: String, submit: Bool = false) async -> String {
        let selLiteral = Self.jsString(selector ?? "")
        let lblLiteral = Self.jsString((label ?? "").lowercased())
        let valLiteral = Self.jsString(text)
        let js = """
        (function() {
          var el = null;
          var sel = \(selLiteral);
          var lbl = \(lblLiteral);
          var val = \(valLiteral);
          if (sel) { try { el = document.querySelector(sel); } catch (_) {} }
          if (!el && lbl) {
            var inputs = document.querySelectorAll('input, textarea, [contenteditable="true"]');
            for (var i = 0; i < inputs.length; i++) {
              var candidate = inputs[i];
              var ph = (candidate.getAttribute('placeholder') || '').toLowerCase();
              var aria = (candidate.getAttribute('aria-label') || '').toLowerCase();
              var name = (candidate.getAttribute('name') || '').toLowerCase();
              var id = candidate.id || '';
              var labelEl = null;
              if (id) {
                try {
                  var safeId = (window.CSS && typeof CSS.escape === 'function') ? CSS.escape(id) : id.replace(/["\\]/g, '\\$&');
                  labelEl = document.querySelector('label[for="' + safeId + '"]');
                } catch (_) {}
              }
              var labelTxt = labelEl ? (labelEl.innerText || '').toLowerCase() : '';
              if (ph.indexOf(lbl) >= 0 || aria.indexOf(lbl) >= 0 || name.indexOf(lbl) >= 0 || labelTxt.indexOf(lbl) >= 0) {
                el = candidate;
                break;
              }
            }
          }
          if (!el) return JSON.stringify({ok: false, reason: 'not_found'});
          var t = (el.getAttribute('type') || '').toLowerCase();
          var ac = (el.getAttribute('autocomplete') || '').toLowerCase();
          if (t === 'password' || ac.indexOf('one-time-code') >= 0 || ac.indexOf('cc-') >= 0) {
            return JSON.stringify({ok: false, reason: 'sensitive'});
          }
          el.focus();
          if (el.isContentEditable) {
            el.innerText = val;
          } else {
            var proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
            var desc = Object.getOwnPropertyDescriptor(proto, 'value');
            if (desc && desc.set) { desc.set.call(el, val); } else { el.value = val; }
          }
          el.dispatchEvent(new Event('input', {bubbles: true}));
          el.dispatchEvent(new Event('change', {bubbles: true}));
          if (\(submit ? "true" : "false")) {
            if (el.form && typeof el.form.requestSubmit === 'function') {
              try { el.form.requestSubmit(); } catch (_) {}
            } else if (el.form && typeof el.form.submit === 'function') {
              try { el.form.submit(); } catch (_) {}
            } else {
              el.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true}));
            }
          }
          return JSON.stringify({ok: true});
        })();
        """
        guard let raw = await evalAgentJS(js),
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "在目前網頁執行輸入腳本失敗，請先調用 browser_read 確認頁面狀態。"
        }
        if (obj["ok"] as? Bool) == false {
            if (obj["reason"] as? String) == "sensitive" {
                return "偵測到密碼或敏感輸入框，已拒絕自動填寫。請調用 browser_request_user 讓用戶在內置協助面板中親自輸入。"
            }
            return "未在目前網頁找到相符的輸入框，請先調用 browser_read 查看頁面內容或改用其他選擇器。"
        }
        try? await Task.sleep(for: .milliseconds(submit ? 900 : 450))
        let snap = await readCurrentPage(maxChars: 6000)
        return snap.formattedForModel
    }

    func agentScroll(pixels: Int) async -> String {
        let clamped = max(-3000, min(3000, pixels))
        _ = await evalAgentJS("window.scrollBy(0, \(clamped)); 'ok';")
        try? await Task.sleep(for: .milliseconds(250))
        let snap = await readCurrentPage(maxChars: 6000)
        return snap.formattedForModel
    }

    func agentBack() async -> String {
        if webView.canGoBack {
            webView.goBack()
            try? await Task.sleep(for: .milliseconds(550))
        }
        let snap = await readCurrentPage(maxChars: 6000)
        return snap.formattedForModel
    }

    /// Presents the in-app takeover sheet and suspends until the user completes
    /// login/verification and taps "完成並交回 AI" (or dismisses the sheet).
    func agentRequestUser(reason: String, ownerSessionID: UUID? = nil) async -> String {
        await browserOpLimiter.acquire()
        defer { Task { await browserOpLimiter.release() } }
        guard !Task.isCancelled else { return "已取消瀏覽器協助請求。" }
        browserLeaseOwner = ownerSessionID
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        isAgentBrowsing = true
        isAwaitingUserHandoff = true
        didHandoffTimeOut = false
        takeoverReason = trimmed.isEmpty ? "請完成網頁登入或驗證，完成後點右上角交回 AI" : trimmed
        isAgentTakeoverPresented = true

        let cancelFlag = JSCancelFlag()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if cancelFlag.isCancelled {
                    self.completeUserHandoff()
                    cont.resume()
                    return
                }
                handoffTimeoutTask?.cancel()
                handoffContinuation?.resume()
                handoffToken &+= 1
                let activeToken = handoffToken
                handoffContinuation = cont
                handoffTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(300))
                    guard let self, !Task.isCancelled, self.handoffToken == activeToken else { return }
                    self.didHandoffTimeOut = true
                    self.completeUserHandoff()
                }
            }
        } onCancel: {
            cancelFlag.cancel()
            Task { @MainActor [weak self] in
                self?.completeUserHandoff()
            }
        }

        if Task.isCancelled {
            return "已取消等待用戶接管瀏覽器。"
        }
        let timedOut = didHandoffTimeOut
        didHandoffTimeOut = false
        if timedOut {
            return "等待用戶接管瀏覽器逾時（5 分鐘），請詢問用戶是否已完成操作。"
        }
        try? await Task.sleep(for: .milliseconds(350))
        let snap = await readCurrentPage(maxChars: 7500)
        return "用戶已完成協助操作。\n" + snap.formattedForModel
    }

    func finishAgentSession(for ownerSessionID: UUID? = nil) {
        if let ownerSessionID, let lease = browserLeaseOwner, lease != ownerSessionID {
            return
        }
        browserLeaseOwner = nil
        isAgentBrowsing = false
        loadTimeoutTask?.cancel()
        loadTimeoutTask = nil
        activeNavigation = nil
        if let pending = loadContinuation {
            loadContinuation = nil
            pending.resume()
        }
        completeUserHandoff()
    }

    func readCurrentPage(maxChars: Int) async -> PageSnapshot {
        let clamped = max(500, min(20_000, maxChars))
        let js = """
        (function() {
          var title = document.title || '';
          var url = window.location.href || '';
          var text = (document.body && document.body.innerText ? document.body.innerText : '')
            .replace(/\\n{3,}/g, '\\n\\n').trim().slice(0, \(clamped));
          var links = [];
          var anchors = document.querySelectorAll('a[href]');
          for (var i = 0; i < anchors.length && links.length < 20; i++) {
            var href = anchors[i].href;
            var label = (anchors[i].innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 80);
            if (href && (href.startsWith('http://') || href.startsWith('https://')) && label) {
              links.push({text: label, url: href});
            }
          }
          return JSON.stringify({url: url, title: title, text: text, links: links});
        })();
        """
        guard let raw = await evalAgentJS(js),
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return PageSnapshot(url: currentURL?.absoluteString ?? "", title: pageTitle, text: "", links: [])
        }
        let url = dict["url"] as? String ?? (currentURL?.absoluteString ?? "")
        let title = dict["title"] as? String ?? pageTitle
        let text = dict["text"] as? String ?? ""
        var parsedLinks: [(String, String)] = []
        if let arr = dict["links"] as? [[String: Any]] {
            for item in arr {
                if let t = item["text"] as? String, let u = item["url"] as? String {
                    parsedLinks.append((t, u))
                }
            }
        }
        return PageSnapshot(url: url, title: title, text: text, links: parsedLinks)
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        let abs = url.absoluteString.lowercased()
        let isMainFrame = (navigationAction.targetFrame?.isMainFrame != false)

        // Allow benign in-page frames without launching external apps.
        if abs == "about:blank" || abs == "about:srcdoc" ||
            (!isMainFrame && (scheme == "about" || scheme == "blob" || scheme == "data")) {
            decisionHandler(.allow)
            return
        }

        if Self.shouldOpenInApp(url) {
            // Enforce public-host SSRF policy on every main-frame redirect during headless agent browsing.
            if isMainFrame && isAgentBrowsing && !isAgentTakeoverPresented &&
                Self.isAllowedPublicAgentURL(url.absoluteString) == nil {
                loadError = "已攔截重導向至非公網位址：\(url.host ?? url.absoluteString)"
                decisionHandler(.cancel)
                return
            }
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        } else if isMainFrame && !isAgentBrowsing {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        guard isAgentTakeoverPresented, let presenter = Self.topViewController() else {
            completionHandler()
            return
        }
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        presenter.present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        guard isAgentTakeoverPresented, let presenter = Self.topViewController() else {
            // Never silently auto-confirm destructive web dialogs in headless mode.
            completionHandler(false)
            return
        }
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "確定", style: .default) { _ in completionHandler(true) })
        presenter.present(alert, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return nil
        }
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url, Self.shouldOpenInApp(url) {
            if !isAgentBrowsing || isAgentTakeoverPresented || Self.isAllowedPublicAgentURL(url.absoluteString) != nil {
                webView.load(navigationAction.request)
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation == nil || activeNavigation == nil || navigation == activeNavigation else { return }
        activeNavigation = nil
        loadError = nil
        isLoading = false
        progress = 1.0
        loadTimeoutTask?.cancel()
        loadTimeoutTask = nil
        if let cont = loadContinuation {
            loadContinuation = nil
            cont.resume()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let isCancelled = (error as NSError).code == NSURLErrorCancelled
        if isCancelled && activeNavigation != nil && navigation != activeNavigation {
            return
        }
        if !isCancelled {
            loadError = error.localizedDescription
        }
        activeNavigation = nil
        isLoading = false
        loadTimeoutTask?.cancel()
        loadTimeoutTask = nil
        if let cont = loadContinuation {
            loadContinuation = nil
            cont.resume()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let isCancelled = (error as NSError).code == NSURLErrorCancelled
        if isCancelled && activeNavigation != nil && navigation != activeNavigation {
            return
        }
        if !isCancelled {
            loadError = error.localizedDescription
        }
        activeNavigation = nil
        isLoading = false
        loadTimeoutTask?.cancel()
        loadTimeoutTask = nil
        if let cont = loadContinuation {
            loadContinuation = nil
            cont.resume()
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    private func evalAgentJS(_ script: String) async -> String? {
        let wv = webView
        return await withCheckedContinuation { continuation in
            wv.evaluateJavaScript(script, in: nil, in: Self.agentWorld) { result in
                switch result {
                case .success(let value):
                    continuation.resume(returning: value as? String)
                case .failure:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func jsString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let json = String(data: data, encoding: .utf8),
              json.count >= 2 else { return "\"\"" }
        return String(json.dropFirst().dropLast())
    }
}
