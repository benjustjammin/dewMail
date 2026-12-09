import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
typealias PlatformTextView = NSTextView
#else
import UIKit
import PhotosUI
typealias PlatformTextView = UITextView
#endif

/// The formatting bar's link to the text view: applies bold, italic, underline, lists, links and "clear", and keeps
/// the bar's buttons showing what's at the cursor.
@MainActor @Observable
final class RichTextController {
    private(set) var bold = false
    private(set) var italic = false
    private(set) var underline = false
    private(set) var list: RichText.ListKind?
    /// The link prompt (Add Link): what to show in it, and the text it applies to.
    var askingLink = false
    /// Choosing a picture to put in (Photos on the iPhone, a file on the Mac).
    var choosingPicture = false
    var linkAddress = ""
    @ObservationIgnored private var linkRange = NSRange(location: 0, length: 0)
    @ObservationIgnored weak var view: PlatformTextView?
    /// Tells the editor its text changed (programmatic edits don't always say so themselves).
    @ObservationIgnored var changed: () -> Void = {}

    // MARK: The view's text, selection and typing style (the same on both platforms)

    private var storage: NSTextStorage? {
        #if os(macOS)
        view?.textStorage
        #else
        view?.textStorage
        #endif
    }

    private var selection: NSRange {
        get {
            #if os(macOS)
            view?.selectedRange() ?? NSRange(location: 0, length: 0)
            #else
            view?.selectedRange ?? NSRange(location: 0, length: 0)
            #endif
        }
        set {
            #if os(macOS)
            view?.setSelectedRange(newValue)
            #else
            view?.selectedRange = newValue
            #endif
        }
    }

    /// Runs an edit with undo (Mac) and tells everyone afterwards.
    private func edit(_ range: NSRange, _ change: (NSTextStorage) -> Void) {
        guard let storage else { return }
        #if os(macOS)
        guard view?.shouldChangeText(in: range, replacementString: nil) ?? true else { return }
        change(storage)
        view?.didChangeText()
        #else
        change(storage)
        #endif
        changed()
        refresh()
    }

    // MARK: Actions

    func toggle(_ style: RichText.Style) {
        guard let view, let storage else { return }
        let range = selection
        let on = !RichText.has(style, in: storage, range: range, typing: view.typingAttributes)
        if range.length > 0 {
            edit(range) { RichText.set(style, on: on, in: $0, range: range) }
        } else {
            RichText.set(style, on: on, typing: &view.typingAttributes)
            refresh()
        }
    }

    /// Keeps the numbers in order after a new item goes in the middle of a numbered list.
    private func renumberList() {
        guard let storage else { return }
        let before = selection
        let range = (storage.string as NSString).paragraphRange(for: before)
        guard RichText.marker(of: (storage.string as NSString).substring(with: range)) != nil else { return }
        var after = before
        let probe = storage.mutableCopy() as! NSMutableAttributedString
        RichText.renumber(probe, around: before)
        guard !probe.isEqual(to: storage) else { return }   // already in order: nothing to change (or undo)
        edit(NSRange(location: 0, length: storage.length)) { after = RichText.renumber($0, around: before) }
        selection = after
    }

    /// Tab and Shift-Tab in a list: a sub-point, or back out a level. Returns false outside a list (an ordinary tab).
    @discardableResult
    func indent(_ deeper: Bool) -> Bool {
        guard let storage else { return false }
        let range = (storage.string as NSString).paragraphRange(for: selection)
        var after: NSRange?
        let before = selection
        guard RichText.marker(of: (storage.string as NSString).substring(with: range)) != nil else { return false }
        edit(range) { after = RichText.indent(deeper, in: $0, selection: before) }
        if let after { selection = after }
        refresh()
        return after != nil
    }

    func toggleList(_ kind: RichText.ListKind) {
        guard let storage else { return }
        let range = (storage.string as NSString).paragraphRange(for: selection)
        var after = selection
        edit(range) { after = RichText.toggleList(kind, in: $0, selection: selection) }
        selection = after
    }

    func clear() {
        guard let view else { return }
        let range = selection
        if range.length > 0 { edit(range) { RichText.clear(in: $0, range: range) } }
        view.typingAttributes = RichText.baseAttributes
        refresh()
    }

    // MARK: Pictures

