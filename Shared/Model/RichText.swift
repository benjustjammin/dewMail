import Foundation
#if os(macOS)
import AppKit
typealias PlatformFont = NSFont
#else
import UIKit
typealias PlatformFont = UIFont
#endif

/// Formatting for what you write: bold, italic, underline, links, and bulleted or numbered lists, and turning it into
/// the HTML that's sent. Lists are kept as visible markers at the start of a line ("• ", "1. "), which every text view
/// shows the same way and which become proper <ul>/<ol> lists in the email.
enum RichText {
    static let fontSize: CGFloat = {
        #if os(macOS)
        13.5
        #else
        16
        #endif
    }()

    static var baseFont: PlatformFont { .systemFont(ofSize: (fontSize * TextScale.current).rounded()) }

    /// What new text starts with (no colour is stored, so it follows light and dark mode and isn't sent).
    static var baseAttributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        #if os(macOS)
        return [.font: baseFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        #else
        return [.font: baseFont, .foregroundColor: UIColor.label, .paragraphStyle: style]
        #endif
    }

    // MARK: Fonts

    static func isBold(_ font: PlatformFont?) -> Bool {
        #if os(macOS)
        font?.fontDescriptor.symbolicTraits.contains(.bold) ?? false
        #else
        font?.fontDescriptor.symbolicTraits.contains(.traitBold) ?? false
        #endif
    }

    static func isItalic(_ font: PlatformFont?) -> Bool {
        #if os(macOS)
        font?.fontDescriptor.symbolicTraits.contains(.italic) ?? false
        #else
        font?.fontDescriptor.symbolicTraits.contains(.traitItalic) ?? false
        #endif
    }

    static func font(_ font: PlatformFont?, bold: Bool? = nil, italic: Bool? = nil) -> PlatformFont {
        let font = font ?? baseFont
        #if os(macOS)
        var traits = font.fontDescriptor.symbolicTraits
        if let bold { if bold { traits.insert(.bold) } else { traits.remove(.bold) } }
        if let italic { if italic { traits.insert(.italic) } else { traits.remove(.italic) } }
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
        #else
        var traits = font.fontDescriptor.symbolicTraits
        if let bold { if bold { traits.insert(.traitBold) } else { traits.remove(.traitBold) } }
        if let italic { if italic { traits.insert(.traitItalic) } else { traits.remove(.traitItalic) } }
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
        #endif
    }

    // MARK: Editing (on the text view's storage)

    enum Style { case bold, italic, underline }

    /// Whether the whole range has a style (so the button turns it off), or the typing attributes do if nothing's selected.
    static func has(_ style: Style, in text: NSAttributedString, range: NSRange, typing: [NSAttributedString.Key: Any]) -> Bool {
        func check(_ attributes: [NSAttributedString.Key: Any]) -> Bool {
            switch style {
            case .bold: isBold(attributes[.font] as? PlatformFont)
            case .italic: isItalic(attributes[.font] as? PlatformFont)
            case .underline: (attributes[.underlineStyle] as? Int ?? 0) != 0
            }
        }
        guard range.length > 0 else { return check(typing) }
        var all = true
        text.enumerateAttributes(in: range) { attributes, _, stop in
            if !check(attributes) { all = false; stop.pointee = true }
        }
        return all
    }

