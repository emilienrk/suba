import Foundation
import WebKit

/// Shows a page of an agent, which nobody has checked. It has an address of its own and may load what it wants over `https`.
/// It reaches neither this iPhone, nor the other pages, nor our server, nor what is on the same network, and it leaves nothing
/// behind it.
///
/// It can only do two things here: show a link to the user, and propose an answer. Neither goes further without the user.
@MainActor
public final class PageSandbox: NSObject {
    /// An answer, for the field of the conversation.
    public struct Reply: Equatable, Sendable {
        public var text: String
        /// The user has just touched the page. Otherwise it speaks by itself, and must not take the user elsewhere.
        public var isAsked: Bool
    }

    public let view: WKWebView
    /// The user touched something that leads to this web address.
    public var onLink: (URL) -> Void = { _ in }
    public var onReply: (Reply) -> Void = { _ in }
    /// It took too much memory, or crashed.
    public var onCrash: () -> Void = {}

    static let scheme = "suba-page"
    /// Longer, the field would not follow.
    static let longestReply = 20_000

    private let page: URL
    let address: URL
    /// When the user last touched the page.
    private var touchedAt = Date.distantPast

    /// `page` is the file on this iPhone, and `id` is the one of the file. It throws when the page cannot be closed in, and then
    /// must not be shown.
    public init(page: URL, id: String, server: URL) async throws {
        guard let address = URL(string: "\(Self.scheme)://\(id.lowercased())/"), address.host() != nil else { throw FileProblem.unreadable }
        (self.page, self.address) = (page, address)
        let rules = try await Self.rules(against: server), door = Door()
        // Our scripts, that those of the page do not see.
        let ours = WKContentWorld.world(name: "suba"), configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(door, forURLScheme: Self.scheme)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        configuration.dataDetectorTypes = []
        #endif
        let content = configuration.userContentController
        content.add(rules)
        content.addUserScript(WKUserScript(source: Self.mute, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        content.addUserScript(WKUserScript(source: Self.shim, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: Self.relay, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: ours))
        for name in ["reply", "touch"] { content.add(door, contentWorld: ours, name: name) }
        view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsLinkPreview = false
        super.init()
        door.sandbox = self
        view.navigationDelegate = self
        view.uiDelegate = self
        load()
    }

    public func load() {
        view.load(URLRequest(url: address))
    }

    /// Nothing of it goes on.
    public func close() {
        view.stopLoading()
        view.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    /// WebRTC goes wherever it wants, whatever the policy and the rules say. A page that looks for it may still find it, in a frame
    /// that WebKit makes without us: it could then knock at an address, not speak to a server.
    private static let mute = "delete window.RTCPeerConnection; delete window.webkitRTCPeerConnection"

    /// `window.suba.reply(text)`, for the page.
    private static let shim = """
        Object.defineProperty(window, 'suba', { value: Object.freeze({
            reply(text) { window.dispatchEvent(new CustomEvent('suba-reply', { detail: String(text) })) }
        }) })
        """

    /// Out of its reach: short answers only, and three a second. A page in a loop keeps only itself busy.
    private static let relay = """
        let last = null, timer = null
        window.addEventListener('suba-reply', event => {
            if (typeof event.detail !== 'string') return
            last = { text: event.detail.slice(0, \(longestReply + 1)), isAsked: navigator.userActivation.isActive }
            timer ??= setTimeout(() => { timer = null; webkit.messageHandlers.reply.postMessage(last) }, last.isAsked ? 0 : 300)
        }, true)
        // Before what the touch leads to. A script can make a click, but not one that WebKit trusts.
        for (const kind of ['click', 'keydown']) {
            window.addEventListener(kind, event => { if (event.isTrusted) webkit.messageHandlers.touch.postMessage(null) }, true)
        }
        """

    /// What the page may load. `connect-src` and the others say `https:` and not `'self'`: it has no use for its own address.
    private static let policy = """
        default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' https: blob:; style-src 'unsafe-inline' https:; \
        img-src https: data: blob:; font-src https: data:; media-src https: data: blob:; connect-src https: data: blob:; \
        frame-src https:; worker-src blob:; form-action 'none'; base-uri 'none'; object-src 'none'
        """

    // MARK: What it cannot reach

    /// The same limits once more, by another part of WebKit, and what a policy cannot say: every site but some.
    private static func rules(against server: URL) async throws -> WKContentRuleList {
        let near = [
            #"localhost[:/]"#, #"[^/]*\.local[:/]"#, #"[^/]*\.ts\.net[:/]"#, #"127\."#, #"10\."#, #"192\.168\."#, #"169\.254\."#,
            #"172\.1[6-9]\."#, #"172\.2[0-9]\."#, #"172\.3[01]\."#, #"100\.6[4-9]\."#, #"100\.[7-9][0-9]\."#, #"100\.1[01][0-9]\."#,
            #"100\.12[0-7]\."#, #"\["#,
        ].map { "^https://([^/]*@)?" + $0 }
        let ours = "^https://([^/]*@)?" + NSRegularExpression.escapedPattern(for: server.host() ?? "localhost") + "[:/]"
        func rule(_ type: String, _ filter: String) -> [String: Any] { ["trigger": ["url-filter": filter], "action": ["type": type]] }
        let rules = [rule("block", ".*")]
            + ["^https://", "^\(scheme)://", "^blob:", "^data:", "^about:"].map { rule("ignore-previous-rules", $0) }
            + (near + [ours]).map { rule("block", $0) }
        let text = String(decoding: try JSONSerialization.data(withJSONObject: rules), as: UTF8.self)
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "suba.page", encodedContentRuleList: text) else {
            throw FileProblem.unreadable
        }
        return list
    }

    /// Weak: WebKit holds its handlers for as long as the page lives.
    @MainActor
    private final class Door: NSObject, WKURLSchemeHandler, WKScriptMessageHandler {
        weak var sandbox: PageSandbox?

        /// Only this page, under its own address.
        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            guard let sandbox, let url = task.request.url, url.sameDocument == sandbox.address, let data = try? Data(contentsOf: sandbox.page),
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                      "Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": policy, "Referrer-Policy": "no-referrer",
                      "X-Content-Type-Options": "nosniff", "Cache-Control": "no-store",
                  ]) else {
                return task.didFailWithError(URLError(.noPermissionsToReadFile))
            }
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            if message.name == "touch" { sandbox?.touchedAt = .now }
            guard let body = message.body as? [String: Any], var text = body["text"] as? String else { return }
            if text.count > longestReply { text = text.prefix(longestReply) + "…" }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            guard !text.isEmpty else { return }
            sandbox?.onReply(Reply(text: text, isAsked: body["isAsked"] as? Bool ?? false))
        }
    }
}