    /// Puts a picture in where the cursor is (from a file, Photos or the clipboard). False if it isn't one.
    @discardableResult
    func insertPicture(_ data: Data) -> Bool {
        guard let view, let picture = InlinePicture.make(from: data) else { return false }
        let range = selection
        var attributes = view.typingAttributes
        attributes.removeValue(forKey: .link)
        attributes[.attachment] = picture
        edit(range) { $0.replaceCharacters(in: range, with: NSAttributedString(string: "\u{FFFC}", attributes: attributes)) }
        selection = NSRange(location: range.location + 1, length: 0)
        return true
    }

    /// The picture at (or just before) a place in the text.
    func picture(at location: Int) -> (InlinePicture, NSRange)? {
        guard let storage else { return nil }
        for index in [location, location - 1] where index >= 0 && index < storage.length {
            if let picture = storage.attribute(.attachment, at: index, effectiveRange: nil) as? InlinePicture {
                return (picture, NSRange(location: index, length: 1))
            }
        }
        return nil
    }

    /// The first picture in a stretch of text (what's selected).
    func picture(in range: NSRange) -> (InlinePicture, NSRange)? {
        guard let storage, range.length > 0, NSMaxRange(range) <= storage.length else { return nil }
        var found: (InlinePicture, NSRange)?
        storage.enumerateAttribute(.attachment, in: range) { value, at, stop in
            if let picture = value as? InlinePicture { found = (picture, at); stop.pointee = true }
        }
        return found
    }

    /// Small, Medium, Large or Full Width: here and in the email.
    func resize(_ picture: InlinePicture, at range: NSRange, to width: CGFloat) {
        edit(range) { storage in
            picture.resize(to: width)
            storage.addAttribute(.attachment, value: picture, range: range)   // lays it out again at the new size
        }
    }

    func removePicture(at range: NSRange) {
        edit(range) { $0.deleteCharacters(in: range) }
        selection = NSRange(location: range.location, length: 0)
    }

    /// Opens the link prompt for the selection (with its current link, or a web address on the clipboard).
    func requestLink() {
        guard let storage else { return }
        linkRange = selection
        let existing = linkRange.length > 0 || linkRange.location < storage.length
            ? storage.attribute(.link, at: min(linkRange.location, max(storage.length - 1, 0)), effectiveRange: nil) : nil
        if let url = (existing as? URL) ?? (existing as? String).flatMap(URL.init(string:)) {
            linkAddress = url.absoluteString
        } else {
            #if os(macOS)
            let clip = NSPasteboard.general.string(forType: .string) ?? ""
            #else
            let clip = UIPasteboard.general.string ?? ""
            #endif
            linkAddress = clip.hasPrefix("http://") || clip.hasPrefix("https://") ? clip.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
        askingLink = true
    }

    /// Applies the prompt's address to the text (or inserts the address as a link if nothing was selected).
    /// An empty address removes the link.
    func applyLink() {
        guard let storage else { return }
        var address = linkAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.isEmpty, !address.contains("://"), !address.hasPrefix("mailto:") {
            address = address.contains("@") && !address.contains("/") ? "mailto:" + address : "https://" + address
        }
        let url = URL(string: address)
        let range = NSRange(location: min(linkRange.location, storage.length), length: min(linkRange.length, storage.length - min(linkRange.location, storage.length)))
        if range.length > 0 {
            edit(range) { storage in
                if let url { storage.addAttribute(.link, value: url, range: range) } else { storage.removeAttribute(.link, range: range) }
            }
        } else if let url {
            var attributes = view?.typingAttributes ?? RichText.baseAttributes
            attributes[.link] = url
            let text = NSAttributedString(string: url.absoluteString.replacingOccurrences(of: "mailto:", with: ""), attributes: attributes)
            edit(range) { $0.insert(text, at: range.location) }
            selection = NSRange(location: range.location + text.length, length: 0)
            view?.typingAttributes.removeValue(forKey: .link)
        }
        askingLink = false
    }

    /// Updates the bar from the selection.
    func refresh() {
        guard let view, let storage else { return }
        let range = selection
        bold = RichText.has(.bold, in: storage, range: range, typing: view.typingAttributes)
        italic = RichText.has(.italic, in: storage, range: range, typing: view.typingAttributes)
        underline = RichText.has(.underline, in: storage, range: range, typing: view.typingAttributes)
        let line = (storage.string as NSString).substring(with: (storage.string as NSString).paragraphRange(for: NSRange(location: range.location, length: 0)))
        list = RichText.marker(of: line)?.kind
    }

    /// "- " or "* " typed at the start of a line becomes a bullet, as in Gmail. Returns true if it did.
    func autoBullet(range: NSRange, replacement: String) -> Bool {
        guard replacement == " ", range.length == 0, range.location > 0, let storage else { return false }
        let string = storage.string as NSString
        let start = string.paragraphRange(for: NSRange(location: range.location, length: 0)).location
        guard range.location - start == 1, ["-", "*"].contains(string.substring(with: NSRange(location: start, length: 1))) else { return false }
        let dash = NSRange(location: start, length: 1)
        edit(dash) { $0.replaceCharacters(in: dash, with: NSAttributedString(string: RichText.bullet, attributes: RichText.baseAttributes)) }   // top level
        selection = NSRange(location: start + (RichText.bullet as NSString).length, length: 0)
        return true
    }

    /// Return in a list: continue it, or end it on an empty item. Returns true if it handled the key.
    func handleNewline() -> Bool {
        guard let view, let storage else { return false }
        let range = selection
        guard range.length == 0, let step = RichText.newline(in: storage.string, at: range.location) else { return false }
        let replace = NSRange(location: range.location - step.remove, length: step.remove)
        #if os(macOS)
        view.insertText(step.insert, replacementRange: replace)
        renumberList()
        #else
        var attributes = view.typingAttributes
        attributes.removeValue(forKey: .link)
        storage.replaceCharacters(in: replace, with: NSAttributedString(string: step.insert, attributes: attributes))
        view.selectedRange = NSRange(location: replace.location + (step.insert as NSString).length, length: 0)
        renumberList()
        changed()
        #endif
        refresh()
        return true
    }
}

/// The formatting bar above what you write.
struct FormatBar: View {
    let controller: RichTextController