    /// Turns a style on or off across a range.
    static func set(_ style: Style, on: Bool, in storage: NSMutableAttributedString, range: NSRange) {
        guard range.length > 0 else { return }
        storage.beginEditing()
        switch style {
        case .underline:
            if on { storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
            else { storage.removeAttribute(.underlineStyle, range: range) }
        case .bold, .italic:
            storage.enumerateAttribute(.font, in: range) { value, part, _ in
                let font = font(value as? PlatformFont, bold: style == .bold ? on : nil, italic: style == .italic ? on : nil)
                storage.addAttribute(.font, value: font, range: part)
            }
        }
        storage.endEditing()
    }

    static func set(_ style: Style, on: Bool, typing: inout [NSAttributedString.Key: Any]) {
        switch style {
        case .underline: typing[.underlineStyle] = on ? NSUnderlineStyle.single.rawValue : nil
        case .bold, .italic:
            typing[.font] = font(typing[.font] as? PlatformFont, bold: style == .bold ? on : nil, italic: style == .italic ? on : nil)
        }
    }

    /// Back to plain text (keeps the words and the list markers).
    static func clear(in storage: NSMutableAttributedString, range: NSRange) {
        guard range.length > 0 else { return }
        storage.beginEditing()
        storage.setAttributes(baseAttributes, range: range)
        storage.endEditing()
    }

    // MARK: Lists

    enum ListKind { case bullet, number }
    static let bullet = "• "
    /// Sub-points are tabbed in, with their own bullet at each level (as in Gmail and Notes).
    private static let bullets = ["•", "◦", "▪"]
    static func bullet(depth: Int) -> String { bullets[depth % bullets.count] + " " }
    private static let markerPattern = try! NSRegularExpression(pattern: #"^(\t*)(?:([•◦▪]) |(\d{1,3})\. )"#)

    /// Lines in a list hang: wrapped lines line up with the words after the bullet or number, not under it, and each
    /// level is a step further in. Applied to the paragraphs an edit touched (the text view's storage calls this).
    static func styleLists(in storage: NSTextStorage, around edited: NSRange) {
        let string = storage.string as NSString
        guard string.length > 0 else { return }
        let start = min(edited.location, string.length - 1)
        let span = string.paragraphRange(for: NSRange(location: start, length: min(edited.length, string.length - start)))
        string.enumerateSubstrings(in: span, options: [.byParagraphs, .substringNotRequired]) { _, line, enclosing, _ in
            guard enclosing.length > 0 else { return }
            let current = storage.attribute(.paragraphStyle, at: enclosing.location, effectiveRange: nil) as? NSParagraphStyle
            let wanted = listStyle(for: string.substring(with: line),
                                   font: storage.attribute(.font, at: enclosing.location, effectiveRange: nil) as? PlatformFont ?? baseFont,
                                   base: current)
            if current != wanted { storage.addAttribute(.paragraphStyle, value: wanted, range: enclosing) }
        }
    }

    /// A paragraph's style: hanging, with tab stops a step apart, in a list; plain otherwise (its line spacing kept).
    private static func listStyle(for line: String, font: PlatformFont, base: NSParagraphStyle?) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = base?.lineSpacing ?? 3
        guard let found = marker(of: line) else { return style }
        let step = (font.pointSize * 1.6).rounded()
        let words = (line as NSString).substring(with: NSRange(location: found.depth, length: found.length - found.depth))
        let markerWidth = NSAttributedString(string: words, attributes: [.font: font]).size().width
        style.defaultTabInterval = step
        style.tabStops = (0..<max(found.depth, 1)).map { NSTextTab(textAlignment: .left, location: CGFloat($0 + 1) * step) }
        style.firstLineHeadIndent = 0                                 // the tabs take it to its level
        style.headIndent = CGFloat(found.depth) * step + markerWidth.rounded(.up)
        return style
    }

    /// The list marker a line starts with, if any: its kind, length (tabs included), level and number.
    static func marker(of line: String) -> (kind: ListKind, length: Int, depth: Int, number: Int)? {
        guard let match = markerPattern.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return nil }
        let depth = match.range(at: 1).length
        if match.range(at: 2).location != NSNotFound { return (.bullet, match.range.length, depth, 0) }
        let number = Int((line as NSString).substring(with: match.range(at: 3))) ?? 1
        return (.number, match.range.length, depth, number)
    }

    /// A marker for a line at this level: a bullet, or the number after the last one at its level above it.
    static func markerText(_ kind: ListKind, depth: Int, in string: NSString, before location: Int) -> String {
        let tabs = String(repeating: "\t", count: depth)
        guard kind == .number else { return tabs + bullet(depth: depth) }
        var number = 1
        var position = location
        while position > 0 {
            let line = string.paragraphRange(for: NSRange(location: position - 1, length: 0))
            guard let found = marker(of: string.substring(with: line)), found.depth >= depth else { break }
            if found.depth == depth {
                if found.kind == .number { number = found.number + 1 }
                break
            }
            position = line.location
        }
        return tabs + "\(number). "
    }

    /// Tab (deeper) or Shift-Tab (shallower) on the list items in the selection. Returns the new selection, or nil
    /// if the selection isn't in a list.
    static func indent(_ deeper: Bool, in storage: NSMutableAttributedString, selection: NSRange) -> NSRange? {
        let string = storage.string as NSString
        var paragraphs: [NSRange] = []
        string.enumerateSubstrings(in: string.paragraphRange(for: selection), options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
            paragraphs.append(range)
        }
        if paragraphs.isEmpty { paragraphs = [string.paragraphRange(for: selection)] }
        guard paragraphs.contains(where: { marker(of: string.substring(with: $0)) != nil }) else { return nil }
        var shift = 0, cursorShift = 0
        storage.beginEditing()
        for original in paragraphs {
            let range = NSRange(location: original.location + shift, length: original.length)
            let current = storage.string as NSString
            guard let found = marker(of: current.substring(with: range)) else { continue }
            let depth = deeper ? min(found.depth + 1, 6) : max(found.depth - 1, 0)
            guard depth != found.depth else { continue }
            let text = markerText(found.kind, depth: depth, in: current, before: range.location)
            storage.replaceCharacters(in: NSRange(location: range.location, length: found.length),
                                      with: NSAttributedString(string: text, attributes: baseAttributes))
            let change = (text as NSString).length - found.length
            if original.location <= selection.location { cursorShift += change }
            shift += change
        }
        storage.endEditing()
        let after = NSRange(location: max(selection.location + cursorShift, 0), length: selection.length > 0 ? max(selection.length + shift - cursorShift, 0) : 0)
        return renumber(storage, around: after)
    }

