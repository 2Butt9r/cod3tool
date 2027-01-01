// BrowserTabContent.swift
// Browser tab (Butter 2027-01-02): a WKWebView whose traffic is fetched
// by the paired computer, so localhost dev sites open from the phone.
// Pages load under cod3http:// / cod3https:// (mirroring the real scheme
// so relative resources resolve inside the handler); the scheme handler
// forwards each request through BrowserFetchService -> SSH exec
// `cod3fetch` -> the computer's HTTP client. Main-frame http(s)
// navigations (tapped absolute links) are rewritten into the scheme.
// Bottom bar: back / forward / reload + address/search field.
//
// Sandbox: no script message handlers (page JS gets no native bridge),
// non-persistent data store. Known v1 limits (DECISIONS section 27):
// absolute-URL subresources and WebSockets (dev HMR) bypass the handler.

import SwiftUI
import WebKit

@MainActor
final class BrowserTabModel: ObservableObject {
    @Published var addressText: String = ""
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var canGoBack = false
    @Published var canGoForward = false

    let service: BrowserFetchService
    private(set) var webView: WKWebView?
    private var schemeHandler: BrowserSchemeHandler?
    private var navigationDelegate: BrowserNavigationDelegate?

    init(service: BrowserFetchService) {
        self.service = service
    }

    func makeWebView() -> WKWebView {
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let handler = BrowserSchemeHandler(service: service) { [weak self] message in
            Task { @MainActor in self?.errorMessage = message }
        }
        configuration.setURLSchemeHandler(handler, forURLScheme: "cod3http")
        configuration.setURLSchemeHandler(handler, forURLScheme: "cod3https")
        schemeHandler = handler
        let view = WKWebView(frame: .zero, configuration: configuration)
        let delegate = BrowserNavigationDelegate(model: self)
        navigationDelegate = delegate
        view.navigationDelegate = delegate
        view.allowsBackForwardNavigationGestures = true
        webView = view
        return view
    }

    /// Load whatever is in the address field (URL or search query).
    func go() {
        guard let url = BrowserFetchService.normalizeAddress(addressText) else {
            errorMessage = "請輸入網址，例如 localhost:3000"
            return
        }
        errorMessage = nil
        addressText = url.absoluteString
        webView?.load(URLRequest(url: BrowserURLMapping.schemeURL(for: url)))
    }

    func syncNavigationState() {
        canGoBack = webView?.canGoBack ?? false
        canGoForward = webView?.canGoForward ?? false
        isLoading = webView?.isLoading ?? false
        if let url = webView?.url, let real = BrowserURLMapping.realURL(for: url) {
            addressText = real.absoluteString
        }
    }
}

/// Maps http(s) URLs to cod3http(s):// and back, preserving host/port/path.
enum BrowserURLMapping {
    static func schemeURL(for url: URL) -> URL {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        comps.scheme = "cod3" + scheme
        return comps.url ?? url
    }

    static func realURL(for url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "cod3http" || scheme == "cod3https",
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        comps.scheme = String(scheme.dropFirst(4))
        return comps.url
    }
}

struct BrowserTabContent: View {
    @ObservedObject var model: BrowserTabModel
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                BrowserWebView(model: model)
                if model.isLoading {
                    ProgressView()
                        .padding(6)
                        .background(.thinMaterial, in: Capsule())
                        .padding(.top, 8)
                }
                if let message = model.errorMessage {
                    Text(message)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .frame(maxWidth: .infinity)
                        .background(Color.orange.opacity(0.18))
                }
            }
            Divider()
            // 網址/搜尋欄在分頁底部（Butter 2027-01-02）。
            HStack(spacing: 6) {
                Button {
                    model.webView?.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!model.canGoBack)
                .accessibilityLabel("上一頁")
                Button {
                    model.webView?.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!model.canGoForward)
                .accessibilityLabel("下一頁")
                Button {
                    model.errorMessage = nil
                    model.webView?.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("重新整理")
                TextField("輸入網址，例如 localhost:3000", text: $model.addressText)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($addressFocused)
                    .submitLabel(.go)
                    .onSubmit {
                        addressFocused = false
                        model.go()
                    }
                    .accessibilityLabel("網址或搜尋")
                Button("前往") {
                    addressFocused = false
                    model.go()
                }
                .frame(minHeight: 44)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }
}

