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
    enum Presentation { case standard, bd2 }

    let title: String
    let route: String
    var presentation: Presentation = .standard
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var retry = 0
    @State private var loading = true
    @State private var fullscreen = false
    @State private var exitRequest = 0

    var body: some View {
        Group {
            if let session = shelf.api.identity, let url = destination(session) {
                ZStack {
                    ToolBrowser(url: url, session: session, store: shelf.webStore, presentation: presentation,
                                exitRequest: exitRequest, problem: $problem, loading: $loading, fullscreen: $fullscreen)
                        .id(retry)
                        .ignoresSafeArea(.container, edges: fullscreen ? .all : [])
                    if let problem {
                        RetryView(message: problem) {
                            self.problem = nil
                            fullscreen = false
                            loading = true
                            retry += 1
                        }
                            .frame(maxHeight: .infinity).background(Color(.systemBackground))
                    } else if loading {
                        ProgressView().padding(12).background(.regularMaterial, in: Capsule())
                            .allowsHitTesting(false)
                    }
                }
            } else { ContentUnavailableView("服务地址无效", systemImage: "network.slash") }
        }
        .background {
            if fullscreen {
                Color(red: 17 / 255, green: 23 / 255, blue: 32 / 255).ignoresSafeArea()
            }
            if presentation == .bd2 { CharacterNavigationGestures().allowsHitTesting(false) }
        }
        .overlay(alignment: .topLeading) {
            if fullscreen {
                Button { exitRequest += 1 } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.72), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(8)
                .accessibilityLabel("退出全屏")
                .accessibilityIdentifier("bd2-exit-fullscreen")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(presentation == .bd2)
        .toolbar(fullscreen ? .hidden : .automatic, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden(fullscreen)
        .toolbar {
            if presentation == .bd2 {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Label("返回", systemImage: "chevron.backward") }
                }
            }
        }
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
    let presentation: WebTool.Presentation
    let exitRequest: Int
    @Binding var problem: String?
    @Binding var loading: Bool
    @Binding var fullscreen: Bool
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.allowsInlineMediaPlayback = true
        if presentation == .bd2 {
            // Use the player's viewport fullscreen path so SwiftUI can resize the same WebView.
            config.preferences.isElementFullscreenEnabled = false
            config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: BD2Embedding.handler)
            config.userContentController.addUserScript(WKUserScript(source: BD2Embedding.script,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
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
        browser.allowsBackForwardNavigationGestures = presentation == .standard
        if presentation == .bd2 {
            browser.scrollView.bounces = false
            browser.scrollView.contentInsetAdjustmentBehavior = .never
            browser.scrollView.pinchGestureRecognizer?.isEnabled = false
        }
        browser.load(URLRequest(url: url))
        return browser
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        guard presentation == .bd2, context.coordinator.exitRequest != exitRequest else { return }
        context.coordinator.exitRequest = exitRequest
        view.evaluateJavaScript(BD2Embedding.exitFullscreen, in: nil, in: .defaultClient, completionHandler: nil)
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        guard coordinator.parent.presentation == .bd2 else { return }
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: BD2Embedding.handler,
                                                                             contentWorld: .defaultClient)
        view.configuration.userContentController.removeAllUserScripts()
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
    }
    static func origin(_ url: URL) -> String? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = ""; parts.fragment = nil; parts.query = nil
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) { parts.port = nil }
        return parts.string
    }
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let parent: ToolBrowser
        var exitRequest: Int

        init(_ parent: ToolBrowser) {
            self.parent = parent
            exitRequest = parent.exitRequest
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == BD2Embedding.handler, message.frameInfo.isMainFrame,
                  let url = message.frameInfo.request.url, ToolBrowser.origin(url) == ToolBrowser.origin(parent.url),
                  url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ==
                    parent.url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                  let fullscreen = message.body as? Bool else { return }
            parent.fullscreen = fullscreen
        }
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
                parent.fullscreen = false
                parent.problem = "无法打开服务器界面，请检查 Web 服务地址（HTTP \(http.statusCode)）。"
                decisionHandler(.cancel)
            } else { decisionHandler(.allow) }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            parent.fullscreen = false
            parent.problem = "页面已关闭，可以重新载入。"
        }
        func failed(_ error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            parent.fullscreen = false
            parent.problem = error.localizedDescription
        }
    }
}

private enum BD2Embedding {
    static let handler = "bd2Fullscreen"
    static let exitFullscreen = #"document.querySelector('.bd2-stage-full .bd2-camera-controls button[aria-label="退出全屏"]')?.click()"#

    static let script = #"""
    (() => {
        if (location.hash.split('?')[0] !== '#/bd2-spine') return;
        document.documentElement.classList.add('he-ios-bd2');
        const style = document.createElement('style');
        style.textContent = `
            /* Embed mode removes the site's chrome and normally disables shell scrolling. */
            .he-ios-bd2 #he-main-content { overflow-x: hidden; overflow-y: auto; }
            .he-ios-bd2 #he-main-content > div > .he-page-header { padding-block: 4px 8px; }
            .he-ios-bd2 #he-main-content > div > .he-page-header h1 { display: none; }
            .he-ios-bd2 #he-main-content section[aria-label="素材导入状态"]:not(:has(> :is(div, p))) { display: none; }
            .he-ios-bd2 #he-main-content > div > .he-page-header button,
            .he-ios-bd2 :is(.bd2-library-toggle, .bd2-character, .bd2-mode, .bd2-costume) { min-height: 44px; }
            .he-ios-bd2 :is(.bd2-search input, #bd2-download-path, .bd2-select select) { font-size: 16px; }
            .he-ios-bd2 .bd2-stage-full .bd2-camera-controls {
                top: max(8px, env(safe-area-inset-top));
                right: max(8px, env(safe-area-inset-right));
                max-width: calc(100% - 65px - env(safe-area-inset-left) - env(safe-area-inset-right));
                flex-wrap: wrap;
                justify-content: flex-end;
            }
            @media (max-width: 640px) {
                .he-ios-bd2 #he-main-content > div > .page-gutter { padding-inline: 12px; padding-bottom: 14px; }
                .he-ios-bd2 .bd2-stage-panel:not(.bd2-stage-full) .bd2-stage { height: clamp(260px, 51dvh, 500px); }
            }
            @media (orientation: landscape) and (max-height: 500px) {
                .he-ios-bd2 .bd2-stage-panel:not(.bd2-stage-full) .bd2-stage { height: clamp(200px, 72dvh, 360px); }
            }
        `;
        document.head.append(style);

        // The page moves the existing panel into its viewport fullscreen layout.
        // Watch only that panel's classes, never the animated canvas or its contents.
        let panel;
        let fullscreen = false;
        const observer = new MutationObserver(() => {
            const active = panel.classList.contains('bd2-stage-full');
            if (active === fullscreen) return;
            fullscreen = active;
            window.webkit.messageHandlers.bd2Fullscreen.postMessage(fullscreen);
        });
        document.addEventListener('click', (event) => {
            const control = event.target.closest?.('.bd2-camera-controls button');
            if (!['全屏', '退出全屏'].includes(control?.getAttribute('aria-label'))) return;
            const current = control.closest('.bd2-stage-panel');
            if (!current || panel === current) return;
            observer.disconnect();
            panel = current;
            observer.observe(panel, { attributes: true, attributeFilter: ['class'] });
        }, true);
        window.addEventListener('pagehide', () => observer.disconnect(), { once: true });
    })();
    """#
}
