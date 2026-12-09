using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;
using DewMail.Model;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using Windows.System;

namespace DewMail.Views;

/// An HTML email, shown as the sender designed it but safely: no scripts of the email's own, and nothing loaded from
/// the internet (images, fonts, styles) unless you allow it, because that's how senders track whether you've read
/// their email. Links open in your browser. The view is as tall as the email, so it scrolls with the conversation.
/// Ported from HTMLMessage.swift (WKWebView there, WebView2 here).
public sealed class HtmlMessage
{
    public WebView2 View { get; } = new()
    {
        Height = 40,
        HorizontalAlignment = HorizontalAlignment.Stretch,
        DefaultBackgroundColor = Colors.Transparent,
    };

    readonly Action<double> scrollBy;
    string? loaded;
    string? pending;
    bool allowRemote, adaptsToDark, hidesQuotes, ready, closed;
    double lastWidth;
    /// Heights already measured (by email and how it's shown), so a redraw starts at the right size.
    static readonly Dictionary<string, double> KnownHeights = [];
    const string Host = "dewmail.email";

    public HtmlMessage(Action<double> scrollBy)
    {
        this.scrollBy = scrollBy;
        View.SizeChanged += (_, e) =>
        {
            if (Math.Abs(e.NewSize.Width - lastWidth) <= 1) return;
            lastWidth = e.NewSize.Width;
            _ = RemeasureAsync();   // text re-wraps, so the email gets taller or shorter
        };
        _ = SetUpAsync();
    }

    static Task<CoreWebView2Environment>? environment;

    /// One browser for all emails, its data in Dew Mail's folder (and private browsing, so it keeps nothing).
    public static Task<CoreWebView2Environment> Environment() =>
        environment ??= CoreWebView2Environment.CreateWithOptionsAsync(null, AppPaths.File("WebView2"), new CoreWebView2EnvironmentOptions()).AsTask();