private struct BrowserWebView: UIViewRepresentable {
    let model: BrowserTabModel

    func makeUIView(context: Context) -> WKWebView {
        model.makeWebView()
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}

/// Forwards cod3http(s) requests to the paired computer via cod3fetch.
final class BrowserSchemeHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    private let service: BrowserFetchService
    private let onError: @Sendable (String) -> Void
    private let lock = NSLock()
    private var stopped: Set<ObjectIdentifier> = []

    init(service: BrowserFetchService, onError: @escaping @Sendable (String) -> Void) {
        self.service = service
        self.onError = onError
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let schemeURL = task.request.url,
              let realURL = BrowserURLMapping.realURL(for: schemeURL)
        else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        var headers: [String: String] = [:]
        for (key, value) in task.request.allHTTPHeaderFields ?? [:] {
            let lower = key.lowercased()
            // Hop-by-hop / agent-managed headers are not forwarded.
            if ["host", "connection", "content-length"].contains(lower) { continue }
            headers[key] = value
        }
        let request = BrowserFetchRequest(
            method: task.request.httpMethod ?? "GET",
            url: realURL.absoluteString,
            headers: headers,
            bodyBase64: task.request.httpBody?.base64EncodedString()
        )
        let isMainFrame = task.request.value(forHTTPHeaderField: "Accept")?.contains("text/html") ?? false
        Task { [service, onError] in
            do {
                let response = try await service.fetch(request)
                var responseHeaders: [String: String] = [:]
                for (key, value) in response.headers {
                    let lower = key.lowercased()
                    if ["content-encoding", "transfer-encoding", "content-length", "connection"].contains(lower) {
                        continue
                    }
                    if lower == "location",
                       let target = URL(string: value, relativeTo: realURL)?.absoluteURL {
                        responseHeaders[key] = BrowserURLMapping.schemeURL(for: target).absoluteString
                    } else {
                        responseHeaders[key] = value
                    }
                }
                responseHeaders["Content-Length"] = String(response.body.count)
                guard let httpResponse = HTTPURLResponse(
                    url: schemeURL,
                    statusCode: response.status,
                    httpVersion: "HTTP/1.1",
                    headerFields: responseHeaders
                ) else {
                    throw BrowserFetchError.agentFailed("電腦端回應格式不正確")
                }
                await MainActor.run {
                    guard !self.isStopped(task) else { return }
                    task.didReceive(httpResponse)
                    task.didReceive(response.body)
                    task.didFinish()
                }
            } catch {
                if isMainFrame {
                    onError(BrowserFetchService.chineseMessage(for: realURL, error: error))
                }
                await MainActor.run {
                    guard !self.isStopped(task) else { return }
                    task.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        lock.lock()
        stopped.insert(ObjectIdentifier(task as AnyObject))
        lock.unlock()
    }

    private func isStopped(_ task: WKURLSchemeTask) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped.contains(ObjectIdentifier(task as AnyObject))
    }
}

final class BrowserNavigationDelegate: NSObject, WKNavigationDelegate {
    private weak var model: BrowserTabModel?

    init(model: BrowserTabModel) {
        self.model = model
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased()
        else {
            decisionHandler(.allow)
            return
        }
        // Absolute http(s) link tapped: rewrite into the computer-fetched
        // scheme so it also goes through the paired computer.
        if scheme == "http" || scheme == "https" {
            decisionHandler(.cancel)
            webView.load(URLRequest(url: BrowserURLMapping.schemeURL(for: url)))
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        Task { @MainActor in model?.syncNavigationState() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            model?.errorMessage = nil
            model?.syncNavigationState()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in model?.syncNavigationState() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in model?.syncNavigationState() }
    }
}
