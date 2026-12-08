using System.Text.Json;
using DewMail.Model;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;

namespace DewMail.Views;

/// What you write, with formatting: bold, italic, underline, lists and links (the Mac's MailTextEditor and
/// RichText). An editable page in WebView2 with spelling checked; pasting brings the words and their basic formatting
/// without the source's fonts and colours; web addresses you type become links. Its HTML is what's sent, tidied to
/// Gmail's style (a <div> per line, <b> <i> <u> <a>, lists).
public sealed class RichEditor
{
    public sealed record FormatState(bool Bold, bool Italic, bool Underline, string? List);
    public sealed record Content(string Html, string Text, List<string> Links);

    public WebView2 View { get; } = new() { MinHeight = 60, DefaultBackgroundColor = Colors.Transparent };
    public Content Current { get; private set; } = new("", "", []);

    /// What you wrote changed (Current has it).
    public event Action? Changed;
    public event Action<FormatState>? StateChanged;
    /// Ctrl+Enter, Ctrl+Shift+Enter, Esc, Ctrl+K (with the link already under the cursor, if any).
    public event Action? SendRequested, LaterRequested, EscapeRequested;
    public event Action<string?>? LinkRequested;

    readonly string background;
    bool ready, closed, focusWhenReady;
    string? pending;

    /// `dark`: light text; `background`: the colour behind it (#rrggbb).
    public RichEditor(bool dark, string background)
    {
        this.background = background;
        _ = SetUpAsync(dark);
    }

