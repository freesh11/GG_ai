import SwiftUI
import WebKit

/// In-app browser for character sites. Any PNG or JSON you download is imported as a character right away.
struct CharacterBrowserView: View {
    @Environment(DataStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var onOpenChat: (UUID) -> Void
    /// Off when it's the Discover tab rather than a full-screen sheet.
    var showDone = true

    @StateObject private var browser = BrowserModel()

    /// The one source: JannyAI's character search (public Janitor AI bots, with a download button).
    static let home = "https://jannyai.com/characters/search"

    var body: some View {
        NavigationStack {
            WebView(model: browser)
                // As a tab, stop above the floating bar so the page bottom and the banner stay visible.
                .ignoresSafeArea(edges: showDone ? .bottom : [])
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !showDone { Color.clear.frame(height: PillTabBar.room).allowsHitTesting(false) }
                }
                .overlay(alignment: .top) {
                    if browser.loading { ProgressView(value: browser.progress).tint(Theme.scarlet) }
                }
                .overlay(alignment: .bottom) { banner }
                .navigationTitle(browser.title)
                .navigationBarTitleDisplayMode(.inline)
                .pageBackground()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { if showDone { Button("Done") { dismiss() } } }
                    // As a tab the floating bar owns the bottom, so the browser buttons go up top.
                    ToolbarItemGroup(placement: showDone ? .bottomBar : .topBarLeading) {
                        Button { browser.web.goBack() } label: { Image(systemName: "chevron.left") }
                            .disabled(!browser.canGoBack)
                            .accessibilityLabel("Back")
                        Button { browser.web.goForward() } label: { Image(systemName: "chevron.right") }
                            .disabled(!browser.canGoForward)
                            .accessibilityLabel("Forward")
                        if showDone { Spacer() }
                    }
                    ToolbarItemGroup(placement: showDone ? .bottomBar : .topBarTrailing) {
                        Button { browser.open(CharacterBrowserView.home) } label: { Image(systemName: "house") }
                            .accessibilityLabel("Home")
                        if showDone { Spacer() }
                        Button { browser.web.reload() } label: { Image(systemName: "arrow.clockwise") }
                            .accessibilityLabel("Reload")
                    }
                }
        }
        .onAppear {
            // Each finished download is imported here.
            browser.onDownloaded = { url in
                do {
                    let id = store.addImported(try CardImporter.importFile(at: url))
                    browser.notice = .imported(id, store.character(id)?.name ?? "Character")
                } catch {
                    browser.notice = .failed(error.localizedDescription)
                }
                try? FileManager.default.removeItem(at: url)
            }
            if browser.web.url == nil { browser.open(CharacterBrowserView.home) }
        }
    }

    @ViewBuilder private var banner: some View {
        if let notice = browser.notice {
            HStack(spacing: 10) {
                switch notice {
                case .imported(let id, let name):
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.scarlet)
                    Text("Imported \(name)").font(.subheadline.weight(.semibold)).lineLimit(2)
                    Spacer()
                    Button("Chat") { browser.notice = nil; if showDone { dismiss() }; onOpenChat(id) }
                        .buttonStyle(PillButton()).fixedSize()
                case .failed(let message):
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.scarlet)
                    Text(message).font(.footnote)
                    Spacer()
                }
                Button { browser.notice = nil } label: {
                    Image(systemName: "xmark").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Dismiss")
            }
            .padding(.leading, 16)
            .padding(.vertical, 8)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding()
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

@MainActor
final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    enum Notice { case imported(UUID, String), failed(String) }

    let web: WKWebView
    @Published var title = "Browse characters"
    @Published var loading = false
    @Published var progress = 0.0
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var notice: Notice? = nil
    var onDownloaded: (URL) -> Void = { _ in }

    private var observers: [NSKeyValueObservation] = []

    /// Ad and popup networks, blocked before they load, plus common ad slots hidden.
    static let adRules = #"""
    [{"trigger": {"url-filter": "^https?://([^/]*\\.)?doubleclick\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?googlesyndication\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?googleadservices\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?adservice\\.google\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?googletagservices\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?amazon-adsystem\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?adnxs\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?taboola\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?outbrain\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?popads\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?popcash\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?propellerads\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?propellerclick\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?exoclick\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?exosrv\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?juicyads\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?trafficjunky\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?trafficjunky\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?adsterra\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?a-ads\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?hilltopads\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?monetag\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?ezoic\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?ezojs\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?pubmatic\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?rubiconproject\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?openx\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?criteo\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?criteo\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?media\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?mgid\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?revcontent\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?adform\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?yieldmo\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?33across\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?sharethrough\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?onclickads\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?clickadu\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?adcash\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?popunder\\.net[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?realsrv\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?tsyndicate\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?magsrv\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?adskeeper\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?ad-maven\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?admaven\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?highperformanceformat\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?profitablegatecpm\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?effectivegatecpm\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?galaksion\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?richads\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?pushground\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?zeydoo\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?bidvertiser\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": "^https?://([^/]*\\.)?infolinks\\.com[/:]"}, "action": {"type": "block"}}, {"trigger": {"url-filter": ".*"}, "action": {"type": "css-display-none", "selector": "ins.adsbygoogle, .adsbygoogle, [id^='google_ads'], [id^='div-gpt-ad'], [class*='advert'], [id*='advert'], [class*='ad-slot'], [id*='ad-slot'], [class*='ad-banner'], [class*='adBanner'], iframe[src*='doubleclick'], iframe[id*='google_ads']"}}]
    """#

    /// Phone-width page, no sideways scrolling, no ad leftovers, and no pop-up windows from page scripts.
    static let fitAndClean = """
    (function () {
      var m = document.querySelector('meta[name=viewport]');
      if (!m) { m = document.createElement('meta'); m.name = 'viewport'; (document.head || document.documentElement).appendChild(m); }
      m.content = 'width=device-width, initial-scale=1, viewport-fit=cover';
      var s = document.createElement('style');
      s.textContent = 'html,body{max-width:100%!important;overflow-x:hidden!important}' +
        'img,video,iframe,table,pre{max-width:100%!important}img{height:auto}';
      (document.head || document.documentElement).appendChild(s);
      window.open = function () { return null; };
      // Ad iframes injected from other sites (captcha frames stay).
      var sweep = function () {
        document.querySelectorAll('iframe').forEach(function (f) {
          try {
            var h = new URL(f.src || 'about:blank', location.href).hostname;
            if (h && !h.endsWith('jannyai.com') && h.indexOf('cloudflare') < 0) f.remove();
          } catch (e) {}
        });
      };
      sweep();
      new MutationObserver(sweep).observe(document.documentElement, { childList: true, subtree: true });
    })();
    """

    /// Pages stay on JannyAI; card files and Cloudflare's check may come from elsewhere.
    static func allowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if ["about", "blob", "data"].contains(scheme) { return true }
        let host = url.host?.lowercased() ?? ""
        if host == "jannyai.com" || host.hasSuffix(".jannyai.com") || host.hasSuffix("cloudflare.com") { return true }
        return ["png", "json", "webp"].contains(url.pathExtension.lowercased())
    }

    private var rulesReady = false
    private var pending: URL?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // stays signed in between visits
        config.userContentController.addUserScript(
            WKUserScript(source: BrowserModel.fitAndClean, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: config)
        web.allowsBackForwardNavigationGestures = true
        // Mobile Safari's name, so sites send their phone layout instead of the desktop one.
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        web.isOpaque = false
        web.backgroundColor = UIColor(Theme.ground)
        web.scrollView.backgroundColor = UIColor(Theme.ground)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "ember-adblock-1", encodedContentRuleList: BrowserModel.adRules) { [weak self] list, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let list { self.web.configuration.userContentController.add(list) }
                self.rulesReady = true
                if let url = self.pending { self.pending = nil; self.web.load(URLRequest(url: url)) }
            }
        }
        observers = [
            web.observe(\.title) { [weak self] w, _ in MainActor.assumeIsolated { self?.title = w.title?.isEmpty == false ? w.title! : "Browse characters" } },
            web.observe(\.isLoading) { [weak self] w, _ in MainActor.assumeIsolated { self?.loading = w.isLoading } },
            web.observe(\.estimatedProgress) { [weak self] w, _ in MainActor.assumeIsolated { self?.progress = w.estimatedProgress } },
            web.observe(\.canGoBack) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoBack = w.canGoBack } },
            web.observe(\.canGoForward) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoForward = w.canGoForward } },
        ]
    }

    func open(_ string: String) {
        guard let url = URL(string: string) else { return }
        if rulesReady { web.load(URLRequest(url: url)) } else { pending = url } // the blocker is ready in a moment
    }

    /// Pop-up windows: a JannyAI link that wants a new tab opens here instead; anything else is dropped.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, BrowserModel.allowed(url) { webView.load(action.request) }
        return nil
    }

    // MARK: Turning card links into downloads

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // "Download" buttons (including ones that build the file in the page) become downloads.
        if action.shouldPerformDownload { decisionHandler(.download); return }
        // Ad redirects ("click anywhere" popunders) try to take the whole page somewhere else.
        if action.targetFrame?.isMainFrame ?? true, let url = action.request.url, !BrowserModel.allowed(url) {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let http = response.response as? HTTPURLResponse
        let attachment = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().contains("attachment") == true
        let ext = response.response.url?.pathExtension.lowercased() ?? ""
        // A direct link to a .json card would otherwise just show as text.
        let card = response.isForMainFrame && ext == "json"
        decisionHandler(attachment || card || !response.canShowMIMEType ? .download : .allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    // MARK: Downloads

    private var destinations: [ObjectIdentifier: URL] = [:]

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(suggestedFilename.isEmpty ? "card" : suggestedFilename)
        destinations[ObjectIdentifier(download)] = url
        completionHandler(url)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = destinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation { onDownloaded(url) }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        destinations.removeValue(forKey: ObjectIdentifier(download))
        withAnimation { notice = .failed("Download failed: \(error.localizedDescription)") }
    }
}

private struct WebView: UIViewRepresentable {
    let model: BrowserModel
    func makeUIView(context: Context) -> WKWebView { model.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
