import AppKit

/// The keys go to the controller first, before the text and the main menu (whose ⌘W would close a panel tab).
final class EditorWindow: NSWindow {
    weak var editor: Editor?
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, editor?.handleKey(e) == true { return }
        super.sendEvent(e)
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if attachedSheet == nil, editor?.handleKey(e) == true { return true }
        return super.performKeyEquivalent(with: e)
    }
}

/// The built-in editor (F4): one window for a file.
final class Editor: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSSplitViewDelegate, NSMenuItemValidation {
    private(set) static var open: [Editor] = []
    /// The one used last.
    static var front: Editor? { open.last }
    static weak var main: MainWindowController?

    /// F4 opens this editor; off: $EDITOR in the terminal.
    static var isDefault: Bool {
        get { UserDefaults.standard.object(forKey: "builtinEditor") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "builtinEditor") }
    }
    private static func setting(_ k: String, _ fallback: Bool) -> Bool { UserDefaults.standard.object(forKey: k) as? Bool ?? fallback }
    private static var wraps: Bool { get { setting("editorWrap", true) } set { UserDefaults.standard.set(newValue, forKey: "editorWrap") } }
    private static var previews: Bool { get { setting("editorPreview", true) } set { UserDefaults.standard.set(newValue, forKey: "editorPreview") } }
    private static var fontSize: CGFloat {
        get { let v = UserDefaults.standard.double(forKey: "editorFontSize"); return v >= 8 && v <= 40 ? v : 13 }
        set { UserDefaults.standard.set(Double(max(8, min(40, newValue))), forKey: "editorFontSize") }
    }

    static func edit(_ url: URL) {
        let u = url.resolvingSymlinksInPath()         // a link stays a link when its file is saved
        if let e = open.first(where: { $0.url == u }) { e.window?.makeKeyAndOrderFront(nil); return }
        let e = Editor(u)
        open.append(e)
        e.load { ok in
            guard ok else { open.removeAll { $0 === e }; return }
            e.present()
        }
    }

    static var unsaved: [Editor] { open.filter { $0.isDirty } }
    /// Asks about every file with changes, one after another. false: cancelled.
    static func settleAll(_ done: @escaping (Bool) -> Void) {
        guard let e = unsaved.last else { return done(true) }
        e.window?.makeKeyAndOrderFront(nil)
        e.askToSave { ok in
            guard ok else { return done(false) }
            e.discard = true
            e.close()
            settleAll(done)
        }
    }

    // MARK: The file

    let url: URL
    private var format = TextFormat(), savedFormat = TextFormat(), savedText = ""
    private var stamp: EditorFile.Stamp?
    private var readOnly: String?
    private var textLoaded = false
    private(set) var hexMode = false
    private var changedBeforeHex = false
    private var discard = false, asking = false, saving = false
    private var dirtyText = false
    var isDirty: Bool { !discard && (hexMode ? hex.bytes.isChanged || changedBeforeHex : dirtyText) }

    private let text: EditorTextView, layout: NSLayoutManager, storage: NSTextStorage
    private let lines: Highlighter
    private let scroll = NSScrollView(), numbers = LineNumberView(), hex = HexView()
    private let split = NSSplitView(), pane = NSView()
    private let status = EditorStatus(), keys = FunctionKeyBar()
    private var numbersWidth: NSLayoutConstraint!
    private var preview: SidePreview?
    private var previewWork: DispatchWorkItem?
    private var colours: [Token: NSColor] = [:]
    private var message: (String, Date)?
    private var observers: [NSObjectProtocol] = []
    private let textHistory = UndoManager()

    private init(_ u: URL) {
        url = u
        (text, layout, storage) = EditorTextView.make()
        lines = Highlighter(storage, layout)
        let w = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.editor = self; w.delegate = self
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 560, height: 300)
        w.title = u.lastPathComponent
        w.subtitle = ((Archives.displayPath(u.deletingLastPathComponent()) ?? u.deletingLastPathComponent().path) as NSString).abbreviatingWithTildeInPath
        w.representedURL = u
        w.tabbingIdentifier = "BifoldEditor"
        build(w)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build(_ w: NSWindow) {
        text.delegate = self
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.contentView.postsBoundsChangedNotifications = true
        numbers.text = text; numbers.lines = lines
        hex.isHidden = true
        hex.onChange = { [weak self] in self?.changed() }
        hex.onMove = { [weak self] in self?.updateStatus() }
        hex.onMessage = { [weak self] in self?.say($0) }
        hex.onSearch = { [weak self] _ in self?.searchHex() }
        keys.labels = ["Help", "Save", "Preview", "Hex", "GoTo", "Wrap", "Search", "Replace", "PullDn", "Close"]
        keys.onKey = { [weak self] in self?.functionKey($0) }

        for v in [numbers, scroll, hex] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; pane.addSubview(v) }
        numbersWidth = numbers.widthAnchor.constraint(equalToConstant: 40)
        split.isVertical = true; split.dividerStyle = .thin; split.delegate = self
        split.addArrangedSubview(pane)
        let root = ThemedBackgroundView(); root.kind = .chrome; root.wantsLayer = true
        w.contentView = root
        for v in [split, status, keys] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            numbers.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), numbers.bottomAnchor.constraint(equalTo: pane.bottomAnchor), numbers.leadingAnchor.constraint(equalTo: pane.leadingAnchor), numbersWidth,
            scroll.topAnchor.constraint(equalTo: pane.topAnchor), scroll.bottomAnchor.constraint(equalTo: pane.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: numbers.trailingAnchor), scroll.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            hex.topAnchor.constraint(equalTo: pane.topAnchor), hex.bottomAnchor.constraint(equalTo: pane.bottomAnchor), hex.leadingAnchor.constraint(equalTo: pane.leadingAnchor), hex.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            split.topAnchor.constraint(equalTo: root.topAnchor), split.leadingAnchor.constraint(equalTo: root.leadingAnchor), split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.topAnchor.constraint(equalTo: split.bottomAnchor), status.leadingAnchor.constraint(equalTo: root.leadingAnchor), status.trailingAnchor.constraint(equalTo: root.trailingAnchor), status.heightAnchor.constraint(equalToConstant: 22),
            keys.topAnchor.constraint(equalTo: status.bottomAnchor), keys.leadingAnchor.constraint(equalTo: root.leadingAnchor), keys.trailingAnchor.constraint(equalTo: root.trailingAnchor), keys.bottomAnchor.constraint(equalTo: root.bottomAnchor), keys.heightAnchor.constraint(equalToConstant: 22),
        ])
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in self?.applyTheme() },
            nc.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in self?.scrolled() },
            nc.addObserver(forName: NSView.frameDidChangeNotification, object: text, queue: .main) { [weak self] _ in self?.scrolled() },
        ]
        applyTheme()
    }

    private func present() {
        guard let w = window else { return }
        if !w.setFrameUsingName("BifoldEditor") { w.center() }
        if let o = Self.open.dropLast().last?.window { w.setFrameTopLeftPoint(w.cascadeTopLeft(from: o.cascadeTopLeft(from: .zero))) }
        showWindow(nil)
        w.makeKeyAndOrderFront(nil)
        w.contentView?.layoutSubtreeIfNeeded()
        text.setWrap(Self.wraps, in: scroll)
        w.makeFirstResponder(hexMode ? hex : text)
        showPreview(Self.previews)
        scroll.contentView.scroll(to: .zero)
        scrolled(); updateStatus()
    }

    /// Reads the file off the main thread, as it may be on a slow disk.
    private func load(keepPosition: Bool = false, _ done: @escaping (Bool) -> Void) {
        let u = url
        DispatchQueue.global(qos: .userInitiated).async {
            var data: Data?, big: HexBytes?, text: (String, TextFormat)?, failure: String?
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            let stamp = EditorFile.stamp(u)
            if v?.isRegularFile != true { failure = "“\(u.lastPathComponent)” is not a file that can be edited." }
            else if (v?.fileSize ?? 0) > EditorFile.textLimit {
                big = HexBytes(file: u)
                if big == nil { failure = "Can't read “\(u.lastPathComponent)”: \(String(cString: strerror(errno)))" }
            } else {
                do { let d = try Data(contentsOf: u); data = d; if !EditorFile.looksBinary(d) { text = TextFormat.decode(d) } }
                catch { failure = error.localizedDescription }
            }
            DispatchQueue.main.async {
                if let f = failure { Dialogs.error(f, window: self.window?.isVisible == true ? self.window : Self.main?.window); return done(false) }
                self.stamp = stamp
                self.readOnly = Archives.readOnlyReason([u]) ?? (access(u.path, W_OK) == 0 ? nil : "You have no permission to change this file.")
                self.text.isEditable = self.readOnly == nil
                self.hex.editable = self.readOnly == nil
                self.dirtyText = false; self.changedBeforeHex = false
                if let t = text, !(keepPosition && self.hexMode) {
                    self.setText(t.0, t.1, keepPosition: keepPosition)
                    self.savedText = t.0; self.savedFormat = t.1
                    self.showHex(false)
                } else {
                    let at = self.hex.cursor
                    self.textLoaded = false
                    self.hex.bytes = big ?? HexBytes(data ?? Data())
                    if keepPosition { self.hex.go(at, centre: true) }
                    self.showHex(true)
                }
                done(true)
            }
        }
    }

    private func setText(_ s: String, _ f: TextFormat, keepPosition: Bool) {
        let sel = text.selectedRange(), top = scroll.contentView.bounds.origin
        format = f
        textLoaded = true
        lines.language = nil
        text.string = s
        text.indent = EditorTextView.guessIndent(s as NSString)
        lines.language = Language.of(url, firstLine: String(s.prefix(200).prefix { $0 != "\n" }))
        textHistory.removeAllActions()
        let n = storage.length
        text.setSelectedRange(keepPosition ? NSRange(location: min(sel.location, n), length: 0) : NSRange(location: 0, length: 0))
        if keepPosition { text.scroll(top) }
        applyTheme()
    }

    // MARK: Looks

    private func applyTheme() {
        let p = ThemeManager.shared.palette, f = p.editorFont(Self.fontSize)
        window?.appearance = NSAppearance(named: p.panelBackground.luminance < 0.4 ? .darkAqua : .aqua)
        window?.backgroundColor = p.chromeBackground
        colours = p.syntax
        text.backgroundColor = p.panelBackground; scroll.backgroundColor = p.panelBackground
        text.textColor = p.panelText
        text.font = f
        // a tab is as wide as four characters
        let tab = NSMutableParagraphStyle()
        tab.tabStops = []; tab.defaultTabInterval = ("    " as NSString).size(withAttributes: [.font: f]).width
        text.defaultParagraphStyle = tab
        text.typingAttributes = [.font: f, .foregroundColor: p.panelText, .paragraphStyle: tab]
        if storage.length > 0 { storage.addAttribute(.paragraphStyle, value: tab, range: NSRange(location: 0, length: storage.length)) }
        text.insertionPointColor = p.panelText
        text.selectedTextAttributes = [.backgroundColor: p.panelBackground.mixed(with: p.accent, 0.35)]
        numbers.font = p.editorFont(max(8, Self.fontSize - 2))
        hex.setFont(f)
        status.needsDisplay = true; keys.needsDisplay = true; split.needsDisplay = true
        scrolled()
    }

    private var visibleCharacters: NSRange {
        guard let box = text.textContainer else { return NSRange() }
        let o = text.textContainerOrigin
        return layout.characterRange(forGlyphRange: layout.glyphRange(forBoundingRect: text.visibleRect.offsetBy(dx: -o.x, dy: -o.y), in: box), actualGlyphRange: nil)
    }

    private func scrolled() {
        guard textLoaded, !hexMode else { return }
        let r = visibleCharacters
        lines.colour(r, with: colours)
        numbersWidth.constant = numbers.neededWidth
        numbers.needsDisplay = true
        if let pv = preview {
            let room = text.frame.height - scroll.contentView.bounds.height, y = scroll.contentView.bounds.minY
            pv.follow(line: Double(lines.line(at: r.location)), share: room > 1 ? max(0, min(1, y / room)) : 0)
        }
    }

    private func say(_ s: String) { message = (s, Date()); updateStatus() }

    private func updateStatus() {
        window?.isDocumentEdited = isDirty
        var right: [String] = []
        if hexMode {
            let size = ByteCountFormatter.string(fromByteCount: Int64(hex.bytes.count), countStyle: .file)
            if let s = hex.selection {
                let b = hex.bytes.bytes(hex.cursor, 1).first ?? 0
                right = ["Offset \(hex.cursor) (0x\(String(hex.cursor, radix: 16).uppercased()))", s.count > 1 ? "\(s.count) bytes selected" : "Byte \(b)", hex.inText ? "Characters" : "Hex digits"]
            }
            right += ["Hex", size]
        } else {
            let sel = text.selectedRange(), n = lines.line(at: min(sel.location, storage.length))
            let column = (text.string as NSString).substring(with: NSRange(location: lines.starts[n], length: sel.location - lines.starts[n])).count + 1
            right = ["Line \(n + 1) of \(lines.starts.count), column \(column)"]
            if sel.length > 0 { right.append("\(sel.length) selected") }
            right += [lines.language?.name ?? "Plain text", format.encodingName, format.newlineName, text.indent == "\t" ? "Tabs" : "\(text.indent.count) spaces", Self.wraps ? "Wrap" : "No wrap"]
        }
        let recent = message.map { Date().timeIntervalSince($0.1) < 4 } ?? false
        status.left = recent ? message!.0 : readOnly != nil ? "Read only" : isDirty ? "Changed" : ""
        status.right = right.joined(separator: "   ")
        status.needsDisplay = true
        if recent { DispatchQueue.main.asyncAfter(deadline: .now() + 4.1) { [weak self] in if self?.message?.1.timeIntervalSinceNow ?? 0 < -4 { self?.message = nil; self?.updateStatus() } } }
    }

    // MARK: Changes

    func undoManager(for view: NSTextView) -> UndoManager? { textHistory }
    func textDidChange(_ n: Notification) { changed() }
    func textViewDidChangeSelection(_ n: Notification) { guard textLoaded else { return }; numbers.needsDisplay = true; updateStatus() }

    private func changed() {
        message = nil
        if !hexMode {
            let n = (savedText as NSString).length
            // undoing everything makes the file unchanged again
            dirtyText = format != savedFormat || storage.length != n || !(n < 4 << 20 && storage.mutableString.isEqual(to: savedText))
            scrolled()
            // the layout of a long text may settle only after this
            DispatchQueue.main.async { [weak self] in self?.scrolled() }
            schedulePreview()
        }
        updateStatus()
    }

    private func schedulePreview() {
        guard preview != nil else { return }
        previewWork?.cancel()
        let w = DispatchWorkItem { [weak self] in guard let self else { return }; self.preview?.show(self.text.string); self.scrolled() }
        previewWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    // MARK: Modes

    private func showHex(_ on: Bool) {
        hexMode = on
        hex.isHidden = !on
        scroll.isHidden = on; numbers.isHidden = on
        if window?.isVisible == true { window?.makeFirstResponder(on ? hex : text); showPreview(Self.previews) }
        scrolled(); updateStatus()
    }

    @objc func toggleHex(_ sender: Any?) {
        if !hexMode {
            guard let d = format.encode(text.string) else { return refuseEncoding { self.toggleHex(nil) } }
            let before = format.encode((text.string as NSString).substring(to: text.selectedRange().location))?.count ?? 0
            changedBeforeHex = dirtyText
            hex.bytes = HexBytes(d)
            hex.go(before, centre: true)
            return showHex(true)
        }
        guard let d = hex.bytes.all else { Dialogs.error("This file is too big to be edited as text. The limit is \(EditorFile.textLimit >> 20) MB.", title: "Text", window: window); return }
        let at = hex.cursor
        if !textLoaded || hex.bytes.isChanged {
            let wasSaved = !textLoaded && !hex.bytes.isChanged && !changedBeforeHex, was = changedBeforeHex || hex.bytes.isChanged
            let (s, f) = TextFormat.decode(d)
            setText(s, f, keepPosition: false)
            if wasSaved || !was { savedText = s; savedFormat = f }
            dirtyText = was
        }
        let location = TextFormat.units(d.prefix(at), like: format)
        changedBeforeHex = false
        showHex(false)
        text.setSelectedRange(NSRange(location: max(0, min(location, storage.length)), length: 0))
        text.scrollRangeToVisible(text.selectedRange())
        schedulePreview()
    }

    @objc func toggleWrap(_ sender: Any?) {
        guard !hexMode else { NSSound.beep(); return }
        Self.wraps.toggle()
        for e in Self.open { e.text.setWrap(Self.wraps, in: e.scroll); e.text.scrollRangeToVisible(e.text.selectedRange()); e.scrolled(); e.updateStatus() }
    }

    private var previewKind: SidePreview.Kind? { hexMode ? nil : SidePreview.kind(of: url, lines.language) }
    @objc func toggleSidePreview(_ sender: Any?) {
        guard previewKind != nil else { say("The preview is for Markdown and HTML"); NSSound.beep(); return }
        Self.previews = preview == nil
        showPreview(Self.previews)
    }
    private func showPreview(_ on: Bool) {
        guard on, let k = previewKind else {
            preview?.removeFromSuperview(); preview = nil
            return
        }
        if preview?.kind == k { preview?.show(text.string); return }
        preview?.removeFromSuperview()
        let v = SidePreview(url, k)
        v.onOpen = { [weak self] u in
            var d: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &d), !d.boolValue else { self?.say("There is no file \(u.lastPathComponent)"); NSSound.beep(); return }
            Editor.edit(u)
        }
        preview = v
        split.addArrangedSubview(v)
        split.layoutSubtreeIfNeeded()
        split.setPosition((split.bounds.width / 2).rounded(), ofDividerAt: 0)
        v.show(text.string)
        scrolled()
    }
    func splitView(_ s: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { 200 }
    func splitView(_ s: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { s.bounds.width - 200 }

    private func zoom(_ d: CGFloat?) {
        Self.fontSize = d.map { Self.fontSize + $0 } ?? 13
        for e in Self.open { e.applyTheme() }
    }

    // MARK: Going and searching

    @objc func goToLine(_ sender: Any?) {
        let d = Dialog(hexMode ? "Go to offset" : "Go to line", width: 360)
        let f = d.field(hexMode ? "&Offset (0x1F0 or 496)" : "&Line (or line:column)", "", history: hexMode ? "editor.offset" : "editor.line")
        d.onCancel = { d.close() }
        d.buttons([("&Go", { [weak self] in
            guard let self else { return }
            let v = f.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
            if self.hexMode {
                let n = v.hasPrefix("0x") ? Int(v.dropFirst(2), radix: 16) : v.hasSuffix("h") ? Int(v.dropLast(), radix: 16) : Int(v)
                guard let n, n >= 0, n < max(1, self.hex.bytes.count) else { d.showError("The file has \(self.hex.bytes.count) bytes."); return }
                f.remember(); d.close { self.hex.go(n, centre: true) }
                return
            }
            let p = v.split(separator: ":").map { Int($0) }
            guard let l = p.first ?? nil, l > 0 else { d.showError("Type the number of a line."); return }
            f.remember()
            d.close {
                let r = self.lines.range(min(l, self.lines.starts.count) - 1), c = p.count > 1 ? p[1] ?? 1 : 1
                self.text.setSelectedRange(NSRange(location: r.location + min(max(0, c - 1), r.length), length: 0))
                self.text.scrollRangeToVisible(self.text.selectedRange())
                self.window?.makeFirstResponder(self.text)
            }
        }), ("&Cancel", { d.onCancel?() })])
        d.present(on: window)
    }

    private func searchHex() {
        let d = Dialog("Search", width: 420)
        let f = d.field("&Search for", "", history: "editor.hex")
        let h = d.check("&Hex digits (4D 5A)", !hex.inText)
        d.onCancel = { d.close() }
        func go(_ backwards: Bool) {
            guard let b = h.isOn ? HexView.parseHex(f.stringValue) : [UInt8](f.stringValue.utf8), !b.isEmpty else { d.showError(h.isOn ? "Type pairs of hex digits, such as 4D 5A." : "Type what to search for."); return }
            f.remember()
            d.close { [weak self] in self?.hex.search(b, backwards: backwards) }
        }
        d.buttons([("&Next", { go(false) }), ("&Previous", { go(true) }), ("&Cancel", { d.onCancel?() })])
        d.present(on: window)
    }

    private func search(replace: Bool) {
        if hexMode { if replace { say("Replacing works in text only"); NSSound.beep() } else { searchHex() }; return }
        window?.makeFirstResponder(text)
        let i = NSMenuItem(); i.tag = (replace ? NSTextFinder.Action.showReplaceInterface : .showFindInterface).rawValue
        text.performTextFinderAction(i)
    }

    // MARK: Keys

    func handleKey(_ e: NSEvent) -> Bool {
        if (window?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let m = e.modifierFlags.intersection([.command, .control, .option, .shift])
        if m.isEmpty, let f = MainWindowController.functionKeyNumber(e), f <= 10 { functionKey(f); return true }
        // in the find bar Esc closes the bar
        if m.isEmpty, e.keyCode == 53, window?.firstResponder === text || window?.firstResponder === hex { window?.performClose(nil); return true }
        guard m.contains(.command), m.isDisjoint(with: [.control, .option]) else { return false }
        switch e.charactersIgnoringModifiers?.lowercased() {
        case "w" where m == .command: window?.performClose(nil)
        case "s" where m == .command: saveDocument(nil)
        case "l" where m == .command: goToLine(nil)
        case "=", "+": zoom(1)
        case "-" where m == .command: zoom(-1)
        case "0" where m == .command: zoom(nil)
        default: return false
        }
        return true
    }

    private func functionKey(_ n: Int) {
        guard window?.attachedSheet == nil else { return }
        switch n {
        case 1: HelpWindow.shared.show()
        case 2: saveDocument(nil)
        case 3: toggleSidePreview(nil)
        case 4: toggleHex(nil)
        case 5: goToLine(nil)
        case 6: toggleWrap(nil)
        case 7: search(replace: false)
        case 8: search(replace: true)
        case 9: Self.main?.showPullDownMenu(in: pane)
        case 10: window?.performClose(nil)
        default: break
        }
    }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(saveDocument(_:)): return isDirty
        case #selector(toggleWrap(_:)): i.state = Self.wraps ? .on : .off; return !hexMode
        case #selector(toggleHex(_:)): i.state = hexMode ? .on : .off
        case #selector(toggleSidePreview(_:)): i.state = preview != nil ? .on : .off; return previewKind != nil
        default: break
        }
        return true
    }

    // MARK: Saving

    @objc func saveDocument(_ sender: Any?) { save { _ in } }

    private func refuseEncoding(_ retry: @escaping () -> Void) {
        Dialogs.confirm("Encoding", "The text has characters that \(format.encodingName) doesn't know. Use UTF-8 for this file?", button: "&Use UTF-8", window: window) { [weak self] ok in
            guard let self, ok else { return }
            self.format.encoding = .utf8; self.format.bom = Data()
            self.changed()
            retry()
        }
    }

    private func save(force: Bool = false, _ done: @escaping (Bool) -> Void) {
        guard isDirty else { say("No changes to save"); return done(true) }
        if let r = readOnly { Dialogs.error(r, title: "Save", window: window); return done(false) }
        if !force, let now = EditorFile.stamp(url), now != stamp {
            Dialogs.confirm("Save", "“\(url.lastPathComponent)” was changed by another program since it was opened here. Overwrite those changes?", button: "&Overwrite", destructive: true, window: window) { [weak self] ok in
                if ok { self?.save(force: true, done) } else { done(false) }
            }
            return
        }
        do {
            if hexMode, hex.bytes.all == nil { try hex.bytes.writeChanges(to: url) }
            else {
                guard let d = hexMode ? hex.bytes.all : format.encode(text.string) else {
                    done(false)
                    return refuseEncoding { [weak self] in self?.save { _ in } }
                }
                try EditorFile.write(d, to: url)
                if hexMode {
                    textLoaded = false                                  // read again from these bytes when it is next shown
                } else { savedText = text.string; savedFormat = format }
            }
        } catch {
            Dialogs.error("“\(url.lastPathComponent)” couldn't be saved: \(error.localizedDescription)", title: "Save", window: window)
            return done(false)
        }
        if hexMode { hex.bytes.commit(); hex.needsDisplay = true }
        dirtyText = false; changedBeforeHex = false
        stamp = EditorFile.stamp(url)
        textHistory.breakUndoCoalescing(text)
        say("Saved")
        preview?.show(text.string)
        Self.main?.reloadPanels(nil)
        done(true)
    }

    private func askToSave(_ done: @escaping (Bool) -> Void) {
        guard !asking else { return done(false) }
        asking = true
        let d = Dialog("Close", width: 460)
        d.text("“\(url.lastPathComponent)” has unsaved changes.", lines: 0)
        let finish = { [weak self] (ok: Bool) in self?.asking = false; done(ok) }
        d.onCancel = { d.close { finish(false) } }
        d.buttons([("&Save", { [weak self] in d.close { self?.save(finish) } }), ("&Don't save", { d.close { finish(true) } }), ("&Cancel", { d.onCancel?() })])
        d.initialFocus = d.defaultButton
        d.present(on: window)
    }

    // MARK: Window

    func windowShouldClose(_ w: NSWindow) -> Bool {
        guard isDirty else { return true }
        askToSave { [weak self] ok in if ok { self?.discard = true; self?.close() } }
        return false
    }
    func windowWillClose(_ n: Notification) {
        window?.saveFrame(usingName: "BifoldEditor")
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        previewWork?.cancel()
        preview?.removeFromSuperview(); preview = nil
        DispatchQueue.main.async { Self.open.removeAll { $0 === self } }
    }
    func windowDidBecomeKey(_ n: Notification) {
        if let i = Self.open.firstIndex(where: { $0 === self }) { Self.open.append(Self.open.remove(at: i)) }
        // changed by another program: show the new contents, unless there are changes here (saving asks then)
        guard !isDirty, !asking, let now = EditorFile.stamp(url), let old = stamp, now != old else { return }
        stamp = now
        load(keepPosition: true) { [weak self] ok in if ok { self?.say("Read again: another program changed the file"); self?.preview?.show(self?.text.string ?? "") } }
    }

    // MARK: Tests

    func debugDump() -> String {
        let sel = text.selectedRange()
        var s = "file=\(url.lastPathComponent) dirty=\(isDirty) hex=\(hexMode) readOnly=\(readOnly ?? "-") status=\(status.left)|\(status.right)\n"
        s += "lines=\(lines.starts.count) sel=\(sel.location),\(sel.length) \(sel.length < 500 ? (text.string as NSString).substring(with: sel).debugDescription : "…")\n"
        s += "font=\(text.font?.fontName ?? "-") fixed=\(text.font?.isFixedPitch ?? false) wrapWidth=\(text.textContainer?.size.width ?? 0) frame=\(text.frame.size) visible=\(scroll.contentView.bounds) preview=\(preview.map { "\($0.kind) \($0.frame)" } ?? "-")\n"
        s += "firstResponder=\(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "-") sheet=\(window?.attachedSheet?.title ?? "-") hexcursor=\(hex.cursor) hexsel=\(hex.selection.map { "\($0)" } ?? "-")\n"
        for n in 0..<min(60, lines.starts.count) where textLoaded { s += "\(n + 1): \(lines.describe(n))\n" }
        return s
    }
    func evaluatePreview(_ js: String, _ done: @escaping (String) -> Void) { if let p = preview { p.evaluate(js, done) } else { done("no preview") } }
}

