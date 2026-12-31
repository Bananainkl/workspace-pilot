import SwiftUI
import UIKit
import WebKit

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

/// Hosts a live `WKWebView` cleanly inside SwiftUI and wakes WebKit's compositor
/// when attaching a pre-loaded offscreen `WKWebView` into a modal sheet.
final class WKWebViewHostView: UIView {
    private weak var hostedWebView: WKWebView?

    func attach(_ webView: WKWebView) {
        if hostedWebView === webView && webView.superview === self {
            syncFrame()
            return
        }
        hostedWebView = webView
        if webView.superview !== self {
            webView.removeFromSuperview()
            addSubview(webView)
        }
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        syncFrame()
    }

    private func syncFrame() {
        guard let wv = hostedWebView else { return }
        let target = (bounds.width > 1 && bounds.height > 1) ? bounds : CGRect(x: 0, y: 0, width: 393, height: 720)
        if wv.frame != target {
            wv.frame = target
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncFrame()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, let wv = hostedWebView else { return }
        setNeedsLayout()
        layoutIfNeeded()
        syncFrame()
        wv.setNeedsLayout()
        wv.layoutIfNeeded()
        wv.setNeedsDisplay()
        wv.scrollView.setNeedsDisplay()
        wv.evaluateJavaScript("void(window.dispatchEvent(new Event('resize')));", completionHandler: nil)
    }
}

struct SharedWebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebViewHostView {
        let host = WKWebViewHostView(frame: CGRect(x: 0, y: 0, width: 393, height: 720))
        host.backgroundColor = UIColor.secondarySystemBackground
        host.attach(webView)
        return host
    }

    func updateUIView(_ uiView: WKWebViewHostView, context: Context) {
        uiView.attach(webView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WKWebViewHostView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 393, height: 640))
    }
}

/// Blocking Human-in-the-Loop Takeover Sheet presented ONLY when the AI needs the
/// user to inspect a webpage, log in, complete 2FA, or pass verification inside Workspace Pilot.
struct AgentBrowserTakeoverSheet: View {
    @Bindable var browser: InAppBrowserEngine

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var palette: WorkspacePilotPalette {
        WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast)
    }

    private var isVerifiedHTTPS: Bool {
        guard let u = browser.currentURL,
              u.scheme?.lowercased() == "https",
              let host = u.host, !host.isEmpty else {
            return false
        }
        return true
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !browser.takeoverReason.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "person.badge.key.fill")
                            .font(.subheadline)
                            .foregroundStyle(palette.accent)
                        Text(browser.takeoverReason)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(palette.kbPillBackground)
                }

                if browser.isLoading {
                    ProgressView(value: max(0.08, browser.progress))
                        .tint(palette.accent)
                        .progressViewStyle(.linear)
                }

                ZStack {
                    palette.background
                    SharedWebViewContainer(webView: browser.webView)

                    if let err = browser.loadError {
                        ContentUnavailableView {
                            Label("頁面載入失敗", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(err)
                        } actions: {
                            Button("重試") {
                                browser.reloadOrStop()
                            }
                            .workspacePilotGlassButtonStyle(prominent: true, tint: palette.accent)
                        }
                        .background(palette.background)
                    } else if browser.currentURL == nil {
                        ContentUnavailableView(
                            "AI 內置瀏覽器待命中",
                            systemImage: "safari",
                            description: Text("當 AI 瀏覽網頁或需要登入協助時，頁面將自動呈現於此。")
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.background)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        browser.completeUserHandoff()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("關閉協助面板")
                }

                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(browser.pageTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        if let host = browser.currentURL?.host, !host.isEmpty {
                            HStack(spacing: 3) {
                                if isVerifiedHTTPS {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                }
                                Text(host)
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: 168)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        WorkspacePilotHaptics.shared.success()
                        browser.completeUserHandoff()
                        dismiss()
                    } label: {
                        Text("交回 AI")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(palette.accentForeground)
                    .workspacePilotGlassButtonStyle(prominent: true, tint: palette.accent)
                    .accessibilityLabel("完成並交回 AI")
                    .accessibilityIdentifier("takeover_handoff_button")
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        browser.goBack()
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .disabled(!browser.canGoBack)

                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        browser.goForward()
                    } label: {
                        Image(systemName: "chevron.forward")
                    }
                    .disabled(!browser.canGoForward)

                    Spacer()

                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        browser.reloadOrStop()
                    } label: {
                        Image(systemName: browser.isLoading ? "xmark" : "arrow.clockwise")
                    }
                }
            }
        }
        .onDisappear {
            // Ensure swiping down the sheet also wakes the waiting AI turn without deadlock.
            browser.completeUserHandoff()
        }
    }
}