    /// Numbers the list around a place 1, 2, 3… at each level, as the email will show them. Returns `selection`
    /// moved for any change in the numbers' length before it.
    @discardableResult
    static func renumber(_ storage: NSMutableAttributedString, around selection: NSRange) -> NSRange {
        let string = storage.string as NSString
        guard string.length > 0 else { return selection }
        // The run of list lines around the place.
        var start = string.paragraphRange(for: NSRange(location: min(selection.location, string.length), length: 0)).location
        while start > 0 {
            let previous = string.paragraphRange(for: NSRange(location: start - 1, length: 0))
            guard marker(of: string.substring(with: previous)) != nil else { break }
            start = previous.location
        }
        var counts: [Int] = []
        var position = start
        var moved = selection
        storage.beginEditing()
        while position < storage.length {
            let current = storage.string as NSString
            let line = current.paragraphRange(for: NSRange(location: position, length: 0))
            guard let found = marker(of: current.substring(with: line)) else { break }
            counts = Array(counts.prefix(found.depth + 1))
            while counts.count < found.depth + 1 { counts.append(0) }
            var length = line.length
            if found.kind == .number {
                counts[found.depth] += 1
                if found.number != counts[found.depth] {
                    let text = String(repeating: "\t", count: found.depth) + "\(counts[found.depth]). "
                    storage.replaceCharacters(in: NSRange(location: line.location, length: found.length),
                                              with: NSAttributedString(string: text, attributes: baseAttributes))
                    let change = (text as NSString).length - found.length
                    if line.location < moved.location { moved.location += change }
                    length += change
                }
            } else {
                counts[found.depth] = 0
            }
            position = line.location + length
        }
        storage.endEditing()
        return moved
    }

    /// Makes the selected lines a list, or plain lines again if they already are that kind of list.
    /// Returns the new selection.
    static func toggleList(_ kind: ListKind, in storage: NSMutableAttributedString, selection: NSRange) -> NSRange {
        let string = storage.string as NSString
        let lines = string.paragraphRange(for: selection)
        var paragraphs: [NSRange] = []
        string.enumerateSubstrings(in: lines, options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in paragraphs.append(range) }
        if paragraphs.isEmpty { paragraphs = [NSRange(location: lines.location, length: 0)] }
        let removing = paragraphs.allSatisfy { marker(of: string.substring(with: $0))?.kind == kind }
        storage.beginEditing()
        var shift = 0
        for (index, original) in paragraphs.enumerated() {
            let range = NSRange(location: original.location + shift, length: original.length)
            let line = (storage.string as NSString).substring(with: range)
            let existing = marker(of: line)
            if let existing {
                storage.deleteCharacters(in: NSRange(location: range.location, length: existing.length))
                shift -= existing.length
            }
            if !removing {
                let depth = existing?.depth ?? 0
                let text = String(repeating: "\t", count: depth) + (kind == .bullet ? bullet(depth: depth) : "\(index + 1). ")
                storage.insert(NSAttributedString(string: text, attributes: baseAttributes), at: range.location)   // markers stay plain
                shift += (text as NSString).length
            }
        }
        storage.endEditing()
        let end = paragraphs.last.map { $0.location + $0.length + shift } ?? selection.location
        return NSRange(location: min(end, storage.length), length: 0)
    }

    /// Return inside a list: the next item gets the next marker; Return on an empty item ends the list. Returns the
    /// text to insert and how many characters before the cursor to remove first, or nil for an ordinary new line.
    static func newline(in string: String, at location: Int) -> (remove: Int, insert: String)? {
        let text = string as NSString
        let line = text.substring(with: text.paragraphRange(for: NSRange(location: location, length: 0)))
            .trimmingCharacters(in: .newlines)
        guard let current = marker(of: line) else { return nil }
        let tabs = String(repeating: "\t", count: current.depth)
        if (line as NSString).length <= current.length {
            // An empty item: a sub-point steps back out a level; at the top, the list ends.
            guard current.depth > 0 else { return (current.length, "") }
            let start = text.paragraphRange(for: NSRange(location: location, length: 0)).location
            return (current.length, markerText(current.kind, depth: current.depth - 1, in: text, before: start))
        }
        switch current.kind {
        case .bullet: return (0, "\n" + tabs + bullet(depth: current.depth))
        case .number: return (0, "\n" + tabs + "\(current.number + 1). ")
        }
    }

