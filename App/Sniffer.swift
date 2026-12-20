import Foundation
#if !os(tvOS)
import WebKit

/// Web-page sniffing for plugin play() results with parse:1 / jx:1.
/// Loads the page in an offscreen WKWebView, hooks fetch/XHR and
/// <video> elements, and intercepts media requests until a direct
/// .m3u8 / .mp4 URL appears (20s timeout).
@MainActor
final class Sniffer: NSObject {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<String, Error>?
    private var timer: Timer?

    static func sniff(pageURL: String, headers: [String: String]) async throws -> String {
        guard let url = URL(string: pageURL) else { throw PlayerError.emptyResponse }
        // Already a direct media URL.
        let lower = pageURL.lowercased()
        if lower.contains(".m3u8") || lower.contains(".mp4") {
            return pageURL
        }
        let sniffer = Sniffer()
        return try await sniffer.run(url: url, headers: headers)
    }

    private func run(url: URL, headers: [String: String]) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            continuation = cont
            let config = WKWebViewConfiguration()
            config.mediaTypesRequiringUserActionForPlayback = []
            #if os(iOS)
            config.allowsInlineMediaPlayback = true
            #endif
            let hook = """
            (function(){
              function report(u){ try{ if(u && (String(u).indexOf('.m3u8')>=0 || String(u).indexOf('.mp4')>=0)) window.webkit.messageHandlers.museSniff.postMessage(String(u)); }catch(e){} }
              var of = window.fetch;
              if (of) window.fetch = function(){ report(arguments[0] && arguments[0].url ? arguments[0].url : arguments[0]); return of.apply(this, arguments); };
              var oo = XMLHttpRequest.prototype.open;
              XMLHttpRequest.prototype.open = function(m,u){ report(u); return oo.apply(this, arguments); };
              setInterval(function(){
                document.querySelectorAll('video').forEach(function(v){ report(v.currentSrc); report(v.src); });
                document.querySelectorAll('source').forEach(function(s){ report(s.src); });
              }, 800);
            })();
            """
            config.userContentController.addUserScript(
                WKUserScript(source: hook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            )
            config.userContentController.add(self, name: "museSniff")
            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
            wv.navigationDelegate = self
            wv.customUserAgent = headers["User-Agent"]
                ?? "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
            webView = wv
            var request = URLRequest(url: url)
            for (key, value) in headers where key != "User-Agent" {
                request.setValue(value, forHTTPHeaderField: key)
            }
            wv.load(request)
            timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.finish(.failure(PlayerError.sniffTimeout)) }
            }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let cont = continuation else { return }
        continuation = nil
        timer?.invalidate()
        timer = nil
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "museSniff")
        webView = nil
        switch result {
        case .success(let url): cont.resume(returning: url)
        case .failure(let error): cont.resume(throwing: error)
        }
    }

    private func consider(_ candidate: String) {
        let lower = candidate.lowercased()
        guard lower.contains(".m3u8") || lower.contains(".mp4") else { return }
        var absolute = candidate
        if candidate.hasPrefix("//") { absolute = "https:" + candidate }
        finish(.success(absolute))
    }
}

extension Sniffer: WKScriptMessageHandler {
    nonisolated func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? String else { return }
        Task { @MainActor in self.consider(body) }
    }
}

extension Sniffer: WKNavigationDelegate {
    nonisolated func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url?.absoluteString {
            Task { @MainActor in self.consider(url) }
        }
        decisionHandler(.allow)
    }
}
#else
enum Sniffer {
    static func sniff(pageURL: String, headers: [String: String]) async throws -> String {
        // tvOS has no WKWebView; direct URLs still pass through.
        let lower = pageURL.lowercased()
        if lower.contains(".m3u8") || lower.contains(".mp4") { return pageURL }
        throw PlayerError.sniffUnsupportedOnTV
    }
}
#endif