    async Task SetUpAsync(bool dark)
    {
        try
        {
            await View.EnsureCoreWebView2Async(await HtmlMessage.Environment());
        }
        catch { return; }
        if (closed) return;
        var web = View.CoreWebView2;
        web.Settings.AreDevToolsEnabled = false;
        web.Settings.IsStatusBarEnabled = false;
        web.Settings.IsZoomControlEnabled = false;
        web.Settings.AreBrowserAcceleratorKeysEnabled = false;
        web.Settings.IsGeneralAutofillEnabled = false;
        web.Settings.IsPasswordAutosaveEnabled = false;
        web.Settings.IsWebMessageEnabled = true;
        // Nothing loads from anywhere, and the page never goes anywhere (a dropped file, a clicked link).
        web.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All);
        web.WebResourceRequested += (_, e) => e.Response = web.Environment.CreateWebResourceResponse(null, 403, "Blocked", "");
        web.NavigationStarting += (_, e) => { if (!e.Uri.StartsWith("data:")) e.Cancel = true; };
        web.NewWindowRequested += (_, e) => e.Handled = true;
        // The right-click menu keeps spelling, cut, copy and paste; not Back, Reload, Save, Print or Inspect.
        web.ContextMenuRequested += (_, e) =>
        {
            string[] dropped = ["back", "forward", "reload", "saveAs", "print", "createQrCode", "inspectElement", "share", "webCapture",
                "openLinkInNewWindow", "copyLinkToHighlight", "readAloud", "translate", "other"];
            for (var i = e.MenuItems.Count - 1; i >= 0; i--)
                if (dropped.Contains(e.MenuItems[i].Name)) e.MenuItems.RemoveAt(i);
        };
        web.WebMessageReceived += (_, e) => Received(e.WebMessageAsJson);
        await web.AddScriptToExecuteOnDocumentCreatedAsync(Script);
        web.NavigationCompleted += (_, _) =>
        {
            ready = true;
            if (pending != null) { Set(pending); pending = null; }
            if (focusWhenReady) Focus();
        };
        web.NavigateToString(Page(dark));
    }

    string Page(bool dark) => $$"""
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>
          html, body { margin: 0; height: 100%; background: {{background}}; }
          #ed { box-sizing: border-box; min-height: 100%; padding: 4px 5px 12px; outline: none;
                font: {{Theme.Size(14).ToString(System.Globalization.CultureInfo.InvariantCulture)}}px/1.55 "Segoe UI Variable Text", "Segoe UI", sans-serif; color: {{(dark ? "#f2f2f2" : "#1c1c1e")}};
                word-wrap: break-word; overflow-wrap: anywhere; }
          #ed a { color: {{(dark ? "#6fa8ff" : "#2a6fe8")}}; }
          #ed ul, #ed ol { margin: 4px 0; padding-left: 22px; }
          ::-webkit-scrollbar { width: 8px; } ::-webkit-scrollbar-thumb { background: rgba(127,127,127,.35); border-radius: 4px; }
        </style></head><body><div id="ed" contenteditable="true" spellcheck="true"></div></body></html>
        """;

    /// Puts what you wrote in (a draft reopened, a reply popped out).
    public void Set(string html)
    {
        Current = Current with { Html = html };
        if (!ready) { pending = html; return; }
        _ = View.CoreWebView2.ExecuteScriptAsync($"dew.set({JsonSerializer.Serialize(html)})");
    }

    /// Reads what's there now (before sending or saving, so the last few keystrokes aren't missed).
    public async Task<Content> FlushAsync()
    {
        if (!ready || closed) return Current;
        try
        {
            var json = await View.CoreWebView2.ExecuteScriptAsync("JSON.stringify(dew.get())");
            if (JsonSerializer.Deserialize<string>(json) is { } inner) Current = Parse(inner) ?? Current;
        }
        catch { }
        return Current;
    }

    public void Command(string name, string? value = null)
    {
        if (!ready) return;
        View.Focus(FocusState.Programmatic);
        _ = View.CoreWebView2.ExecuteScriptAsync($"dew.cmd({JsonSerializer.Serialize(name)}, {JsonSerializer.Serialize(value)})");
    }

    public void Focus()
    {
        if (!ready) { focusWhenReady = true; return; }
        View.Focus(FocusState.Programmatic);
        _ = View.CoreWebView2.ExecuteScriptAsync("dew.focus()");
    }

    public void Close()
    {
        closed = true;
        try { View.Close(); } catch { }
    }

    void Received(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            switch (root.GetProperty("kind").GetString())
            {
                case "changed":
                    if (Parse(root.GetRawText()) is { } content) { Current = content; Changed?.Invoke(); }
                    break;
                case "state":
                    StateChanged?.Invoke(new FormatState(root.GetProperty("bold").GetBoolean(), root.GetProperty("italic").GetBoolean(),
                        root.GetProperty("underline").GetBoolean(), root.TryGetProperty("list", out var list) ? list.GetString() : null));
                    break;
                case "send": SendRequested?.Invoke(); break;
                case "later": LaterRequested?.Invoke(); break;
                case "escape": EscapeRequested?.Invoke(); break;
                case "link": LinkRequested?.Invoke(root.TryGetProperty("url", out var url) ? url.GetString() : null); break;
            }
        }
        catch { }
    }

    static Content? Parse(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var r = doc.RootElement;
            return new Content(r.GetProperty("html").GetString() ?? "", r.GetProperty("text").GetString() ?? "",
                r.GetProperty("links").EnumerateArray().Select(l => l.GetString() ?? "").Where(l => l.Length > 0).ToList());
        }
        catch { return null; }
    }

    /// The editor's own code (run by Dew Mail, not part of the page).
    const string Script = """
        (function () {
          var post = function (m) { try { window.chrome.webview.postMessage(m); } catch (e) {} };
          var URL_RE = /\b(?:https?:\/\/|www\.)[^\s<>"']*[^\s<>"'.,;:!?)\]]/gi;
          var BLOCK = { DIV: 1, P: 1, H1: 1, H2: 1, H3: 1, H4: 1, H5: 1, H6: 1, BLOCKQUOTE: 1, PRE: 1, SECTION: 1, ARTICLE: 1, TABLE: 1, TR: 1 };
          var esc = function (s) { return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'); };
          var attr = function (s) { return esc(s).replace(/"/g, '&quot;'); };
          var okHref = function (h) { return /^(https?:|mailto:)/i.test(h || ''); };

          // The tidy HTML (only what an email needs), its plain text, and its links.
          function tidy(root) {
            var links = [], seen = {};
            var addLink = function (u) { if (/^https?:/i.test(u) && !seen[u]) { seen[u] = 1; links.push(u); } };
            var text = '';
            var nl = function () { if (text && !/\n$/.test(text)) { text += '\n'; } };
            function inline(node, inLink) {
              var out = '';
              node.childNodes.forEach(function (n) {
                if (n.nodeType === 3) {
                  var s = n.nodeValue.replace(/ /g, ' ');
                  if (inLink) { out += esc(s); text += s; return; }
                  var last = 0, m; URL_RE.lastIndex = 0;
                  while ((m = URL_RE.exec(s))) {
                    out += esc(s.slice(last, m.index));
                    var href = (/^www\./i.test(m[0]) ? 'https://' : '') + m[0];
                    addLink(href);
                    out += '<a href="' + attr(href) + '">' + esc(m[0]) + '</a>';
                    last = m.index + m[0].length;
                  }
                  out += esc(s.slice(last)); text += s;
                  return;
                }
                if (n.nodeType !== 1) { return; }
                var t = n.tagName;
                if (t === 'BR') { out += '<br>'; text += '\n'; return; }
                if (t === 'STYLE' || t === 'SCRIPT' || t === 'TITLE' || t === 'HEAD' || t === 'IMG') { return; }
                if (BLOCK[t] || t === 'UL' || t === 'OL' || t === 'LI') { out += inline(n, inLink) + '<br>'; text += '\n'; return; }
                var inner = inline(n, inLink || t === 'A');
                if (t === 'B' || t === 'STRONG') { out += '<b>' + inner + '</b>'; }
                else if (t === 'I' || t === 'EM') { out += '<i>' + inner + '</i>'; }
                else if (t === 'U') { out += '<u>' + inner + '</u>'; }
                else if (t === 'A' && okHref(n.getAttribute('href'))) {
                  var h = n.getAttribute('href'); addLink(h);
                  var words = n.textContent;
                  if (words !== h && !/^mailto:/i.test(h)) { text += ' <' + h + '>'; }
                  out += '<a href="' + attr(h) + '">' + inner + '</a>';
                } else { out += inner; }
              });
              return out;
            }
            // A run of inline content as one <div> line; blocks and lists as themselves.
            function block(node, depth) {
              depth = depth || 0;
              var t = node.tagName;
              if (t === 'UL' || t === 'OL') {
                var style = t === 'UL' ? ['disc', 'circle', 'square'][depth % 3] : 'decimal';
                var out = '<' + t.toLowerCase() + ' style="margin:' + (depth === 0 ? 4 : 0) + 'px 0;padding-left:22px;list-style-type:' + style + '">';
                var number = 0;
                node.childNodes.forEach(function (li) {
                  if (li.nodeType !== 1) { return; }
                  if (li.tagName === 'UL' || li.tagName === 'OL') { out += block(li, depth + 1); return; }
                  nl(); number++;
                  text += new Array(depth + 1).join('    ') + (t === 'UL' ? '• ' : number + '. ');
                  out += '<li>' + children(li, depth + 1, true) + '</li>';
                });
                nl();
                return out + '</' + t.toLowerCase() + '>';
              }
              nl();
              var inner = children(node, depth, false);
              nl();
              return inner;
            }
            function children(node, depth, inItem) {
              var out = '', run = document.createElement('span');
              var flush = function () {
                if (!run.childNodes.length) { return; }
                var html = inline(run, false);
                out += inItem ? html : (html.replace(/<br>$/, '') === '' ? '<div><br></div>' : '<div>' + html + '</div>');
                run = document.createElement('span');
                if (!inItem) { nl(); }
              };
              Array.prototype.slice.call(node.childNodes).forEach(function (n) {
                var t = n.nodeType === 1 ? n.tagName : '';
                if (t === 'UL' || t === 'OL') { flush(); out += block(n, inItem ? depth : 0); }
                else if (BLOCK[t]) { flush(); out += block(n, depth); }
                else { run.appendChild(n.cloneNode(true)); }
              });
              flush();
              return out;
            }
            var html = children(root, 0, false);
            return { html: html, text: text.replace(/\n+$/, ''), links: links };
          }

          var ed, saved = null, timer = null;
          function content() { return tidy(ed); }
          function changed() {
            clearTimeout(timer);
            timer = setTimeout(function () { var c = content(); c.kind = 'changed'; post(c); }, 250);
          }
          function state() {
            var list = document.queryCommandState('insertUnorderedList') ? 'bullet' : document.queryCommandState('insertOrderedList') ? 'number' : null;
            post({ kind: 'state', bold: document.queryCommandState('bold'), italic: document.queryCommandState('italic'),
                   underline: document.queryCommandState('underline'), list: list });
          }
          function save() {
            var s = window.getSelection();
            if (s.rangeCount && ed.contains(s.anchorNode)) { saved = s.getRangeAt(0).cloneRange(); }
          }
          function restore() {
            ed.focus();
            if (saved) { var s = window.getSelection(); s.removeAllRanges(); s.addRange(saved); }
          }
          function linkHere() {
            var n = window.getSelection().anchorNode;
            while (n && n !== ed) { if (n.tagName === 'A') { return n.getAttribute('href'); } n = n.parentNode; }
            return null;
          }
          function command(name, value) {
            restore();
            if (name === 'link') {
              if (!value) { document.execCommand('unlink'); }
              else {
                if (!/^(https?:|mailto:)/i.test(value)) { value = (value.indexOf('@') > 0 && value.indexOf('/') < 0 ? 'mailto:' : 'https://') + value; }
                if (window.getSelection().isCollapsed && !linkHere()) {
                  document.execCommand('insertHTML', false, '<a href="' + attr(value) + '">' + esc(value.replace(/^mailto:/i, '')) + '</a>');
                } else { document.execCommand('createLink', false, value); }
              }
            } else if (name === 'clear') { document.execCommand('removeFormat'); document.execCommand('unlink'); }
            else if (name === 'bullet') { document.execCommand('insertUnorderedList'); }
            else if (name === 'number') { document.execCommand('insertOrderedList'); }
            else { document.execCommand(name); }
            save(); state(); changed();
          }

          document.addEventListener('DOMContentLoaded', function () {
            ed = document.getElementById('ed');
            document.execCommand('defaultParagraphSeparator', false, 'div');
            document.execCommand('styleWithCSS', false, false);
            ed.addEventListener('input', changed);
            document.addEventListener('selectionchange', function () { save(); state(); });
            // Pasting: the words and their basic formatting, without the source's fonts and colours.
            ed.addEventListener('paste', function (e) {
              e.preventDefault();
              var html = e.clipboardData.getData('text/html');
              if (html) {
                var doc = new DOMParser().parseFromString(html, 'text/html');
                document.execCommand('insertHTML', false, tidy(doc.body).html);
              } else {
                document.execCommand('insertText', false, e.clipboardData.getData('text/plain'));
              }
            });
            // Files dropped on the words would open them here: they're for attaching (drop them on the rest of the window).
            document.addEventListener('dragover', function (e) { if (e.dataTransfer.types.indexOf('Files') >= 0) { e.preventDefault(); e.dataTransfer.dropEffect = 'none'; } });
            document.addEventListener('drop', function (e) { if (e.dataTransfer.files.length) { e.preventDefault(); } });
            ed.addEventListener('keydown', function (e) {
              var mod = e.ctrlKey || e.metaKey;
              if (mod && e.key === 'Enter') { e.preventDefault(); post({ kind: e.shiftKey ? 'later' : 'send' }); }
              else if (e.key === 'Escape') { e.preventDefault(); post({ kind: 'escape' }); }
              else if (mod && (e.key === 'k' || e.key === 'K')) { e.preventDefault(); save(); post({ kind: 'link', url: linkHere() }); }
              else if (mod && e.shiftKey && (e.code === 'Digit8' || e.keyCode === 56)) { e.preventDefault(); command('bullet'); }
              else if (mod && e.shiftKey && (e.code === 'Digit7' || e.keyCode === 55)) { e.preventDefault(); command('number'); }
              else if (mod && e.key === '\\') { e.preventDefault(); command('clear'); }
              else if (e.key === 'Tab' && (document.queryCommandState('insertUnorderedList') || document.queryCommandState('insertOrderedList'))) {
                e.preventDefault(); command(e.shiftKey ? 'outdent' : 'indent');
              }
            });
          });

          window.dew = {
            set: function (html) {
              var doc = new DOMParser().parseFromString(html || '', 'text/html');
              ed.innerHTML = tidy(doc.body).html;
              state();
            },
            get: content,
            cmd: command,
            focus: function () {
              ed.focus();
              if (!saved) { var r = document.createRange(); r.setStart(ed, 0); r.collapse(true); var s = window.getSelection(); s.removeAllRanges(); s.addRange(r); }
              else { restore(); }
            }
          };
        })();
        """;
}