    // MARK: Sending

    /// The plain-text copy: the words, with each added link's address after it.
    static func plain(_ text: NSAttributedString) -> String {
        var out = ""
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            let words = (text.string as NSString).substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
            out += words
            if let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:)), url.absoluteString != words {
                out += " <\(url.absoluteString.replacingOccurrences(of: "mailto:", with: ""))>"
            }
        }
        return out
    }

    /// The pictures placed in it, in order (each goes in the email once).
    static func pictures(in text: NSAttributedString) -> [InlinePicture] {
        var found: [InlinePicture] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let picture = value as? InlinePicture, !found.contains(where: { $0 === picture }) { found.append(picture) }
        }
        return found
    }

    /// The links you added (and web addresses you typed), in order, once each: what read tracking routes.
    static func links(in text: NSAttributedString) -> [URL] {
        var seen = Set<URL>()
        var found: [URL] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
            if let url, url.scheme == "http" || url.scheme == "https", seen.insert(url).inserted { found.append(url) }
        }
        for url in Tracker.links(in: text.string) where seen.insert(url).inserted { found.append(url) }
        return found
    }

    /// The email's HTML, Gmail-style: a <div> per line, lists as <ul>/<ol>, and <b>, <i>, <u>, <a> for formatting.
    /// Web addresses typed without a link become links. `link` maps each address to where it should point (tracking).
    static func html(_ text: NSAttributedString, link: @escaping (URL) -> String = { $0.absoluteString }) -> String {
        let string = text.string as NSString
        var out = ""
        // Open lists, outermost first; a sub-list goes inside the item above it, which stays open until it's done.
        var open: [ListKind] = []
        func closeOne() {
            out += "</li>" + (open.removeLast() == .bullet ? "</ul>" : "</ol>")
        }
        func closeList() { while !open.isEmpty { closeOne() } }
        func openOne(_ kind: ListKind) {
            let depth = open.count
            let style = kind == .bullet ? ["disc", "circle", "square"][depth % 3] : "decimal"   // numbers as in the editor
            out += (kind == .bullet ? "<ul" : "<ol") + " style=\"margin:\(depth == 0 ? 4 : 0)px 0;padding-left:22px;list-style-type:\(style)\">"
            open.append(kind)
        }
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { line, range, _, _ in
            let line = line ?? ""
            if let marker = marker(of: line) {
                while open.count > marker.depth + 1 { closeOne() }
                if open.count == marker.depth + 1 {
                    if open.last == marker.kind { out += "</li>" } else { closeOne() }
                }
                while open.count < marker.depth + 1 { openOne(marker.kind) }
                let content = NSRange(location: range.location + marker.length, length: range.length - marker.length)
                out += "<li>" + inline(text.attributedSubstring(from: content), link: link)
            } else {
                closeList()
                out += range.length == 0 ? "<div><br></div>" : "<div>" + inline(text.attributedSubstring(from: range), link: link) + "</div>"
            }
        }
        // A trailing empty line isn't reported as a paragraph.
        if string.length > 0, string.hasSuffix("\n") { closeList(); out += "<div><br></div>" }
        closeList()
        return out
    }

    private static func inline(_ text: NSAttributedString, link: (URL) -> String) -> String {
        var out = ""
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            if let picture = attributes[.attachment] as? InlinePicture {
                out += "<img src=\"cid:\(escape(picture.pictureID))\" width=\"\(Int(picture.width))\" height=\"\(Int(picture.height))\" "
                    + "style=\"max-width:100%;height:auto\" alt=\"\">"
                return
            }
            let words = (text.string as NSString).substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
            var piece: String
            let url = (attributes[.link] as? URL) ?? (attributes[.link] as? String).flatMap(URL.init(string:))
            if let url {
                piece = "<a href=\"\(escape(link(url)))\">\(escape(words))</a>"
            } else {
                piece = autolink(words, link: link)
            }
            let font = attributes[.font] as? PlatformFont
            if (attributes[.underlineStyle] as? Int ?? 0) != 0 { piece = "<u>\(piece)</u>" }
            if isItalic(font) { piece = "<i>\(piece)</i>" }
            if isBold(font) { piece = "<b>\(piece)</b>" }
            out += piece
        }
        return out
    }

    /// Escapes text, turning any web addresses in it into links (matched where they sit, so "example.com/a" works
    /// as well as "https://…").
    private static func autolink(_ words: String, link: (URL) -> String) -> String {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return escape(words) }
        let text = words as NSString
        var out = "", last = 0
        for match in detector.matches(in: words, range: NSRange(location: 0, length: text.length)) {
            guard let url = match.url, url.scheme == "http" || url.scheme == "https" else { continue }
            out += escape(text.substring(with: NSRange(location: last, length: match.range.location - last)))
            out += "<a href=\"\(escape(link(url)))\">\(escape(text.substring(with: match.range)))</a>"
            last = match.range.location + match.range.length
        }
        return out + escape(text.substring(from: last))
    }

    // MARK: Reopening drafts

    /// Turns HTML written by `html(_:)` (divs, br, b, i, u, a, ul/ol/li) back into formatted text, for reopening a
    /// draft. Anything else is treated as plain words.
    static func attributed(fromHTML html: String, pictures: [String: (data: Data, type: String)] = [:]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var bold = 0, italic = 0, underline = 0
        var links: [URL?] = []
        var lists: [(kind: ListKind, count: Int)] = []
        func atLineStart() -> Bool { out.length == 0 || out.string.hasSuffix("\n") }
        func append(_ text: String) {
            var attributes = baseAttributes
            attributes[.font] = font(baseFont, bold: bold > 0, italic: italic > 0)
            if underline > 0 { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if let link = links.last ?? nil { attributes[.link] = link }
            out.append(NSAttributedString(string: text, attributes: attributes))
        }
        let tag = try! NSRegularExpression(pattern: #"<(/?)([a-zA-Z0-9]+)([^>]*)>"#)
        let source = html as NSString
        var last = 0
        for match in tag.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            let text = source.substring(with: NSRange(location: last, length: match.range.location - last))
            if !text.isEmpty { append(decode(text)) }
            last = match.range.location + match.range.length
            let closing = source.substring(with: match.range(at: 1)) == "/"
            let name = source.substring(with: match.range(at: 2)).lowercased()
            let rest = source.substring(with: match.range(at: 3))
            switch (name, closing) {
            case ("b", _), ("strong", _): bold += closing ? -1 : 1
            case ("i", _), ("em", _): italic += closing ? -1 : 1
            case ("u", _): underline += closing ? -1 : 1
            case ("a", false):
                let href = rest.range(of: #"href="([^"]*)""#, options: .regularExpression)
                    .map { String(rest[$0].dropFirst(6).dropLast()) }
                links.append(href.flatMap { URL(string: decode($0)) })
            case ("a", true): _ = links.popLast()
            case ("br", _): append("\n")
            case ("img", false):
                // A picture of ours (cid:…), with the width it had.
                func value(_ name: String) -> String? {
                    rest.range(of: name + #"="([^"]*)""#, options: .regularExpression).map { String(rest[$0].dropFirst(name.count + 2).dropLast()) }
                }
                if let source = value("src"), source.hasPrefix("cid:"), let file = pictures[decode(String(source.dropFirst(4)))],
                   let picture = InlinePicture.reopened(data: file.data, type: file.type, id: decode(String(source.dropFirst(4))),
                                                        width: value("width").flatMap(Double.init).map { CGFloat($0) }) {
                    var attributes = baseAttributes
                    attributes[.attachment] = picture
                    out.append(NSAttributedString(string: "\u{FFFC}", attributes: attributes))
                }
            case ("div", false), ("p", false): if !atLineStart() { append("\n") }
            case ("div", true), ("p", true): if !atLineStart() { append("\n") }
            case ("ul", false): lists.append((.bullet, 0))
            case ("ol", false): lists.append((.number, 0))
            case ("ul", true), ("ol", true): _ = lists.popLast()
            case ("li", false):
                if !atLineStart() { append("\n") }
                if var list = lists.popLast() {
                    list.count += 1
                    lists.append(list)
                    let saved = (bold, italic, underline)
                    (bold, italic, underline) = (0, 0, 0)
                    let depth = lists.count - 1
                    append(String(repeating: "\t", count: depth) + (list.kind == .bullet ? bullet(depth: depth) : "\(list.count). "))
                    (bold, italic, underline) = saved
                }
            case ("li", true): if !atLineStart() { append("\n") }
            default: break
            }
        }
        if last < source.length { append(decode(source.substring(from: last))) }
        while out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }

    private static func decode(_ text: String) -> String { GmailAPI.decodeEntities(text) }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
