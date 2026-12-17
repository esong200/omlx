import SwiftUI
import WebKit

@MainActor
@Observable
final class LocalPage: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    enum Destination {
        case chat, dashboard, cluster

        func url(for config: AppConfig) -> URL? {
            let path = self == .chat ? "/admin/chat" : "/admin/dashboard"
            guard let base = AppConfig.httpURL(host: config.host, port: config.port, path: path)
            else { return nil }
            return self == .cluster
                ? base.appending(queryItems: [URLQueryItem(name: "tab", value: "cluster")])
                : base
        }
    }

    let view = WKWebView()
    private(set) var error: String?
    private var origin: URL?
    private var openSection: ((AppSection) -> Void)?

    override init() {
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
    }

    static func sameServer(_ url: URL, as origin: URL) -> Bool {
        url.scheme == origin.scheme && url.host == origin.host && url.port == origin.port
            && url.user == nil && url.password == nil
    }

    func load(_ destination: Destination, services: AppServices) async {
        guard let url = destination.url(for: services.config) else {
            error = OMLXClientError.invalidURL.description
            return
        }
        if origin == url, error == nil, view.url == url || view.isLoading { return }
        error = nil
        origin = url
        openSection = { [weak services] section in services?.requestedSection = section }
        do {
            if let cookie = try await services.client.adminCookie(for: url) {
                try Task.checkCancellation()
                await view.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
            }
            try Task.checkCancellation()
            view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        } catch {
            if !Task.isCancelled { self.error = error.omlxDescription }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let origin else { return .cancel }
        if action.shouldPerformDownload, url.scheme == "blob",
           Self.sameServer(action.sourceFrame.request.url ?? url, as: origin) {
            return .download
        }
        if Self.sameServer(url, as: origin) {
            if action.shouldPerformDownload { return .download }
            if url.path == "/admin/dashboard", origin.path == "/admin/chat" {
                openSection?(.status)
                return .cancel
            }
            if url.path == "/admin/chat", origin.path == "/admin/dashboard" {
                openSection?(.chat)
                return .cancel
            }
            if action.targetFrame == nil {
                webView.load(action.request)
                return .cancel
            }
            return .allow
        }
        if action.navigationType == .linkActivated, ["https", "http"].contains(url.scheme) {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction,
                 didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        guard let window = view.window else { return nil }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (suggestedFilename as NSString).lastPathComponent
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code != .cancelled { self.error = error.localizedDescription }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        guard let window = webView.window else { return }
        let alert = NSAlert()
        alert.messageText = message
        await alert.beginSheetModal(for: window)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let window = webView.window else { return false }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }
}

private struct PageView: NSViewRepresentable {
    let page: LocalPage
    func makeNSView(context: Context) -> WKWebView { page.view }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

struct LocalPageScreen: View {
    @Environment(AppServices.self) private var services
    let destination: LocalPage.Destination
    @State private var page: LocalPage?

    var body: some View {
        Group {
            switch services.serverState {
            case .running:
                if let page, let error = page.error {
                    ContentUnavailableView {
                        Label("Couldn’t load oMLX", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") { Task { await page.load(destination, services: services) } }
                    }
                } else if let page {
                    PageView(page: page).id(ObjectIdentifier(page))
                } else {
                    ProgressView()
                }
            case .starting:
                ProgressView("Starting oMLX…")
            default:
                ContentUnavailableView {
                    Label("Server unavailable", systemImage: "server.rack")
                } actions: {
                    Button("Show Server") { services.requestedSection = .server }
                }
            }
        }
        .task(id: services.serverState) {
            guard case .running = services.serverState else {
                page = nil
                return
            }
            let current = destination == .chat ? services.chatPage ?? LocalPage() : LocalPage()
            if destination == .chat { services.chatPage = current }
            page = current
            await current.load(destination, services: services)
        }
    }
}
