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
    /// Dark mode: the sender's own colours, on a white panel, instead of turned dark.
    var originalColors = false
    @State private var height: CGFloat = 60
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        WebBox(html: html, allowRemote: allowRemote, hideQuotes: hideQuotes, dark: scheme == .dark, original: originalColors,
               height: $height)
            .id(TextScale.shared.factor)   // a new text size: draw it again at that zoom
            .frame(height: height)
    }
}

private let blockRemote = """
[{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}}]
"""

@MainActor private var remoteBlocker: WKContentRuleList?

/// Light styling so plain HTML reads like the rest of the app; designed emails keep their own look.
/// The app's text size goes into the page's own styling (not a zoom, which would throw the measured height out and
/// push text past the edge). Emails designed wider than the view are scaled down to fit (see `fitAndMeasure`).
@MainActor private func page(_ html: String, allowRemote: Bool, hideQuotes: Bool, dark: Bool, original: Bool) -> String {
    let scale = TextScale.shared.factor
    return """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <style>
      html, body { margin: 0; padding: 0; background: transparent; overflow-x: hidden; }
      html { -webkit-text-size-adjust: \(Int((scale * 100).rounded()))%; }
      #dm { display: flow-root; }   /* keeps the first and last margins inside, so the measured height is the whole email */
      body { font: \(String(format: "%.1f", 13.5 * scale))px/1.55 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; color: #1d1d1f; word-wrap: break-word; overflow-wrap: anywhere; }
      pre { white-space: pre-wrap; }
      img, table { max-width: 100% !important; height: auto; }
      /* Fixed-width layouts (newsletters' 600px tables) reflow to the width first; shrinking is the last resort. */
      table[width], td[width], th[width] { width: auto !important; }
      table { max-width: 100% !important; table-layout: auto; }
      td, th { word-break: break-word; }
      div[style*="width"] { max-width: 100% !important; }
      blockquote { margin: 6px 0 6px 2px; padding-left: 10px; border-left: 2px solid #d6d6d6; color: #555; }
      a { color: #2a6fe8; }
      \(allowRemote ? "" : "img[src^=\"http\"], img[src^=\"//\"] { display: none !important; }")
      \(hideQuotes ? QuoteTrimmer.hiddenCSS : "")
      \(dark ? (original ? originalInDark : adaptedInDark) : "")
    </style></head><body><div id="dm">\(html)</div></body></html>
    """
}

/// Dark mode, Original colours: the email as the sender designed it, on a white panel.
private let originalInDark = """
  #dm { background: #fff; color: #1d1d1f; padding: 12px; border-radius: 8px; }
"""

/// Dark mode: light text on the dark card; the sender's own colours are turned dark once it's loaded (see
/// `Coordinator.adaptToDark`), and it's hidden until then so it doesn't flash white.
private let adaptedInDark = """
  body { color: #e8e6e3; }
  a { color: #6fa8ff; }
  blockquote { border-left-color: #4a4a4a; color: #a8a5a0; }
  #dm { visibility: hidden; }
"""

/// Whether an email sets its own background colours (in dark mode it then offers Original colours).
func emailHasOwnColors(_ html: String) -> Bool {
    html.range(of: #"bgcolor\s*=|background(-color)?\s*:\s*(?!transparent|none|inherit|initial)[#a-z]"#,
               options: [.regularExpression, .caseInsensitive]) != nil
}