/// Minimal single-top-bar in-app reader presented ONLY when the user taps a URL
/// inside a chat reply (zero external Safari escape, zero stacked bottom bars).
struct LinkPreviewSheet: View {
    let url: URL
    let onAskAI: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var model = LinkPreviewModel()

    private var palette: WorkspacePilotPalette {
        WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.isLoading {
                    ProgressView(value: max(0.08, model.progress))
                        .tint(palette.accent)
                        .progressViewStyle(.linear)
                }
                ZStack {
                    palette.background
                    SharedWebViewContainer(webView: model.webView)
                    if let loadError = model.loadError, !model.isLoading {
                        ContentUnavailableView {
                            Label("網頁載入失敗", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(loadError)
                        } actions: {
                            HStack(spacing: 12) {
                                Button("重試") {
                                    model.load(url: model.currentURL ?? url)
                                }
                                .workspacePilotGlassButtonStyle(prominent: true, tint: palette.accent)
                                Button("在 Safari 開啟") {
                                    UIApplication.shared.open(model.currentURL ?? url)
                                }
                                .workspacePilotGlassButtonStyle(prominent: false)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(palette.background)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.background)
            .navigationTitle(model.title.isEmpty ? (url.host ?? "網頁預覽") : model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") {
                        WorkspacePilotHaptics.shared.tick()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            onAskAI(model.currentURL ?? url)
                            dismiss()
                        } label: {
                            Label("讓 AI 讀取並總結此網頁", systemImage: "sparkles")
                        }
                        Button {
                            UIPasteboard.general.string = (model.currentURL ?? url).absoluteString
                        } label: {
                            Label("複製連結", systemImage: "doc.on.doc")
                        }
                        Button {
                            UIApplication.shared.open(model.currentURL ?? url)
                        } label: {
                            Label("在 Safari 開啟", systemImage: "safari")
                        }
                        ShareLink(item: model.currentURL ?? url) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .onAppear {
                model.load(url: url)
            }
        }
    }
}

@MainActor
@Observable
private final class LinkPreviewModel: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private(set) var title: String = ""
    private(set) var currentURL: URL?
    private(set) var progress: Double = 0
    private(set) var isLoading: Bool = true
    private(set) var loadError: String?
    private var progressObs: NSKeyValueObservation?
    private var loadingObs: NSKeyValueObservation?
    private var titleObs: NSKeyValueObservation?
    private var urlObs: NSKeyValueObservation?

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 720), configuration: cfg)
        wv.isOpaque = true
        wv.backgroundColor = UIColor.secondarySystemBackground
        wv.underPageBackgroundColor = UIColor.systemBackground
        wv.scrollView.backgroundColor = UIColor.secondarySystemBackground
        wv.allowsBackForwardNavigationGestures = true
        self.webView = wv
        super.init()
        wv.navigationDelegate = self
        progressObs = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            Task { @MainActor [weak self] in
                self?.progress = view.estimatedProgress
                self?.isLoading = view.isLoading
            }
        }
        loadingObs = wv.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            Task { @MainActor [weak self] in
                self?.isLoading = view.isLoading
            }
        }
        titleObs = wv.observe(\.title, options: [.new]) { [weak self] view, _ in
            Task { @MainActor [weak self] in
                if let t = view.title, !t.isEmpty { self?.title = t }
            }
        }
        urlObs = wv.observe(\.url, options: [.new]) { [weak self] view, _ in
            Task { @MainActor [weak self] in
                self?.currentURL = view.url
            }
        }
    }

    func load(url: URL) {
        currentURL = url
        loadError = nil
        isLoading = true
        webView.load(URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 20))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        loadError = nil
        progress = 1.0
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        let nsError = error as NSError
        if nsError.code != NSURLErrorCancelled {
            loadError = error.localizedDescription
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        let nsError = error as NSError
        if nsError.code != NSURLErrorCancelled {
            loadError = error.localizedDescription
        }
    }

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
        if abs == "about:blank" || abs == "about:srcdoc" ||
            (navigationAction.targetFrame?.isMainFrame == false && (scheme == "about" || scheme == "blob" || scheme == "data")) {
            decisionHandler(.allow)
            return
        }
        if InAppBrowserEngine.shouldOpenInApp(url) {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        } else if navigationAction.targetFrame?.isMainFrame != false {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.cancel)
        }
    }
}
