//
//  ArticleImportViewModel.swift
//  RunAndRead
//

import SwiftUI
import WebKit

/// Opens a link in a web view and watches the page until its article can be read.
///
/// A real web view, not a plain download: many sites (X among them) build the article
/// with JavaScript, and here the user can also close a cookie banner or sign in.
@MainActor
final class ArticleImportViewModel: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case ready(Article, wordCount: Int)
        case noText
        case failed(String)
    }

    @Published var linkText = ""
    @Published private(set) var phase: Phase = .idle

    let webView: WKWebView
    private var watcher: Task<Void, Never>?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
    }

    func open() {
        guard let url = ArticleLink.first(in: linkText) else {
            stop()
            phase = .failed("This does not look like a web link.")
            return
        }
        linkText = url.absoluteString
        phase = .loading
        webView.load(URLRequest(url: url))
        watch()
    }

    func paste(_ text: String) {
        linkText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        open()
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        webView.stopLoading()
    }

    /// Reads the article when the page stops growing, and again whenever it changes:
    /// after signing in, expanding the text or following a link.
    private func watch() {
        watcher?.cancel()
        watcher = Task { [weak self] in
            var previous = 0
            var extracted = 0
            var quietSeconds = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                let length = await self.pageLength()
                let isStable = abs(length - previous) * 100 <= length
                previous = length
                quietSeconds = isStable ? quietSeconds + 1 : 0

                if length > 0, isStable, abs(length - extracted) * 100 > length {
                    // A fallback result waits: the page may be half built, with the
                    // article still to come.
                    if await self.extract(acceptApproximate: quietSeconds >= 4) {
                        extracted = length
                    }
                }
                // A page that is still loading may stay blank for a while.
                if self.phase == .loading, quietSeconds >= 5, !self.webView.isLoading {
                    self.phase = .noText
                }
            }
        }
    }

    private func pageLength() async -> Int {
        let script = "document.body ? document.body.textContent.length : 0"
        return await evaluate(script) as? Int ?? 0
    }

    /// False when the page should be read once more a little later.
    private func extract(acceptApproximate: Bool) async -> Bool {
        guard let source = ArticleScript.source,
              let article = ArticleScript.decode(await evaluate(source)), !Task.isCancelled else {
            return true
        }
        if article.approximate && !acceptApproximate {
            return false
        }
        if !article.isEmpty {
            phase = .ready(article, wordCount: article.wordCount)
        } else if case .ready = phase {
            // The user moved on to a page without an article.
            phase = .loading
        }
        return true
    }

    /// Runs in a separate JavaScript world, out of reach of the scripts of the page.
    private func evaluate(_ script: String) async -> Any? {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                continuation.resume(returning: try? result.get())
            }
        }
    }

    private func fail(_ error: Error) {
        let code = (error as NSError).code
        // Replaced by another navigation, or a link this screen refused to follow.
        let isInterrupted = code == NSURLErrorCancelled || (error as NSError).domain == "WebKitErrorDomain"
        guard !isInterrupted else { return }
        watcher?.cancel()
        phase = .failed(error.localizedDescription)
    }
}

extension ArticleImportViewModel: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Pages try to open their own app ("twitter://"): stay on the web version.
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        return ["https", "http", "about", "blob", "data"].contains(scheme) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // A link on the page or the back gesture: the article found before is gone.
        phase = .loading
        watch()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        watcher?.cancel()
        phase = .failed("The page stopped responding. Try to open it again.")
    }

    /// Links that ask for a new window open in the same one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }
}