    var body: some View {
        HStack(spacing: 2) {
            button("bold", "Bold (⌘B)", on: controller.bold) { controller.toggle(.bold) }
            button("italic", "Italic (⌘I)", on: controller.italic) { controller.toggle(.italic) }
            button("underline", "Underline (⌘U)", on: controller.underline) { controller.toggle(.underline) }
            Divider().frame(height: 14).padding(.horizontal, 4)
            button("list.bullet", "Bulleted list (⇧⌘8)", on: controller.list == .bullet) { controller.toggleList(.bullet) }
            button("list.number", "Numbered list (⇧⌘7)", on: controller.list == .number) { controller.toggleList(.number) }
            if controller.list != nil {
                // In a list: sub-points (Tab and Shift-Tab do the same on a keyboard).
                button("decrease.indent", "Back out a level (⇧Tab)", on: false) { controller.indent(false) }
                button("increase.indent", "Sub-point (Tab)", on: false) { controller.indent(true) }
            }
            Divider().frame(height: 14).padding(.horizontal, 4)
            button("link", "Add link (⌘K)", on: false) { controller.requestLink() }
            button("photo", "Add a picture (or paste one)", on: false) { controller.choosingPicture = true }
            button("eraser", "Clear formatting (⌘\\)", on: false) { controller.clear() }
            Spacer(minLength: 0)
        }
        .modifier(PicturePicker(controller: controller))
    }

    private func button(_ symbol: String, _ help: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.dm(size: 12, weight: .medium))
                .frame(width: 26, height: 24)
                .foregroundStyle(on ? Theme.opened : Color.secondary)
                .background(on ? Theme.opened.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Choosing pictures to put in what you write: from Photos on the iPhone, from files on the Mac.
struct PicturePicker: ViewModifier {
    @Bindable var controller: RichTextController
    #if os(iOS)
    @State private var items: [PhotosPickerItem] = []
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        content.fileImporter(isPresented: $controller.choosingPicture, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            for url in (try? result.get()) ?? [] {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { controller.insertPicture(data) }
            }
        }
        #else
        content
            .photosPicker(isPresented: $controller.choosingPicture, selection: $items, maxSelectionCount: 10, matching: .images)
            .onChange(of: items) {
                let chosen = items
                guard !chosen.isEmpty else { return }
                items = []
                Task {
                    for item in chosen {
                        if let data = try? await item.loadTransferable(type: Data.self) { controller.insertPicture(data) }
                    }
                }
            }
        #endif
    }
}

/// The link prompt, shown over the compose window.
struct LinkPrompt: ViewModifier {
    @Bindable var controller: RichTextController