private extension UndoManager {
    /// Typing after a save must not be undone together with what was typed before it.
    func breakUndoCoalescing(_ t: NSTextView) { t.breakUndoCoalescing() }
}

extension TextFormat {
    /// How many characters of the editor's text these first bytes of the file make.
    static func units(_ d: Data, like f: TextFormat) -> Int {
        var b = Data(d.dropFirst(f.bom.count))
        if f.encoding == .utf16LittleEndian || f.encoding == .utf16BigEndian, b.count % 2 == 1 { b.removeLast() }
        let s = String(data: b, encoding: f.encoding) ?? String(decoding: b, as: UTF8.self)
        return ((f.newline == "\n" ? s : s.replacingOccurrences(of: f.newline, with: "\n")) as NSString).length
    }
}

/// Position, language and encoding, above the function keys.
final class EditorStatus: NSView {
    var left = "", right = ""
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) {
        let p = ThemeManager.shared.palette
        p.headerBackground.setFill(); bounds.fill()
        p.border.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        let f = NSFont.systemFont(ofSize: 11), cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingHead; cut.alignment = .right
        let l = NSAttributedString(string: left, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: p.chromeText])
        l.draw(at: NSPoint(x: 10, y: (bounds.height - l.size().height) / 2))
        let r = NSAttributedString(string: right, attributes: [.font: f, .foregroundColor: p.panelText, .paragraphStyle: cut])
        let x = 10 + l.size().width + 16
        r.draw(in: NSRect(x: x, y: (bounds.height - 14) / 2, width: max(0, bounds.width - x - 10), height: 15))
    }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { [left, right].filter { !$0.isEmpty }.joined(separator: ", ") }
    override func isAccessibilityElement() -> Bool { true }
}