extension URL {
    /// Without what only moves inside of the page.
    fileprivate var sameDocument: URL? {
        var parts = URLComponents(url: self, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        return parts?.url
    }
}

// MARK: Where it cannot go

extension PageSandbox: WKNavigationDelegate, WKUIDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.shouldPerformDownload { return .cancel }
        if let frame = action.targetFrame, !frame.isMainFrame { return url.scheme == "https" || url.scheme == "about" ? .allow : .cancel }
        if action.targetFrame != nil, url.sameDocument == address { return .allow }
        follow(url)
        return .cancel
    }

    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .cancel
    }

    /// `window.open`, which WebKit only allows after a touch.
    public func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil  // `decidePolicyFor` has already seen it
    }

    /// Only a web address, never one that opens an app, and only right after a touch.
    private func follow(_ url: URL) {
        guard ["https", "http"].contains(url.scheme), url.host() != nil, touchedAt.timeIntervalSinceNow > -1 else { return }
        touchedAt = .distantPast  // one touch, one link
        onLink(url)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onCrash()
    }

    public func webView(
        _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        .deny
    }

    @available(iOS 27, macOS 27, *)
    public func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo) async -> WKPermissionDecision {
        .deny
    }

    /// Not even the files that the user would choose: they go to a conversation by its own button.
    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        nil
    }

    #if os(iOS)
    public func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo)
        async -> WKPermissionDecision {
        .deny
    }
    #endif
}