    func body(content: Content) -> some View {
        content.alert("Add Link", isPresented: $controller.askingLink) {
            TextField("https://example.com", text: $controller.linkAddress)
                .autocorrectionDisabled()
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
            Button("Add") { controller.applyLink() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave it empty to remove a link.")
        }
    }
}

// MARK: - The text views

#if os(macOS)
/// What you write, with formatting: the Mac's spelling and grammar checks, autocorrect and text replacements on;
/// ⌘B ⌘I ⌘U ⌘K for the bar's actions; pasting brings the words without the source's fonts and colours.
struct MailTextEditor: NSViewRepresentable {
    @Binding var text: NSAttributedString
    let controller: RichTextController
    var focusOnAppear = false

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, controller: controller) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = MailNSTextView(frame: .zero)
        view.controller = controller
        view.delegate = context.coordinator
        view.isRichText = true
        view.importsGraphics = false
        view.usesFontPanel = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 0, height: 4)
        view.typingAttributes = RichText.baseAttributes
        view.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                   .cursor: NSCursor.pointingHand]
        view.isContinuousSpellCheckingEnabled = true
        view.isGrammarCheckingEnabled = true
        view.isAutomaticSpellingCorrectionEnabled = true
        view.isAutomaticTextReplacementEnabled = true
        view.isAutomaticQuoteSubstitutionEnabled = true
        view.isAutomaticDashSubstitutionEnabled = true
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = true
        view.textStorage?.delegate = context.coordinator   // lists hang (wrapped lines under the words)
        view.textStorage?.setAttributedString(text)
        scroll.documentView = view
        controller.view = view
        controller.changed = { [weak view] in if let view { context.coordinator.push(view) } }
        if focusOnAppear { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
        return scroll
    }

    /// Only a change from outside (a draft opened, a signature, sending) replaces what's in the view: what you typed
    /// is already there, and replacing it mid-word would throw away a suggestion or accent being composed (AppKit
    /// crashes tidying up an inline suggestion whose text has gone).
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, text !== context.coordinator.pushed,
              !view.attributedString().isEqual(to: text) else { return }
        if view.hasMarkedText() { view.unmarkText() }   // settle a suggestion or composed character first
        view.textStorage?.setAttributedString(text)
        if text.length == 0 { view.typingAttributes = RichText.baseAttributes }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var text: Binding<NSAttributedString>
        let controller: RichTextController
        /// The text last sent up from the view (so it isn't sent back down).
        var pushed: NSAttributedString?
        init(text: Binding<NSAttributedString>, controller: RichTextController) { self.text = text; self.controller = controller }

        func push(_ view: NSTextView) {
            let copy = view.attributedString().copy() as! NSAttributedString
            pushed = copy
            text.wrappedValue = copy
        }

        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength: Int) {
            guard mask.contains(.editedCharacters) else { return }
            RichText.styleLists(in: storage, around: range)
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            push(view)
            MainActor.assumeIsolated { controller.refresh() }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            MainActor.assumeIsolated { controller.refresh() }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
            guard let text else { return true }
            return !MainActor.assumeIsolated { controller.autoBullet(range: range, replacement: text) }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): return MainActor.assumeIsolated { controller.handleNewline() }
            case #selector(NSResponder.insertTab(_:)): return MainActor.assumeIsolated { controller.indent(true) }
            case #selector(NSResponder.insertBacktab(_:)): return MainActor.assumeIsolated { controller.indent(false) }
            default: return false
            }
        }
    }
}

final class MailNSTextView: NSTextView {
    weak var controller: RichTextController?

    /// The words, in your email's style rather than the website's or document's; a picture (a screenshot, a copied
    /// image, or a picture file copied in Finder) goes in as a picture.
    override func paste(_ sender: Any?) {
        if let data = Self.picture(on: .general), MainActor.assumeIsolated({ controller?.insertPicture(data) }) == true { return }
        pasteAsPlainText(sender)
    }

