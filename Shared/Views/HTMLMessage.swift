import SwiftUI
import WebKit

/// An HTML email, shown as the sender designed it but safely: no scripts, and nothing loaded from the internet
/// (images, fonts, styles) unless you allow it, because that's how senders track whether you've read their email.
/// Links open in your browser. The view is as tall as the email, so it scrolls with the conversation.
struct HTMLMessage: View {
    let html: String
    var allowRemote = false
    /// Tucks away the earlier emails quoted underneath (see QuoteTrimmer).
    var hideQuotes = false
    @State private var height: CGFloat = 60

    var body: some View {
        WebBox(html: html, allowRemote: allowRemote, hideQuotes: hideQuotes, height: $height)
            .id(TextScale.shared.factor)   // a new text size: draw it again at that zoom
            .frame(height: height)
    }
}

private let blockRemote = """
[{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}}]
"""

@MainActor private var remoteBlocker: WKContentRuleList?

/// Light styling so plain HTML reads like the rest of the app; designed emails keep their own look.
private func page(_ html: String, allowRemote: Bool, hideQuotes: Bool) -> String {
    """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <style>
      html, body { margin: 0; padding: 0; background: transparent; }
      body { display: flow-root; }   /* keeps the first and last margins inside, so the measured height is the whole email */
      body { font: 13.5px/1.55 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; color: #1d1d1f; word-wrap: break-word; }
      img, table { max-width: 100% !important; height: auto; }
      blockquote { margin: 6px 0 6px 2px; padding-left: 10px; border-left: 2px solid #d6d6d6; color: #555; }
      a { color: #2a6fe8; }
      \(allowRemote ? "" : "img[src^=\"http\"], img[src^=\"//\"] { display: none !important; }")
      \(hideQuotes ? QuoteTrimmer.hiddenCSS : "")
    </style></head><body>\(html)</body></html>
    """
}

#if os(macOS)
private struct WebBox: NSViewRepresentable {
    let html: String
    let allowRemote: Bool
    let hideQuotes: Bool
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }
    func makeNSView(context: Context) -> WKWebView { WebBoxSetup.make(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) { WebBoxSetup.load(view, html: html, allowRemote: allowRemote, hideQuotes: hideQuotes, coordinator: context.coordinator) }
}
#else
private struct WebBox: UIViewRepresentable {
    let html: String
    let allowRemote: Bool
    let hideQuotes: Bool
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }
    func makeUIView(context: Context) -> WKWebView {
        let view = WebBoxSetup.make(context.coordinator)
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) { WebBoxSetup.load(view, html: html, allowRemote: allowRemote, hideQuotes: hideQuotes, coordinator: context.coordinator) }
}
#endif

@MainActor
private enum WebBoxSetup {
    static func make(_ coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false   // emails never run code
        configuration.websiteDataStore = .nonPersistent()                          // and leave nothing behind
        let view = MailWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = coordinator
        #if os(macOS)
        view.setValue(false, forKey: "drawsBackground")
        // Re-measure when the pane is resized (text re-wraps, so the email gets taller or shorter).
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.resized(_:)),
                                               name: NSView.frameDidChangeNotification, object: view)
        #endif
        return view
    }

    static func load(_ view: WKWebView, html: String, allowRemote: Bool, hideQuotes: Bool, coordinator: Coordinator) {
        if abs(view.pageZoom - TextScale.shared.factor) > 0.01 { view.pageZoom = TextScale.shared.factor }   // the app's text size
        let key = "\(allowRemote)|\(hideQuotes)|\(TextScale.shared.factor)|\(html.hashValue)"
        guard coordinator.loaded != key else { return }
        coordinator.loaded = key
        Task {
            let rules = view.configuration.userContentController
            rules.removeAllContentRuleLists()
            if !allowRemote {
                if remoteBlocker == nil {
                    remoteBlocker = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "dewmail.block-remote",
                                                                                                       encodedContentRuleList: blockRemote)
                }
                if let remoteBlocker { rules.add(remoteBlocker) }
            }
            view.loadHTMLString(page(html, allowRemote: allowRemote, hideQuotes: hideQuotes), baseURL: nil)
        }
    }
}

/// The email's web view. It's always exactly as tall as the email, so it never scrolls itself: on the Mac, scrolling
/// over it is handed on to the conversation, which would otherwise stop dead whenever the pointer was over an email.
final class MailWebView: WKWebView {
    #if os(macOS)
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
    #endif
}

private final class Coordinator: NSObject, WKNavigationDelegate {
    var height: Binding<CGFloat>
    var loaded: String?
    private var lastWidth: CGFloat = 0

    init(height: Binding<CGFloat>) { self.height = height }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Now, and again as images arrive (they change the height after the page has "finished").
        measure(webView)
        for delay in [0.3, 1.0, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                if let webView { self?.measure(webView) }
            }
        }
    }

    /// The content's own height (the body's, not the window's, so it can shrink when the pane gets wider).
    private func measure(_ webView: WKWebView) {
        webView.evaluateJavaScript("Math.ceil(document.body.getBoundingClientRect().height)") { [weak self] result, _ in
            // JavaScript numbers come back as NSNumber, which doesn't cast straight to CGFloat.
            guard let self, let number = result as? NSNumber else { return }
            let value = max(CGFloat(truncating: number), 20)
            if abs(self.height.wrappedValue - value) > 1 { self.height.wrappedValue = value }
        }
    }

    #if os(macOS)
    @objc func resized(_ note: Notification) {
        guard let webView = note.object as? WKWebView, abs(webView.frame.width - lastWidth) > 1 else { return }
        lastWidth = webView.frame.width
        measure(webView)
    }
    #endif

    /// Links go to your browser; the email itself never navigates away.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.navigationType == .linkActivated, let url = action.request.url else { return .allow }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        await UIApplication.shared.open(url)
        #endif
        return .cancel
    }
}