    async Task SetUpAsync()
    {
        try
        {
            var env = await Environment();
            var options = env.CreateCoreWebView2ControllerOptions();
            options.IsInPrivateModeEnabled = true;
            await View.EnsureCoreWebView2Async(env, options);
        }
        catch { return; }   // closed before it was ready, or WebView2 isn't installed
        if (closed) return;
        var web = View.CoreWebView2;
        var settings = web.Settings;
        settings.AreDevToolsEnabled = false;
        settings.IsStatusBarEnabled = false;
        settings.IsZoomControlEnabled = false;
        settings.AreBrowserAcceleratorKeysEnabled = false;
        settings.IsGeneralAutofillEnabled = false;
        settings.IsPasswordAutosaveEnabled = false;
        settings.AreHostObjectsAllowed = false;
        settings.IsWebMessageEnabled = true;
        // The email's own scripts are blocked by the page's Content-Security-Policy (script-src 'none'); Dew Mail's
        // own few lines (below) run regardless, as on the Mac.
        settings.IsScriptEnabled = true;

        // Nothing from the internet unless images are allowed (and then only to show the email: never navigation).
        web.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All);
        web.WebResourceRequested += (_, e) =>
        {
            var uri = e.Request.Uri;
            if (uri.StartsWith($"https://{Host}/", StringComparison.OrdinalIgnoreCase)) return;
            if (!allowRemote && (uri.StartsWith("http:", StringComparison.OrdinalIgnoreCase) || uri.StartsWith("https:", StringComparison.OrdinalIgnoreCase)))
                e.Response = web.Environment.CreateWebResourceResponse(null, 403, "Blocked", "");
        };
        // Links go to your browser; the email itself never navigates away.
        web.NavigationStarting += (_, e) =>
        {
            if (e.Uri.StartsWith("data:", StringComparison.OrdinalIgnoreCase) || e.Uri.StartsWith($"https://{Host}/", StringComparison.OrdinalIgnoreCase)
                || e.Uri == "about:blank") return;
            e.Cancel = true;
            if (e.IsUserInitiated) OpenOutside(e.Uri);
        };
        web.NewWindowRequested += (_, e) =>
        {
            e.Handled = true;
            if (e.IsUserInitiated) OpenOutside(e.Uri);
        };
        web.NavigationCompleted += async (_, _) => await FinishedAsync();
        web.WebMessageReceived += (_, e) => Received(e.WebMessageAsJson);
        // Only copying in the right-click menu (no Back, Reload, Save or Inspect).
        web.ContextMenuRequested += (_, e) =>
        {
            for (var i = e.MenuItems.Count - 1; i >= 0; i--)
            {
                var name = e.MenuItems[i].Name;
                if (!(name.StartsWith("copy", StringComparison.OrdinalIgnoreCase) || name == "selectAll")) e.MenuItems.RemoveAt(i);
            }
        };
        // Scrolling over the email scrolls the conversation (the email is always its full height, so it never
        // scrolls itself); pictures arriving late ask for a re-measure.
        await web.AddScriptToExecuteOnDocumentCreatedAsync(Bridge);
        ready = true;
        if (pending != null) Navigate(pending);
    }

    static void OpenOutside(string uri)
    {
        if (Uri.TryCreate(uri, UriKind.Absolute, out var url) && url.Scheme is "http" or "https" or "mailto" or "tel")
            _ = Launcher.LaunchUriAsync(url);
    }

    /// Shows an email (only reloading when something about it changed).
    public void Load(string html, bool allowRemote, bool hideQuotes, bool dark, bool original)
    {
        var key = $"{allowRemote}|{hideQuotes}|{dark}|{original}|{TextScale.Factor}|{html.GetHashCode()}";
        if (loaded == key) return;
        loaded = key;
        this.allowRemote = allowRemote;
        adaptsToDark = dark && !original;
        hidesQuotes = hideQuotes;
        if (KnownHeights.TryGetValue(key, out var known)) View.Height = known;
        // The colour of what it sits on: the card's, unless told otherwise (a signature preview on the page).
        var surface = Surface ?? (dark ? Windows.UI.Color.FromArgb(255, 0x27, 0x25, 0x24) : Colors.White);
        View.DefaultBackgroundColor = surface;
        var page = Page(html, allowRemote, hideQuotes, dark, original, $"#{surface.R:x2}{surface.G:x2}{surface.B:x2}");
        if (ready) Navigate(page); else pending = page;
    }

    void Navigate(string page)
    {
        pending = null;
        var web = View.CoreWebView2;
        if (page.Length < 1_500_000) { web.NavigateToString(page); return; }
        // Too big for NavigateToString (big pictures sent inside the email): from a file, on its own private address.
        var folder = AppPaths.File("Pages");
        Directory.CreateDirectory(folder);
        var name = Guid.NewGuid().ToString("N") + ".html";
        File.WriteAllText(Path.Combine(folder, name), page);
        web.SetVirtualHostNameToFolderMapping(Host, folder, CoreWebView2HostResourceAccessKind.Deny);
        web.Navigate($"https://{Host}/{name}");
    }

    /// Clears out pages written for big emails (at launch).
    public static void Tidy()
    {
        try { Directory.Delete(AppPaths.File("Pages"), true); } catch { }
    }

    async Task FinishedAsync()
    {
        if (closed) return;
        var web = View.CoreWebView2;
        await web.ExecuteScriptAsync(Linkify);
        if (hidesQuotes) await web.ExecuteScriptAsync(HideTextQuote);
        if (adaptsToDark) await web.ExecuteScriptAsync(AdaptToDark);
        // Now, and again as images arrive (they change the height after the page has "finished").
        await MeasureAsync();
        foreach (var delay in new[] { 300, 1000, 2500 })
        {
            await Task.Delay(delay);
            await MeasureAsync();
        }
    }

    int resizes;

    /// After a resize: now, and again once the page inside has caught up with its new width (the page's own resize
    /// event usually does it first; this is the backstop).
    async Task RemeasureAsync()
    {
        var mine = ++resizes;
        await MeasureAsync();
        foreach (var delay in new[] { 150, 450 })
        {
            await Task.Delay(delay);
            if (mine != resizes) return;   // still resizing: the latest one carries on
            await MeasureAsync();
        }
    }

    async Task MeasureAsync()
    {
        if (!ready || closed || View.CoreWebView2 == null) return;
        string result;
        try { result = await View.CoreWebView2.ExecuteScriptAsync(FitAndMeasure); }
        catch { return; }
        if (!double.TryParse(result, NumberStyles.Float, CultureInfo.InvariantCulture, out var height)) return;
        height = Math.Max(height, 20);
        if (Math.Abs(View.Height - height) > 1) View.Height = height;
        if (loaded != null) KnownHeights[loaded] = height;
    }

    void Received(string json)
    {
        try
        {
            using var message = JsonDocument.Parse(json);
            if (message.RootElement.TryGetProperty("wheel", out var wheel)) scrollBy(wheel.GetDouble());
            else if (message.RootElement.TryGetProperty("measure", out _)) _ = MeasureAsync();
            else if (message.RootElement.TryGetProperty("key", out var key))
                KeyPressed?.Invoke(this, (VirtualKey)key.GetInt32(),
                    message.RootElement.GetProperty("ctrl").GetBoolean(), message.RootElement.GetProperty("shift").GetBoolean());
        }
        catch { }
    }

    /// A shortcut key pressed while the email had the keyboard (after clicking in it, the browser has it, not the
    /// app): handed to the window, so R, J, E and the rest work wherever you clicked.
    public static event Action<HtmlMessage, VirtualKey, bool, bool>? KeyPressed;

    /// Frees the browser behind it (its card has gone).
    public void Close()
    {
        closed = true;
        try { View.Close(); } catch { }
    }

    /// Light styling so plain HTML reads like the rest of the app; designed emails keep their own look. Emails
    /// designed wider than the view are scaled down to fit (see FitAndMeasure).
    /// What it sits on, when that isn't a card (a signature's preview sits on the compose window's page).
    public Windows.UI.Color? Surface { get; set; }

    static string Page(string html, bool allowRemote, bool hideQuotes, bool dark, bool original, string background) => $$"""
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="script-src 'none'; object-src 'none'; frame-src 'none'; child-src 'none'; base-uri 'none'; form-action 'none'">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
          html, body { margin: 0; padding: 0; background: {{background}}; overflow: hidden; }
          #dm { display: flow-root; }
          body { font: {{Theme.Size(14).ToString(CultureInfo.InvariantCulture)}}px/1.55 "Segoe UI Variable Text", "Segoe UI", sans-serif, "Segoe UI Emoji"; color: #1d1d1f; word-wrap: break-word; overflow-wrap: anywhere; }
          pre { white-space: pre-wrap; }
          .dm-emoji { font-family: "Segoe UI Emoji", sans-serif; }
          img, table { max-width: 100% !important; height: auto; }
          table[width], td[width], th[width] { width: auto !important; }
          table { max-width: 100% !important; table-layout: auto; }
          td, th { word-break: break-word; }
          div[style*="width"] { max-width: 100% !important; }
          blockquote { margin: 6px 0 6px 2px; padding-left: 10px; border-left: 2px solid #d6d6d6; color: #555; }
          a { color: #2a6fe8; }
          {{(allowRemote ? "" : "img[src^=\"http\"], img[src^=\"//\"] { display: none !important; }")}}
          {{(hideQuotes ? QuoteTrimmer.HiddenCSS : "")}}
          {{(dark ? (original ? OriginalInDark : AdaptedInDark) : "")}}
        </style></head><body><div id="dm">{{html}}</div></body></html>
        """;

    /// Dark mode, Original colours: the email as the sender designed it, on a white panel.
    const string OriginalInDark = "#dm { background: #fff; color: #1d1d1f; padding: 12px; border-radius: 8px; }";

    /// Dark mode: light text on the dark card; the sender's own colours are turned dark once it's loaded (AdaptToDark),
    /// and it's hidden until then so it doesn't flash white.
    const string AdaptedInDark = """
        body { color: #e8e6e3; }
        a { color: #6fa8ff; }
        blockquote { border-left-color: #4a4a4a; color: #a8a5a0; }
        #dm { visibility: hidden; }
        """;

    /// Whether an email sets its own background colours (in dark mode it then offers Original colours).
    public static bool HasOwnColors(string html) =>
        Regex.IsMatch(html, @"bgcolor\s*=|background(-color)?\s*:\s*(?!transparent|none|inherit|initial)[#a-z]", RegexOptions.IgnoreCase);

    /// Runs in every email before anything else (Dew Mail's own code, not the email's): hands the mouse wheel to the
    /// conversation, and asks for a re-measure when a picture arrives.
    const string Bridge = """
        (function () {
          var post = function (m) { try { window.chrome.webview.postMessage(m); } catch (e) {} };
          window.addEventListener('wheel', function (e) {
            if (e.ctrlKey) { return; }
            e.preventDefault();
            post({ wheel: e.deltaMode === 1 ? e.deltaY * 16 : e.deltaY });
          }, { passive: false, capture: true });
          document.addEventListener('load', function (e) {
            if (e.target && e.target.tagName === 'IMG') { post({ measure: 1 }); }
          }, true);
          // The window was resized: the email is fitted to its new width once the page itself has the new size
          // (the app's own resize comes first, before the page has caught up).
          var resizing = null;
          window.addEventListener('resize', function () {
            clearTimeout(resizing);
            resizing = setTimeout(function () { post({ measure: 1 }); }, 60);
          });
          // Dew Mail's shortcuts, to the app: single keys (when nothing's being typed into), and its few Ctrl ones.
          // Copying, selecting all and the like stay with the email.
          window.addEventListener('keydown', function (e) {
            if (e.altKey || e.metaKey || e.isComposing) { return; }
            var t = e.target, typing = t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName));
            var k = e.keyCode, ctrl = e.ctrlKey;
            var mine = ctrl
              ? [75, 70, 78, 90, 191, 188].indexOf(k) >= 0 || (k === 82 && e.shiftKey)
              : !typing && ((k >= 65 && k <= 90) || [27, 46, 8, 116, 191, 38, 40].indexOf(k) >= 0);
            if (!mine) { return; }
            e.preventDefault();
            post({ key: k, ctrl: ctrl, shift: e.shiftKey });
          }, true);
          window.__dew = 1;
        })();
        """;

    /// The content's own height. Scales an email designed wider than the view down to fit (like Apple Mail), and
    /// returns its height as shown.
    const string FitAndMeasure = """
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
        """;

    /// Dark mode: each of the sender's colours keeps its hue but has its lightness flipped. Light backgrounds go dark,
    /// dark text goes light, light borders go dim; colours already fine on dark stay. Pictures aren't touched.
    const string AdaptToDark = """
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
        """;

    /// Quoted history that isn't in a recognisable container (Outlook on Windows puts a plain "From: … Sent: …" block
    /// above it): the first block that starts like that, and everything after it, is hidden. Never all of it.
    const string HideTextQuote = """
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
        """;

    /// Web addresses written out in the text but not made links by the sender's app become links.
    const string Linkify = """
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
        """;
}