    private static func picture(on board: NSPasteboard) -> Data? {
        // A picture file copied in Finder (its name comes as text too, so this goes first).
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
            guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { return nil }
            return try? Data(contentsOf: url)
        }
        // Image data, unless there's text too that isn't just the image's web address.
        if let text = board.string(forType: .string), !text.isEmpty, !(text.hasPrefix("http://") || text.hasPrefix("https://")) { return nil }
        for type in [NSPasteboard.PasteboardType.png, NSPasteboard.PasteboardType(UTType.jpeg.identifier),
                     NSPasteboard.PasteboardType(UTType.heic.identifier), .tiff] {
            if let data = board.data(forType: type) { return data }
        }
        return nil
    }

    /// Right-clicking a picture: its size, or take it out.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard let controller, let (picture, range) = MainActor.assumeIsolated({ controller.picture(at: index) }) else { return menu }
        let sizes = NSMenu(title: "Picture Size")
        for size in InlinePicture.sizes {
            let item = NSMenuItem(title: size.title, action: #selector(resizePicture(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [picture, range, size.width] as [Any]
            item.state = abs(picture.width - min(size.width, 640)) < 1 ? .on : .off
            sizes.addItem(item)
        }
        let sizeItem = NSMenuItem(title: "Picture Size", action: nil, keyEquivalent: "")
        sizeItem.submenu = sizes
        let remove = NSMenuItem(title: "Remove Picture", action: #selector(removePicture(_:)), keyEquivalent: "")
        remove.target = self
        remove.representedObject = range
        menu.insertItem(sizeItem, at: 0)
        menu.insertItem(remove, at: 1)
        menu.insertItem(.separator(), at: 2)
        return menu
    }

    @objc private func resizePicture(_ item: NSMenuItem) {
        guard let values = item.representedObject as? [Any], let picture = values[0] as? InlinePicture,
              let range = values[1] as? NSRange, let width = values[2] as? CGFloat else { return }
        MainActor.assumeIsolated { controller?.resize(picture, at: range, to: width) }
    }

    @objc private func removePicture(_ item: NSMenuItem) {
        guard let range = item.representedObject as? NSRange else { return }
        MainActor.assumeIsolated { controller?.removePicture(at: range) }
    }

    /// ⌘B ⌘I ⌘U bold, italic, underline; ⇧⌘8 bullets, ⇧⌘7 numbers (as in Gmail and Notes); ⌘K link; ⌘\ clear.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let controller else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // With ⇧, characters come back as "*" and "&" (UK and US layouts); the key code is steadier.
        if flags == [.command, .shift] {
            switch event.keyCode {
            case 28: controller.toggleList(.bullet); return true   // 8
            case 26: controller.toggleList(.number); return true   // 7
            default: return super.performKeyEquivalent(with: event)
            }
        }
        guard flags == .command else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "b": controller.toggle(.bold)
        case "i": controller.toggle(.italic)
        case "u": controller.toggle(.underline)
        case "k": controller.requestLink()
        case "\\": controller.clear()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
#else
/// What you write, with formatting, iOS's autocorrect and suggestions; ⌘B ⌘I ⌘U on a keyboard, ⌘K for a link.
struct MailTextEditor: UIViewRepresentable {
    @Binding var text: NSAttributedString
    let controller: RichTextController
    var focusOnAppear = false

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, controller: controller) }

    func makeUIView(context: Context) -> UITextView {
        let view = MailUITextView()
        view.controller = controller
        view.delegate = context.coordinator
        view.allowsEditingTextAttributes = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.autocorrectionType = .yes
        view.spellCheckingType = .yes
        view.autocapitalizationType = .sentences
        view.typingAttributes = RichText.baseAttributes
        view.textStorage.delegate = context.coordinator   // lists hang (wrapped lines under the words)
        view.attributedText = text
        controller.view = view
        controller.changed = { [weak view] in if let view { context.coordinator.push(view) } }
        if focusOnAppear { DispatchQueue.main.async { view.becomeFirstResponder() } }
        return view
    }

    /// Only a change from outside replaces what's in the view (see the Mac's): never mid-word.
    func updateUIView(_ view: UITextView, context: Context) {
        guard text !== context.coordinator.pushed, !view.attributedText.isEqual(to: text) else { return }
        if view.markedTextRange != nil { view.unmarkText() }
        view.attributedText = text
        if text.length == 0 { view.typingAttributes = RichText.baseAttributes }
    }

    final class Coordinator: NSObject, UITextViewDelegate, NSTextStorageDelegate {
        var text: Binding<NSAttributedString>
        let controller: RichTextController
        /// The text last sent up from the view (so it isn't sent back down).
        var pushed: NSAttributedString?
        init(text: Binding<NSAttributedString>, controller: RichTextController) { self.text = text; self.controller = controller }

        func push(_ view: UITextView) {
            let copy = view.attributedText.copy() as! NSAttributedString
            pushed = copy
            text.wrappedValue = copy
        }

        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorage.EditActions, range: NSRange, changeInLength: Int) {
            guard mask.contains(.editedCharacters) else { return }
            RichText.styleLists(in: storage, around: range)
        }

        func textViewDidChange(_ textView: UITextView) {
            push(textView)
            MainActor.assumeIsolated { controller.refresh() }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            MainActor.assumeIsolated { controller.refresh() }
        }

        /// A picture selected (tap it): its size, or take it out, in the edit menu.
        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            MainActor.assumeIsolated {
                guard let (picture, at) = controller.picture(in: range) else { return nil }
                let controller = controller
                let sizes = InlinePicture.sizes.map { size in
                    UIAction(title: size.title, state: abs(picture.width - min(size.width, 640)) < 1 ? .on : .off) { _ in
                        controller.resize(picture, at: at, to: size.width)
                    }
                }
                let remove = UIAction(title: "Remove Picture", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    controller.removePicture(at: at)
                }
                return UIMenu(children: [UIMenu(title: "Picture Size", image: UIImage(systemName: "photo"), children: sizes), remove] + suggestedActions)
            }
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text == " " { return !MainActor.assumeIsolated { controller.autoBullet(range: range, replacement: text) } }
            if text == "\t" { return !MainActor.assumeIsolated { controller.indent(true) } }   // a keyboard's Tab in a list
            guard text == "\n" else { return true }
            return !MainActor.assumeIsolated { controller.handleNewline() }
        }
    }
}

