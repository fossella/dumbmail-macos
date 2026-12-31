import SwiftUI
import WebKit

/// Wraps a message's HTML in a page with strict rules about what it may load.
nonisolated enum HTMLPage {

    /// The Content Security Policy that does the actual blocking. Without remote content: only
    /// pictures embedded in the message itself (data: URLs) and the message's own inline styles.
    /// With it: pictures, stylesheets, and fonts from anywhere. Images only (loading but skipping
    /// likely trackers, ImageTrackers.swift): remote pictures, but no remote stylesheets or
    /// fonts, which could load things the tracker check can't see. No scripts, frames, forms,
    /// or media from anywhere, ever.
    static func contentSecurityPolicy(allowRemoteContent: Bool, imagesOnly: Bool = false) -> String {
        let remote = allowRemoteContent ? " https: http:" : ""
        let remoteStyles = allowRemoteContent && !imagesOnly ? " https: http:" : ""
        return [
            "default-src 'none'",
            "img-src data:\(remote)",
            "style-src 'unsafe-inline'\(remoteStyles)",
            "font-src data:\(remoteStyles)",
            "form-action 'none'",
            "frame-src 'none'",
            "script-src 'none'",
        ].joined(separator: "; ")
    }

    /// The full page to load. The policy goes first, so it's in force before any of the
    /// message's own markup is read. Messages are designed for a white page, so it stays light
    /// (in Dark Mode too), with margins to match the plain-text view.
    static func make(_ html: String, allowRemoteContent: Bool, imagesOnly: Bool = false) -> String {
        // Nothing that could run code or act on its own reaches WebKit (HTMLSanitizer.swift).
        // <meta http-equiv="refresh"> can send the view to another address, and the content
        // policy doesn't cover that. The navigation check in HTMLMessageView would refuse it
        // too; removing the tag means not depending on that alone.
        var html = HTMLSanitizer.clean(html).replacingOccurrences(
            of: #"(?i)<meta\b[^>]*http-equiv\s*=\s*["']?\s*refresh[^>]*>"#,
            with: "",
            options: .regularExpression
        )
        // <link rel="preconnect"> (and dns-prefetch) reach the address named even with
        // everything blocked: the content policy doesn't cover them, so a unique address per
        // recipient tells the sender who opened it. Unless everything may load, no <link> stays.
        if !allowRemoteContent || imagesOnly {
            html = html.replacingOccurrences(of: #"(?i)<link\b[^>]*>"#, with: "", options: .regularExpression)
        }
        let policy = contentSecurityPolicy(allowRemoteContent: allowRemoteContent, imagesOnly: imagesOnly)
        return """
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <meta name="viewport" content="width=device-width">
        <style>
        :root { color-scheme: light only; }
        html { background: #fff; }
        body { margin: 14px 20px 20px; color: #000; overflow-wrap: break-word; }
        img { max-width: 100%; }
        iframe, object, embed { display: none; }  /* never allowed to load, so don't leave empty boxes */
        </style>
        \(html)
        """
    }

    /// Whether the HTML asks for anything from the internet: images, tracking pixels,
    /// background pictures, or stylesheets.
    static func hasRemoteContent(_ html: String) -> Bool {
        let patterns = [
            #"(?i)\b(?:src|srcset|background)\s*=\s*["']?\s*(?:https?:)?//"#,   // <img src="https://…">
            #"(?i)url\(\s*["']?\s*(?:https?:)?//"#,                              // CSS url(https://…)
            #"(?i)<link\b[^>]*\bhref\s*=\s*["']?\s*(?:https?:)?//"#,            // remote stylesheets
        ]
        return patterns.contains { html.range(of: $0, options: .regularExpression) != nil }
    }
}

/// Shows a message's HTML safely: JavaScript off, nothing stored between messages, links
/// opened in your browser, and remote content blocked unless `allowRemoteContent` is true
/// (pictures only, when `imagesOnly`).
struct HTMLMessageView: NSViewRepresentable {
    let html: String
    let allowRemoteContent: Bool
    /// Remote pictures may load, but not remote stylesheets or fonts (skipping trackers).
    var imagesOnly: Bool = false
    /// Your addresses, for the tracker rules when `imagesOnly` (a picture's address with one
    /// in it is made for you alone).
    var trackerAddresses: [String] = []
    /// View ▸ Bigger / Smaller Text: 1 is the standard size.
    var zoom: Double = 1
    /// Called when a link is clicked; the app decides whether to ask first.
    let onOpenLink: (URL) -> Void
    /// Called once the end of the message has been on screen (right away if it all fits).
    let onReachedEnd: () -> Void
    /// Lets Space scroll the message from anywhere in the window.
    var scroller: ReaderScroller? = nil

    init(html: String, allowRemoteContent: Bool, imagesOnly: Bool = false, trackerAddresses: [String] = [], zoom: Double = 1,
         onOpenLink: @escaping (URL) -> Void, onReachedEnd: @escaping () -> Void = {}, scroller: ReaderScroller? = nil) {
        self.html = html
        self.allowRemoteContent = allowRemoteContent
        self.imagesOnly = imagesOnly
        self.trackerAddresses = trackerAddresses
        self.zoom = zoom
        self.onOpenLink = onOpenLink
        self.onReachedEnd = onReachedEnd
        self.scroller = scroller
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        // A fresh, throwaway store: no cookies or cache shared between messages or kept on disk.
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        // No Web Inspector: it's off by default, and stays off here in every build.
        webView.isInspectable = false
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onOpenLink = onOpenLink
        context.coordinator.onReachedEnd = onReachedEnd
        if abs(webView.pageZoom - CGFloat(zoom)) > 0.001 {
            webView.pageZoom = CGFloat(zoom)
        }
        // Scrolled by the app's own script, in its separate script world (the message's
        // scripts stay off).
        scroller?.scroll = { [weak webView] amount in
            guard let webView else { return false }
            let script = ReaderScroller.script(for: amount)
            let moved = try? await webView.evaluateJavaScript(script, contentWorld: .defaultClient)
            return (moved as? Bool) ?? false
        }
        let page = HTMLPage.make(html, allowRemoteContent: allowRemoteContent, imagesOnly: imagesOnly)
        // Only reload when something actually changed (SwiftUI calls this often).
        guard page != context.coordinator.loadedPage else { return }
        context.coordinator.loadedPage = page
        context.coordinator.load(page, in: webView, skippingTrackersFor: imagesOnly && allowRemoteContent ? trackerAddresses : nil,
                                 orElse: HTMLPage.make(html, allowRemoteContent: false))
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopWatching()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedPage: String?
        var onOpenLink: (URL) -> Void = { _ in }
        private var loading: Task<Void, Never>?

        /// Shows `page`. Skipping trackers, it waits for WebKit's tracker rules
        /// (`TrackerRuleList`): they're what stops a tracker however the HTML asks for it.
        /// If they can't be had, `blocked` (nothing remote) is shown instead. The page before
        /// stops loading before the rules change, so nothing of it loads without them.
        func load(_ page: String, in webView: WKWebView, skippingTrackersFor recipients: [String]?, orElse blocked: String) {
            loading?.cancel()
            loading = Task { [weak self, weak webView] in
                var rules: WKContentRuleList?
                if let recipients { rules = await TrackerRuleList.list(recipients: recipients) }
                guard let self, let webView, !Task.isCancelled else { return }
                webView.stopLoading()
                let controller = webView.configuration.userContentController
                controller.removeAllContentRuleLists()
                if let rules { controller.add(rules) }
                // Skipping trackers without the rules to do it: nothing remote at all.
                webView.loadHTMLString(recipients != nil && rules == nil ? blocked : page, baseURL: nil)
                self.watchForEnd(of: webView)
            }
        }
        var onReachedEnd: () -> Void = {}
        private var endWatcher: Timer?
        private var hasReachedEnd = false

        /// Asks the page twice a second whether its end is in view, until it is.
        ///
        /// The message's own scripts never run (JavaScript is off for web content). This check is
        /// the app's, run in a separate script world the page can't see or change.
        func watchForEnd(of webView: WKWebView) {
            stopWatching()
            hasReachedEnd = false
            endWatcher = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self, weak webView] _ in
                MainActor.assumeIsolated {
                    guard let self, let webView else {
                        self?.stopWatching()
                        return
                    }
                    self.checkForEnd(in: webView)
                }
            }
        }

        func stopWatching() {
            endWatcher?.invalidate()
            endWatcher = nil
        }

        private func checkForEnd(in webView: WKWebView) {
            guard !hasReachedEnd, !webView.isLoading else { return }
            let script = "(window.scrollY + window.innerHeight) >= (document.documentElement.scrollHeight - 4)"
            Task { @MainActor [weak self, weak webView] in
                guard let webView,
                      let value = try? await webView.evaluateJavaScript(script, contentWorld: .defaultClient),
                      (value as? Bool) == true,
                      let self, !self.hasReachedEnd else { return }
                self.hasReachedEnd = true
                self.stopWatching()
                self.onReachedEnd()
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            // A clicked link goes to the app (which may ask first, then opens it in the browser),
            // except links to another spot in the same message, which just scroll.
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url, url.scheme != "about" {
                onOpenLink(url)
                return .cancel
            }
            // The message itself loads as about:blank. Anything else (a meta refresh, a form,
            // a frame) is the message trying to go somewhere on its own: refuse.
            if navigationAction.request.url?.scheme == "about" {
                return .allow
            }
            return .cancel
        }
    }
}

/// `ImageTrackers.contentRules` compiled for WebKit, kept while the app runs (one list per set
/// of your addresses).
@MainActor
enum TrackerRuleList {
    private static var compiled: [String: WKContentRuleList] = [:]

    /// Nil if WebKit couldn't compile them; then nothing remote should load.
    static func list(recipients: [String]) async -> WKContentRuleList? {
        let rules = ImageTrackers.contentRules(recipients: recipients)
        if let list = compiled[rules] { return list }
        do {
            guard let list = try await WKContentRuleListStore.default()
                .compileContentRuleList(forIdentifier: "dumbmail.imageTrackers", encodedContentRuleList: rules) else { return nil }
            compiled[rules] = list
            return list
        } catch {
            print("Image trackers: WebKit couldn't compile the rules: \(error)")
            return nil
        }
    }
}
