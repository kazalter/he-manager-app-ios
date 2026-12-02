import SwiftUI
import WebKit

extension LoginSession {
    var webBase: URL {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        if parts?.port == 8010 { parts?.port = 8011 }
        return parts?.url ?? base
    }
}

struct WebTool: View {
    let title: String
    let route: String
    @EnvironmentObject private var shelf: Shelf
    @State private var problem: String?
    @State private var retry = 0
    @State private var loading = true

    var body: some View {
        Group {
            if let session = shelf.api.identity, let url = destination(session) {
                ZStack {
                    ToolBrowser(url: url, session: session, store: shelf.webStore, problem: $problem, loading: $loading).id(retry)
                    if let problem {
                        RetryView(message: problem) { self.problem = nil; loading = true; retry += 1 }
                            .frame(maxHeight: .infinity).background(Color(.systemBackground))
                    } else if loading { ProgressView().padding(12).background(.regularMaterial, in: Capsule()) }
                }
            } else { ContentUnavailableView("服务地址无效", systemImage: "network.slash") }
        }.navigationTitle(title).navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
    }
    private func destination(_ session: LoginSession) -> URL? {
        var parts = URLComponents(url: session.webBase, resolvingAgainstBaseURL: false)
        parts?.fragment = route
        return parts?.url
    }
}

private struct ToolBrowser: UIViewRepresentable {
    let url: URL
    let session: LoginSession
    let store: WKWebsiteDataStore
    @Binding var problem: String?
    @Binding var loading: Bool
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.allowsInlineMediaPlayback = true
        // Only the same API origin can reuse the native session. A separately hosted
        // web interface signs in through its own normal form in this account's store.
        if session.webBase == session.base, let origin = Self.origin(url),
           let json = try? JSONSerialization.data(withJSONObject: [origin, url.path, session.token]),
           let args = String(data: json, encoding: .utf8) {
            let script = """
            (([origin, path, token]) => {
                if (location.origin === origin && (location.pathname === path || location.pathname === path + '/')) {
                    localStorage.setItem('he_manager_token', token);
                }
            })(\(args))
            """
            config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let browser = WKWebView(frame: .zero, configuration: config)
        browser.navigationDelegate = context.coordinator
        browser.allowsBackForwardNavigationGestures = true
        browser.load(URLRequest(url: url))
        return browser
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func origin(_ url: URL) -> String? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = ""; parts.fragment = nil; parts.query = nil
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) { parts.port = nil }
        return parts.string
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: ToolBrowser
        init(_ parent: ToolBrowser) { self.parent = parent }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame?.isMainFrame != false, let link = action.request.url, ToolBrowser.origin(link) != ToolBrowser.origin(parent.url) {
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated, ["http","https"].contains(link.scheme ?? "") { UIApplication.shared.open(link) }
                return
            }
            if action.targetFrame == nil, let url = action.request.url {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: url))
                return
            }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse,
               http.statusCode >= 400 || http.mimeType == "application/json" {
                parent.problem = "无法打开服务器界面，请检查 Web 服务地址（HTTP \(http.statusCode)）。"
                decisionHandler(.cancel)
            } else { decisionHandler(.allow) }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { parent.problem = "页面已关闭，可以重新载入。" }
        func failed(_ error: Error) { if (error as NSError).code != NSURLErrorCancelled { parent.problem = error.localizedDescription } }
    }
}