final class MailUITextView: UITextView {
    weak var controller: RichTextController?

    /// The words, in your email's style rather than the source's.
    override func paste(_ sender: Any?) {
        let board = UIPasteboard.general
        // A picture (a screenshot or copied image), unless there's text too that isn't just its web address.
        let text = board.string ?? ""
        if board.hasImages, text.isEmpty || text.hasPrefix("http://") || text.hasPrefix("https://"),
           let data = board.data(forPasteboardType: UTType.png.identifier) ?? board.data(forPasteboardType: UTType.jpeg.identifier)
            ?? board.data(forPasteboardType: UTType.heic.identifier) ?? board.image?.pngData(),
           controller?.insertPicture(data) == true { return }
        if let string = board.string { insertText(string) } else { super.paste(sender) }
    }

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [
            UIKeyCommand(title: "Add Link", action: #selector(addLink), input: "k", modifierFlags: .command),
            UIKeyCommand(title: "Bulleted List", action: #selector(bullets), input: "8", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Numbered List", action: #selector(numbers), input: "7", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Outdent", action: #selector(outdent), input: "\t", modifierFlags: .shift),
            UIKeyCommand(title: "Clear Formatting", action: #selector(clearFormatting), input: "\\", modifierFlags: .command),
        ]
    }

    @objc private func addLink() { controller?.requestLink() }
    @objc private func bullets() { controller?.toggleList(.bullet) }
    @objc private func numbers() { controller?.toggleList(.number) }
    @objc private func outdent() { controller?.indent(false) }
    @objc private func clearFormatting() { controller?.clear() }

    /// Bold, italic and underline from the keyboard or menu also update the bar.
    override func toggleBoldface(_ sender: Any?) { super.toggleBoldface(sender); controller?.refresh(); controller?.changed() }
    override func toggleItalics(_ sender: Any?) { super.toggleItalics(sender); controller?.refresh(); controller?.changed() }
    override func toggleUnderline(_ sender: Any?) { super.toggleUnderline(sender); controller?.refresh(); controller?.changed() }
}
#endif
