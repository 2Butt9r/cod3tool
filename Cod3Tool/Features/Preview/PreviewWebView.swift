// PreviewWebView.swift
// Sandboxed WKWebView for Markdown/HTML previews (todo: Markdown 預覽 /
// HTML 預覽, rules.md §7):
//   - No native bridge: no WKScriptMessageHandler is ever registered, so
//     page JS cannot reach App data / Keychain / tokens.
//   - Non-persistent website data store (cookies/storage die with the tab).
//   - Relative resources (local CSS/JS/images next to the file) are served
//     from the computer side through the cod3tool-preview:// scheme handler
//     over SFTP, clamped inside the workspace jail.
//   - External http(s) resources are blocked by a WKContentRuleList plus a
//     navigation guard unless the user enabled 「預覽外部資源」 in Settings;
//     when enabled everything external is allowed, sandbox still applies.
//   - Load failures surface as a Chinese message (todo: 預覽錯誤).

import SwiftUI
import WebKit
import Cod3ToolSSH

struct PreviewWebView: UIViewRepresentable {
    /// Full HTML document to display.
    let html: String
    /// SFTP path of the previewed file; relative resources resolve against
    /// its directory.
    let filePath: String
    let sftp: SFTPClientProtocol
    let allowExternalResources: Bool
    /// Called with a Chinese message when the main frame fails to load.
    var onLoadError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onLoadError: onLoadError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Deliberately no userContentController script message handlers:
        // previewed JS gets no native bridge (rules.md §7).
        let schemeHandler = PreviewSchemeHandler(sftp: sftp)
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: PreviewSchemeHandler.scheme)
        context.coordinator.schemeHandler = schemeHandler

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        context.coordinator.webView = webView
        context.coordinator.allowExternalResources = allowExternalResources
        applyContentRules(to: webView, allowExternal: allowExternalResources) { [weak coordinator = context.coordinator] in
            coordinator?.load(html: html, filePath: filePath)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onLoadError = onLoadError
        if context.coordinator.allowExternalResources != allowExternalResources {
            context.coordinator.allowExternalResources = allowExternalResources
            context.coordinator.loadedHTML = nil // force reload under new rules
            applyContentRules(to: webView, allowExternal: allowExternalResources) { [weak coordinator = context.coordinator] in
                coordinator?.load(html: html, filePath: filePath)
            }
            return
        }
        context.coordinator.load(html: html, filePath: filePath)
    }

    /// Install (or clear) the content rule list blocking external http(s).
    private func applyContentRules(to webView: WKWebView, allowExternal: Bool, then: @escaping () -> Void) {
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        guard !allowExternal else { then(); return }
        let rules = """
        [{"trigger":{"url-filter":"^https?://.*"},
          "action":{"type":"block"}}]
        """
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "cod3tool-preview-block-external",
            encodedContentRuleList: rules
        ) { ruleList, _ in
            DispatchQueue.main.async {
                if let ruleList {
                    controller.add(ruleList)
                }
                then()
            }
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var onLoadError: (String) -> Void
        var allowExternalResources = false
        var loadedHTML: String?
        var schemeHandler: PreviewSchemeHandler?
        weak var webView: WKWebView?

        init(onLoadError: @escaping (String) -> Void) {
            self.onLoadError = onLoadError
        }

        func load(html: String, filePath: String) {
            guard loadedHTML != html, let webView else { return }
            loadedHTML = html
            // Base URL inside the scheme so relative src/href resolve to
            // cod3tool-preview://workspace/<dir>/... and the scheme handler
            // can map them back to SFTP paths.
            let dir = PreviewEngine.directory(of: filePath)
            let base = URL(string: "\(PreviewSchemeHandler.scheme)://workspace\(dir)/")
            webView.loadHTMLString(html, baseURL: base)
        }

        // Navigation guard: main-frame http(s) navigation is cancelled
        // unless external resources are enabled. Scheme/about/data loads
        // (our own document + relative resources) always pass.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url,
                  let scheme = url.scheme?.lowercased() else {
                decisionHandler(.allow)
                return
            }
            if (scheme == "http" || scheme == "https") && !allowExternalResources {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        private func report(_ error: Error) {
            let nsError = error as NSError
            // Cancelled loads (our own reload / blocked external) are not
            // user-facing failures.
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
            onLoadError("預覽載入失敗：\(error.localizedDescription)。請確認檔案內容與電腦端連線，再點重新整理。")
        }
    }
}

/// Serves cod3tool-preview://workspace/<sftp-path> from the computer side
/// over SFTP. Paths are normalized and clamped at the jail root, so a
/// previewed page cannot read above the workspace folder.
final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "cod3tool-preview"
    /// Refuse absurd resource sizes (a preview page pulling a 500 MB file).
    private static let maxResourceBytes: Int64 = 32 * 1024 * 1024

    private let sftp: SFTPClientProtocol

    init(sftp: SFTPClientProtocol) {
        self.sftp = sftp
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        // URL path is the SFTP path inside the jail.
        guard let path = PreviewEngine.resolveRelativePath(url.path, baseDirectory: "/") else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        Task {
            do {
                let attrs = try await sftp.stat(path)
                let size = Int64(attrs.size ?? 0)
                guard size <= Self.maxResourceBytes else {
                    throw URLError(.dataLengthExceedsMaximum)
                }
                let data = size == 0 ? Data() : try await sftp.read(path, offset: 0, length: Int(size))
                let response = URLResponse(
                    url: url,
                    mimeType: Self.mimeType(forPath: path),
                    expectedContentLength: data.count,
                    textEncodingName: Self.isText(path) ? "utf-8" : nil
                )
                await MainActor.run {
                    urlSchemeTask.didReceive(response)
                    urlSchemeTask.didReceive(data)
                    urlSchemeTask.didFinish()
                }
            } catch {
                await MainActor.run {
                    urlSchemeTask.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // In-flight SFTP reads are short; nothing to cancel explicitly.
    }

    private static func isText(_ path: String) -> Bool {
        ["html", "htm", "css", "js", "mjs", "json", "txt", "md", "svg", "xml"]
            .contains((path as NSString).pathExtension.lowercased())
    }

    private static func mimeType(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "js", "mjs": return "text/javascript"
        case "json": return "application/json"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "txt", "md": return "text/plain"
        default: return "application/octet-stream"
        }
    }
}