#if os(macOS)
private struct WebBox: NSViewRepresentable {
    let html: String
    let allowRemote: Bool
    let hideQuotes: Bool
    let dark: Bool
    let original: Bool
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }
    func makeNSView(context: Context) -> WKWebView { WebBoxSetup.make(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) { WebBoxSetup.load(view, html: html, allowRemote: allowRemote, hideQuotes: hideQuotes, dark: dark, original: original, coordinator: context.coordinator) }
}
#else
private struct WebBox: UIViewRepresentable {
    let html: String
    let allowRemote: Bool
    let hideQuotes: Bool
    let dark: Bool
    let original: Bool
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }
    func makeUIView(context: Context) -> WKWebView {
        let view = WebBoxSetup.make(context.coordinator)
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) { WebBoxSetup.load(view, html: html, allowRemote: allowRemote, hideQuotes: hideQuotes, dark: dark, original: original, coordinator: context.coordinator) }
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

    static func load(_ view: WKWebView, html: String, allowRemote: Bool, hideQuotes: Bool, dark: Bool, original: Bool,
                     coordinator: Coordinator) {
        let key = "\(allowRemote)|\(hideQuotes)|\(dark)|\(original)|\(TextScale.shared.factor)|\(html.hashValue)"
        guard coordinator.loaded != key else { return }
        coordinator.loaded = key
        coordinator.adaptsToDark = dark && !original
        coordinator.hidesQuotes = hideQuotes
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
            view.loadHTMLString(page(html, allowRemote: allowRemote, hideQuotes: hideQuotes, dark: dark, original: original), baseURL: nil)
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
    /// Dark mode (not Original colours): turn the sender's colours dark once it's loaded.
    var adaptsToDark = false
    /// Tucking quoted history away: besides the known containers (CSS), find one written out as text.
    var hidesQuotes = false
    private var lastWidth: CGFloat = 0

    init(height: Binding<CGFloat>) { self.height = height }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript(Self.linkify)
        if hidesQuotes { webView.evaluateJavaScript(Self.hideTextQuote) }
        if adaptsToDark { webView.evaluateJavaScript(Self.adaptToDark) }
        // Now, and again as images arrive (they change the height after the page has "finished").
        measure(webView)
        for delay in [0.3, 1.0, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                if let webView { self?.measure(webView) }
            }
        }
    }

    /// The content's own height (the body's, not the window's, so it can shrink when the pane gets wider).
    /// Scales an email designed wider than the view down to fit (like Apple Mail), and returns its height as shown.
    static let fitAndMeasure = """
    (function () {
      var d = document.getElementById('dm');
      if (!d) { return Math.ceil(document.body.getBoundingClientRect().height); }
      d.style.transform = ''; d.style.width = '';
      var w = document.documentElement.clientWidth, sw = d.scrollWidth, z = 1;
      if (sw > w + 2) {
        z = w / sw;
        d.style.width = sw + 'px';
        d.style.transformOrigin = '0 0';
        d.style.transform = 'scale(' + z + ')';
      }
      return Math.ceil(d.offsetHeight * z);
    })()
    """

    /// Dark mode: each of the sender's colours keeps its hue but has its lightness flipped. Light backgrounds go
    /// dark, dark text goes light, light borders go dim; colours already fine on dark (a blue button with white text)
    /// stay. Pictures aren't touched. Shown once done (hidden till then, so there's no white flash).
    static let adaptToDark = #"""
    (function () {
      var d = document.getElementById('dm');
      if (!d) { return; }
      try {
        var parse = function (c) {
          var m = c && c.match(/[\d.]+/g);
          return m && m.length >= 3 ? { r: +m[0], g: +m[1], b: +m[2], a: m.length > 3 ? +m[3] : 1 } : null;
        };
        var hsl = function (c) {
          var r = c.r / 255, g = c.g / 255, b = c.b / 255;
          var max = Math.max(r, g, b), min = Math.min(r, g, b), h = 0, s = 0, l = (max + min) / 2;
          if (max !== min) {
            var e = max - min;
            s = l > 0.5 ? e / (2 - max - min) : e / (max + min);
            h = max === r ? (g - b) / e + (g < b ? 6 : 0) : max === g ? (b - r) / e + 2 : (r - g) / e + 4;
            h /= 6;
          }
          return { h: h, s: s, l: l, a: c.a };
        };
        var css = function (x, l, s) {
          return 'hsla(' + (x.h * 360).toFixed(1) + ',' + (s * 100).toFixed(1) + '%,' + (l * 100).toFixed(1) + '%,' + x.a + ')';
        };
        var sides = ['Top', 'Right', 'Bottom', 'Left'];
        d.querySelectorAll('*').forEach(function (el) {
          var st = getComputedStyle(el), c, x;
          if ((c = parse(st.backgroundColor)) && c.a > 0 && (x = hsl(c)).l > 0.45) {
            el.style.setProperty('background-color', css(x, 0.08 + (1 - x.l) * 0.55, x.s * 0.8), 'important');
          }
          if ((c = parse(st.color)) && (x = hsl(c)).l < 0.5) {
            el.style.setProperty('color', css(x, 0.92 - x.l * 0.5, x.s), 'important');
          }
          sides.forEach(function (side) {
            if (st['border' + side + 'Width'] === '0px') { return; }
            var b = parse(st['border' + side + 'Color']), y;
            if (b && b.a > 0 && (y = hsl(b)).l > 0.6) {
              el.style.setProperty('border-' + side.toLowerCase() + '-color', css(y, 0.28, y.s * 0.6), 'important');
            }
          });
        });
      } finally {
        d.style.visibility = 'visible';
      }
    })()
    """#

    /// Quoted history that isn't in a recognisable container (Outlook on Windows puts a plain "From: … Sent: …" block
    /// above it): the first block that starts like that, and everything after it, is hidden. Never all of it: if
    /// nothing would be left above, it all stays.
    static let hideTextQuote = #"""
    (function () {
      var d = document.getElementById('dm');
      if (!d) { return; }
      var header = /^\s*(From|Von|De|Van):\s[\s\S]{1,400}?\b(Sent|Date|Gesendet|Datum|Envoy[ée]|Verzonden):/i;
      var onWrote = /^\s*On\s[\s\S]{5,300}?wrote:\s*$/i;
      var original = /^\s*-{2,}\s*Original Message\s*-{2,}/i;
      var blocks = d.querySelectorAll('div, p, table, blockquote, font, span'), start = null;
      for (var i = 0; i < blocks.length; i++) {
        var t = blocks[i].textContent || '';
        if (t.length > 2000) { continue; }
        if (header.test(t) || onWrote.test(t) || original.test(t)) { start = blocks[i]; break; }
      }
      if (!start) { return; }
      var above = document.createRange();
      above.setStart(d, 0);
      above.setEndBefore(start);
      if (!above.toString().trim()) { return; }
      var hide = function (el) { if (el.style) { el.style.setProperty('display', 'none', 'important'); } };
      var before = start.previousElementSibling;
      if (before && before.tagName === 'HR') { hide(before); }
      hide(start);
      for (var node = start; node && node !== d; node = node.parentElement) {
        for (var next = node.nextElementSibling; next; next = next.nextElementSibling) { hide(next); }
      }
    })()
    """#

    /// Web addresses written out in the text but not made links by the sender's app become links.
    static let linkify = #"""
    (function () {
      var d = document.getElementById('dm');
      if (!d || d.getAttribute('data-linked')) { return; }
      d.setAttribute('data-linked', '1');
      var re = /\b(?:https?:\/\/|www\.)[^\s<>"']*[^\s<>"'.,;:!?)\]]/gi;
      var walker = document.createTreeWalker(d, NodeFilter.SHOW_TEXT, null), found = [], node;
      while ((node = walker.nextNode())) {
        if (node.parentElement && node.parentElement.closest('a, style, script, textarea, title')) { continue; }
        re.lastIndex = 0;
        if (re.test(node.nodeValue)) { found.push(node); }
      }
      found.forEach(function (text) {
        var s = text.nodeValue, parts = document.createDocumentFragment(), last = 0, m;
        re.lastIndex = 0;
        while ((m = re.exec(s))) {
          parts.appendChild(document.createTextNode(s.slice(last, m.index)));
          var a = document.createElement('a');
          a.href = (/^www\./i.test(m[0]) ? 'https://' : '') + m[0];
          a.textContent = m[0];
          parts.appendChild(a);
          last = m.index + m[0].length;
        }
        parts.appendChild(document.createTextNode(s.slice(last)));
        text.parentNode.replaceChild(parts, text);
      });
    })()
    """#

    private func measure(_ webView: WKWebView) {
        webView.evaluateJavaScript(Self.fitAndMeasure) { [weak self] result, _ in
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
