import SwiftUI
import WebKit

/// In-app browser for character sites. Any PNG or JSON you download is imported as a character right away.
struct CharacterBrowserView: View {
    @EnvironmentObject var store: DataStore
    @Environment(\.dismiss) private var dismiss
    var onOpenChat: (UUID) -> Void

    @StateObject private var browser = BrowserModel()

    static let sites: [(name: String, url: String)] = [
        ("Chub", "https://chub.ai/characters"),
        ("Character Tavern", "https://character-tavern.com/search/cards"),
        ("Janitor AI", "https://janitorai.com"),
        // Janitor AI only lets some bots be downloaded; JannyAI mirrors public Janitor bots with a download button.
        ("JannyAI (Janitor cards)", "https://jannyai.com"),
        ("CharaVault", "https://charavault.net"),
    ]

    var body: some View {
        NavigationStack {
            WebView(model: browser)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) {
                    if browser.loading { ProgressView(value: browser.progress).tint(Theme.scarlet) }
                }
                .overlay(alignment: .bottom) { banner }
                .navigationTitle(browser.title)
                .navigationBarTitleDisplayMode(.inline)
                .glassNavBar()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button { browser.web.goBack() } label: { Image(systemName: "chevron.left") }
                            .disabled(!browser.canGoBack)
                        Button { browser.web.goForward() } label: { Image(systemName: "chevron.right") }
                            .disabled(!browser.canGoForward)
                        Spacer()
                        Menu {
                            ForEach(CharacterBrowserView.sites, id: \.url) { site in
                                Button(site.name) { browser.open(site.url) }
                            }
                        } label: { Image(systemName: "globe") }
                        Spacer()
                        Button { browser.web.reload() } label: { Image(systemName: "arrow.clockwise") }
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
            if browser.web.url == nil { browser.open(CharacterBrowserView.sites[0].url) }
        }
    }

    @ViewBuilder private var banner: some View {
        if let notice = browser.notice {
            HStack(alignment: .top, spacing: 10) {
                switch notice {
                case .imported(let id, let name):
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.scarlet)
                    Text("Imported \(name)").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Chat") { dismiss(); onOpenChat(id) }.buttonStyle(.borderedProminent)
                case .failed(let message):
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.scarlet)
                    Text(message).font(.footnote)
                    Spacer()
                }
                Button { browser.notice = nil } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding()
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

@MainActor
final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKDownloadDelegate {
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

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // stays signed in to Chub between visits
        web = WKWebView(frame: .zero, configuration: config)
        web.allowsBackForwardNavigationGestures = true
        super.init()
        web.navigationDelegate = self
        observers = [
            web.observe(\.title) { [weak self] w, _ in MainActor.assumeIsolated { self?.title = w.title?.isEmpty == false ? w.title! : "Browse characters" } },
            web.observe(\.isLoading) { [weak self] w, _ in MainActor.assumeIsolated { self?.loading = w.isLoading } },
            web.observe(\.estimatedProgress) { [weak self] w, _ in MainActor.assumeIsolated { self?.progress = w.estimatedProgress } },
            web.observe(\.canGoBack) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoBack = w.canGoBack } },
            web.observe(\.canGoForward) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoForward = w.canGoForward } },
        ]
    }

    func open(_ string: String) {
        if let url = URL(string: string) { web.load(URLRequest(url: url)) }
    }

    // MARK: Turning card links into downloads

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // "Download" buttons (including ones that build the file in the page) become downloads.
        decisionHandler(action.shouldPerformDownload ? .download : .allow)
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
