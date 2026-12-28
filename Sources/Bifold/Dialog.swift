import AppKit

/// The app's own dialogs: skinned, laid out like Midnight Commander's, and driven entirely from the keyboard
/// (independently of the system's "Keyboard navigation" setting).
///
///   Tab / ⇧Tab        next / previous control          ↑ ↓   control above / below
///   ← →               neighbour in the same row        Space toggle a box, press a button
///   underlined letter the control, directly; in a text field with ⌥ or ⌘
///   Enter             the focused button, else the default one        Esc, F10   cancel
///   in a text field:  ⌥↑ ⌥↓ previous / next history entry · ⌘↓ history list · ⌥Tab completes a path
final class DialogWindow: NSWindow {
    weak var dialog: Dialog?
    override var canBecomeKey: Bool { true }

    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, dialog?.handleKey(e) == true { return }
        super.sendEvent(e)
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if dialog?.handleKey(e) == true { return true }
        guard e.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: e) }
        // text editing and app-level commands go on to the menu; nothing else may act on the panels behind the dialog
        if ["a", "c", "v", "x", "z", "q", "h", "m"].contains(e.charactersIgnoringModifiers?.lowercased() ?? "") { return super.performKeyEquivalent(with: e) }
        return ![123, 124, 125, 126, 51].contains(e.keyCode)      // ⌘arrows and ⌘⌫ edit the text field
    }
}

/// "&Follow links" → title "Follow links", hotkey "f", index of the underlined character.
struct HotTitle {
    let text: String, key: String?, index: Int?
    init(_ s: String) {
        if let r = s.range(of: "&"), r.upperBound < s.endIndex {
            text = s.replacingCharacters(in: r, with: "")
            index = s.distance(from: s.startIndex, to: r.lowerBound)
            key = String(s[r.upperBound]).lowercased()
        } else { text = s; key = nil; index = nil }
    }
    func attributed(_ attrs: [NSAttributedString.Key: Any], prefix: String = "", suffix: String = "") -> NSAttributedString {
        let a = NSMutableAttributedString(string: prefix + text + suffix, attributes: attrs)
        if let i = index {
            let start = (prefix as NSString).length + (String(text.prefix(i)) as NSString).length
            a.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: start, length: 1))
        }
        return a
    }
}

private let dialogFont = Fonts.preferredMono(size: 12)

/// Shared behaviour of the dialog's buttons and check boxes: focusable whatever the system settings say.
class DialogControl: NSButton {
    var hot = HotTitle("")
    var onPress: (() -> Void)?
    var focused: Bool { window?.firstResponder === self }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override func mouseDown(with e: NSEvent) { guard isEnabled else { return }; window?.makeFirstResponder(self); super.mouseDown(with: e) }
    func setUp(_ t: String) {
        hot = HotTitle(t); title = hot.text
        target = self; action = #selector(pressed)
        setContentHuggingPriority(.required, for: .vertical)
    }
    @objc fileprivate func pressed() { onPress?() }
}

final class DialogButton: DialogControl {
    var isDefault = false { didSet { needsDisplay = true } }
    var destructive = false { didSet { needsDisplay = true } }
    init(_ t: String, _ onPress: @escaping () -> Void) {
        super.init(frame: .zero)
        setButtonType(.momentaryPushIn); isBordered = false
        setUp(t); self.onPress = onPress
    }
    required init?(coder: NSCoder) { fatalError() }
    func rename(_ t: String) { hot = HotTitle(t); title = hot.text; invalidateIntrinsicContentSize(); needsDisplay = true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: max(72, ceil((hot.text as NSString).size(withAttributes: [.font: dialogFont]).width) + 30), height: 26)
    }
    override func draw(_ r: NSRect) {
        let p = ThemeManager.shared.palette
        let red = p.ansi[1]
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
        let bg = focused ? (destructive ? red : p.cursorBackground) : p.panelBackground
        bg.setFill(); path.fill()
        (isDefault || focused ? (destructive ? red : p.accent) : p.border).setStroke()
        path.lineWidth = isDefault || focused ? 1.5 : 1; path.stroke()
        let fg: NSColor = !isEnabled ? p.chromeMuted : focused ? (destructive ? (red.luminance > 0.5 ? .black : .white) : p.cursorText) : p.panelText
        let s = hot.attributed([.font: dialogFont, .foregroundColor: fg])
        let sz = s.size()
        s.draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2))
    }
}

/// `[x] Label`, `[ ] Label`, or `[-] Label` for "leave as it is" when files differ.
final class DialogCheck: DialogControl {
    init(_ t: String, _ on: Bool) {
        super.init(frame: .zero)
        setButtonType(.switch)
        setUp(t); state = on ? .on : .off
    }
    required init?(coder: NSCoder) { fatalError() }
    var isOn: Bool { state == .on }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((("[x] " + hot.text) as NSString).size(withAttributes: [.font: dialogFont]).width) + 10, height: 20)
    }
    override func draw(_ r: NSRect) {
        let p = ThemeManager.shared.palette
        if focused { p.cursorBackground.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill() }
        let fg = !isEnabled ? p.chromeMuted : focused ? p.cursorText : p.chromeText
        let mark = state == .on ? "[x] " : state == .mixed ? "[-] " : "[ ] "
        let s = hot.attributed([.font: dialogFont, .foregroundColor: fg], prefix: mark)
        s.draw(at: NSPoint(x: 4, y: (bounds.height - s.size().height) / 2))
    }
}

/// NSTextFieldCell puts its text at the top of a taller field: centre it. (The field editor sets its line a point higher
/// than the cell draws it, hence the offset: the text must not jump when the field gets the focus.)
private final class CenteredFieldCell: NSTextFieldCell {
    private func centered(_ r: NSRect) -> NSRect {
        let h = min(r.height, ceil(cellSize.height))
        return NSRect(x: r.minX + 2, y: r.minY + ((r.height - h) / 2).rounded(), width: max(0, r.width - 4), height: h)
    }
    override func drawingRect(forBounds r: NSRect) -> NSRect { super.drawingRect(forBounds: centered(r)) }
    override func edit(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: centered(r).offsetBy(dx: 0, dy: 1), in: v, editor: editor, delegate: delegate, event: event)
    }
    override func select(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: centered(r).offsetBy(dx: 0, dy: 1), in: v, editor: editor, delegate: delegate, start: start, length: length)
    }
}

final class DialogField: NSTextField, NSTextFieldDelegate {
    override class var cellClass: AnyClass? { get { CenteredFieldCell.self } set {} }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    var hot = HotTitle("")
    var historyKey: String?
    /// Relative paths are completed against this folder; nil = the field isn't a path.
    var completionBase: URL?
    var onChange: (() -> Void)?
    /// Select only the name without its extension when the dialog opens (rename).
    var selectStem = false
    private var historyIndex = -1
    private var draft = ""

    init(_ value: String, history: String?, completionBase: URL?) {
        super.init(frame: .zero)
        stringValue = value; historyKey = history; self.completionBase = completionBase
        font = dialogFont; isBordered = false; drawsBackground = false; focusRingType = .none
        usesSingleLineMode = true; cell?.isScrollable = true; cell?.wraps = false
        lineBreakMode = .byClipping
        delegate = self
        wantsLayer = true; layer?.borderWidth = 1; layer?.cornerRadius = 3
        style()
    }
    required init?(coder: NSCoder) { fatalError() }

    func style() {
        let p = ThemeManager.shared.palette
        // the layer paints the background, so it reaches the border all around
        layer?.backgroundColor = p.panelBackground.cgColor; textColor = p.panelText
        layer?.borderColor = (hasFocus ? p.accent : p.border).cgColor
        if let ed = currentEditor() as? NSTextView {
            ed.insertionPointColor = p.panelText
            ed.selectedTextAttributes = [.backgroundColor: p.panelBackground.mixed(with: p.accent, 0.35), .foregroundColor: p.panelText]
        }
    }
    var hasFocus: Bool { currentEditor() != nil && window?.firstResponder === currentEditor() }

    func controlTextDidChange(_ n: Notification) { historyIndex = -1; onChange?() }

    func set(_ s: String) {
        stringValue = s
        currentEditor()?.selectedRange = NSRange(location: (s as NSString).length, length: 0)
        onChange?()
    }

    // History: newest first, kept per kind of field
    var history: [String] { historyKey.flatMap { UserDefaults.standard.stringArray(forKey: "history.\($0)") } ?? [] }
    func remember() {
        guard let k = historyKey, !stringValue.isEmpty else { return }
        UserDefaults.standard.set(Array(([stringValue] + history.filter { $0 != stringValue }).prefix(40)), forKey: "history.\(k)")
    }
    func stepHistory(_ d: Int) {
        let h = history, i = historyIndex + d
        guard i >= -1, i < h.count else { NSSound.beep(); return }
        if historyIndex == -1 { draft = stringValue }
        set(i == -1 ? draft : h[i])
        historyIndex = i
    }

    func popUpHistory() { popUp(history) { [weak self] in self?.set($0) } }

    private var choose: ((String) -> Void)?
    private func popUp(_ list: [String], title: (String) -> String = { $0 }, _ pick: @escaping (String) -> Void) {
        guard !list.isEmpty else { NSSound.beep(); return }
        let m = NSMenu()
        m.font = dialogFont
        for s in list {
            let mi = NSMenuItem(title: title(s), action: #selector(picked(_:)), keyEquivalent: "")
            mi.target = self; mi.representedObject = s
            m.addItem(mi)
        }
        choose = pick
        m.popUp(positioning: m.items.first, at: NSPoint(x: 0, y: isFlipped ? bounds.height + 2 : -2), in: self)
    }
    @objc private func picked(_ s: NSMenuItem) { if let v = s.representedObject as? String { choose?(v) } }

    /// Completes the path before the cursor: the common part at once, a menu when several names remain.
    func completePath() {
        guard let base = completionBase else { return }
        let text = stringValue as NSString
        let slash = text.range(of: "/", options: .backwards)
        let head = slash.location == NSNotFound ? "" : text.substring(to: slash.location + 1)
        let stem = text.substring(from: (head as NSString).length)
        let dir = URL(fileURLWithPath: Archives.resolve((head as NSString).expandingTildeInPath), relativeTo: base).path
        let dirPath = head.isEmpty ? base.path : dir
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dirPath)) ?? [])
            .filter { $0.lowercased().hasPrefix(stem.lowercased()) && (stem.hasPrefix(".") || !$0.hasPrefix(".")) }
            .sorted { nameCompare($0, $1) == .orderedAscending }
        func full(_ n: String) -> String {
            var d: ObjCBool = false
            FileManager.default.fileExists(atPath: dirPath + "/" + n, isDirectory: &d)
            return head + n + (d.boolValue ? "/" : "")
        }
        guard let first = names.first else { NSSound.beep(); return }
        if names.count == 1 { set(full(first)); return }
        let common = names.dropFirst().reduce(first) { $0.commonPrefix(with: $1, options: .caseInsensitive) }
        if common.count > stem.count { set(head + common); return }
        popUp(names.prefix(200).map(full), title: { ($0 as NSString).lastPathComponent }) { [weak self] in self?.set($0) }
    }
}

/// A bar in the skin's colours for the progress dialog.
final class DialogBar: NSView {
    var fraction: Double? = 0 { didSet { if fraction != oldValue { needsDisplay = true } } }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 16) }
    override func draw(_ r: NSRect) {
        let p = ThemeManager.shared.palette
        p.panelBackground.setFill(); bounds.fill()
        if let f = fraction {
            let w = bounds.width * max(0, min(1, f))
            p.cursorBackground.setFill(); NSRect(x: 0, y: 0, width: w, height: bounds.height).fill()
            let t = "\(Int(max(0, min(1, f)) * 100))%"
            for (clip, color) in [(NSRect(x: 0, y: 0, width: w, height: bounds.height), p.cursorText),
                                  (NSRect(x: w, y: 0, width: bounds.width - w, height: bounds.height), p.panelText)] {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: clip).addClip()
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: color]
                let s = (t as NSString).size(withAttributes: a)
                (t as NSString).draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2), withAttributes: a)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        p.border.setStroke(); NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
}

final class Dialog: NSObject, NSWindowDelegate {
    let window: DialogWindow
    private let stack = NSStackView()
    private let buttonRows = NSStackView()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var controls: [NSView] = []
    private(set) var width: CGFloat
    var defaultButton: DialogButton?
    /// Esc, F10, ⌘W.
    var onCancel: (() -> Void)?
    /// Focused first; the first control otherwise.
    var initialFocus: NSView?
    private var keepAlive: Dialog?
    private weak var host: NSWindow?
    private var responderObserver: NSKeyValueObservation?
    private var themeObserver: NSObjectProtocol?

    init(_ title: String, width: CGFloat = 560) {
        self.width = width
        window = DialogWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.dialog = self
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = false
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 12, right: 18)
        buttonRows.orientation = .vertical; buttonRows.alignment = .centerX; buttonRows.spacing = 8
        let t = label(title, bold: true)
        t.alignment = .center
        fill(t)
        stack.setCustomSpacing(10, after: t)
        errorLabel.font = dialogFont
        errorLabel.isHidden = true
        responderObserver = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.fields.forEach { $0.style() } }
        }
        themeObserver = NotificationCenter.default.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in self?.applyTheme() }
    }
    deinit { if let t = themeObserver { NotificationCenter.default.removeObserver(t) } }

    private var inner: CGFloat { width - 36 }
    private var fields: [DialogField] { controls.compactMap { $0 as? DialogField } }

    // MARK: Building

    private func fill(_ v: NSView) {
        stack.addArrangedSubview(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: inner).isActive = true
    }

    private func label(_ s: String, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = bold ? .systemFont(ofSize: 13, weight: .semibold) : dialogFont
        l.lineBreakMode = .byTruncatingMiddle
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }

    @discardableResult
    func text(_ s: String, muted: Bool = false, lines: Int = 1) -> NSTextField {
        let l = lines == 1 ? label(s) : NSTextField(wrappingLabelWithString: s)
        l.font = dialogFont
        if lines != 1 { l.maximumNumberOfLines = lines; l.preferredMaxLayoutWidth = inner; l.isSelectable = false; l.lineBreakMode = .byWordWrapping }
        l.identifier = NSUserInterfaceItemIdentifier(muted ? "muted" : "text")
        fill(l)
        return l
    }

    /// Longer text in a box of its own; PgUp and PgDn scroll it.
    func scroller(_ s: String, height: CGFloat) {
        let sv = NSTextView.scrollableTextView()
        guard let tv = sv.documentView as? NSTextView else { return }
        tv.string = s; tv.font = dialogFont
        tv.isEditable = false; tv.isSelectable = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        sv.borderType = .noBorder; sv.wantsLayer = true; sv.layer?.borderWidth = 1; sv.layer?.cornerRadius = 3
        fill(sv)
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        let needed = tv.layoutManager!.usedRect(for: tv.textContainer!).height + 14
        sv.heightAnchor.constraint(equalToConstant: min(height, max(40, needed))).isActive = true
        stack.setCustomSpacing(10, after: sv)
        scrollers.append(sv)
    }
    private var scrollers: [NSScrollView] = []

    func image(_ i: NSImage, size: CGFloat) {
        let v = NSImageView(image: i)
        v.imageScaling = .scaleProportionallyUpOrDown
        fill(v)
        v.heightAnchor.constraint(equalToConstant: size).isActive = true
    }

    /// A caption (its underlined letter focuses the field) with a full-width text field below it.
    @discardableResult
    func field(_ caption: String, _ value: String, history: String? = nil, path: URL? = nil) -> DialogField {
        let f = makeField(caption, value, history: history, path: path)
        let c = label("")
        c.identifier = NSUserInterfaceItemIdentifier("caption"); c.cell?.representedObject = f
        fill(c)
        stack.setCustomSpacing(3, after: c)
        fill(f)
        stack.setCustomSpacing(10, after: f)
        return f
    }

    private func makeField(_ caption: String, _ value: String, history: String?, path: URL?) -> DialogField {
        let f = DialogField(value, history: history, completionBase: path)
        f.hot = HotTitle(caption)
        f.setAccessibilityLabel(f.hot.text)
        f.heightAnchor.constraint(equalToConstant: 22).isActive = true
        controls.append(f)
        return f
    }

    /// Several short captioned fields side by side.
    func fieldRow(_ specs: [(caption: String, value: String, width: CGFloat)]) -> [DialogField] {
        var out: [DialogField] = [], views: [NSView] = []
        for s in specs {
            let f = makeField(s.caption, s.value, history: nil, path: nil)
            f.widthAnchor.constraint(equalToConstant: s.width).isActive = true
            let c = label(""); c.identifier = NSUserInterfaceItemIdentifier("caption"); c.cell?.representedObject = f
            c.setContentCompressionResistancePriority(.required, for: .horizontal)
            views += [c, f]; out.append(f)
        }
        let r = NSStackView(views: views); r.spacing = 8
        for f in out { r.setCustomSpacing(18, after: f) }
        stack.addArrangedSubview(r)
        stack.setCustomSpacing(10, after: r)
        return out
    }

    @discardableResult
    func check(_ t: String, _ on: Bool) -> DialogCheck { checks([(t, on)])[0] }

    /// Check boxes in one row, in equal columns.
    @discardableResult
    func checks(_ specs: [(String, Bool)], columns: Int? = nil) -> [DialogCheck] {
        let cs = specs.map { DialogCheck($0.0, $0.1) }
        let r = NSStackView(views: cs); r.spacing = 0
        let w = inner / CGFloat(columns ?? specs.count)
        for c in cs { controls.append(c); c.widthAnchor.constraint(equalToConstant: max(w, specs.count == 1 ? c.intrinsicContentSize.width : 0)).isActive = specs.count > 1 }
        stack.addArrangedSubview(r)
        stack.setCustomSpacing(2, after: r)
        return cs
    }

    func bar() -> DialogBar { let b = DialogBar(); fill(b); return b }

    func separator() {
        let b = NSBox(); b.boxType = .custom; b.borderWidth = 0; b.identifier = NSUserInterfaceItemIdentifier("separator")
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(10, after: last) }
        fill(b)
        b.heightAnchor.constraint(equalToConstant: 1).isActive = true
        stack.setCustomSpacing(10, after: b)
    }

    /// A centred row of buttons; the first button of the first row is the default one.
    @discardableResult
    func buttons(_ specs: [(String, () -> Void)], caption: String? = nil) -> [DialogButton] {
        let bs = specs.map { DialogButton($0.0, $0.1) }
        if defaultButton == nil { defaultButton = bs.first; bs.first?.isDefault = true }
        controls += bs as [NSView]
        let r = NSStackView(views: bs); r.spacing = 10
        if let c = caption {
            let l = label(c); l.identifier = NSUserInterfaceItemIdentifier("text")
            buttonRows.addArrangedSubview(l)
        }
        buttonRows.addArrangedSubview(r)
        return bs
    }

    /// Shown in the dialog, which stays open so the input can be corrected.
    func showError(_ s: String?) {
        errorLabel.stringValue = s ?? ""
        errorLabel.isHidden = s == nil
        if s != nil { NSSound.beep() }
        fit()
    }

    // MARK: Showing

    /// Attaches the dialog to `parent`, on top of whatever dialog is already open there.
    func present(on parent: NSWindow?) {
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(12, after: last) }
        errorLabel.preferredMaxLayoutWidth = inner
        fill(errorLabel)
        fill(buttonRows)
        window.contentView = stack
        applyTheme()
        fit()
        keepAlive = self
        var top = parent ?? NSApp.mainWindow
        while let s = top?.attachedSheet { top = s }
        host = top
        if let h = top { h.beginSheet(window) } else { window.center(); window.makeKeyAndOrderFront(nil) }
        let first = initialFocus ?? controls.first { !($0 is DialogField) || ($0 as! DialogField).isEditable }
        window.makeFirstResponder(first)
        if let f = first as? DialogField, let ed = f.currentEditor() {
            let ns = f.stringValue as NSString, ext = ns.pathExtension
            let stem = !f.selectStem || ext.isEmpty || f.stringValue.hasPrefix(".") ? ns.length : ns.length - (ext as NSString).length - 1
            ed.selectedRange = NSRange(location: 0, length: max(0, stem))
        }
    }

    private(set) var isClosed = false
    func close(_ then: (() -> Void)? = nil) {
        guard !isClosed else { return }
        isClosed = true
        finishClose(then)
    }
    private func finishClose(_ then: (() -> Void)?) {
        // a question from a background job may be on top of this dialog: wait until it is answered
        if window.attachedSheet != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.finishClose(then) }; return }
        if keepAlive == nil { then?(); return }        // never shown
        window.makeFirstResponder(nil)
        if let h = host { h.endSheet(window) }
        window.orderOut(nil)
        keepAlive = nil
        onCancel = nil                                                 // these closures hold the dialog
        for c in controls { (c as? DialogControl)?.onPress = nil; (c as? DialogField)?.onChange = nil }
        then?()
    }

    func fit() {
        stack.layoutSubtreeIfNeeded()
        let s = NSSize(width: width, height: stack.fittingSize.height)
        guard window.contentView === stack, s != window.contentRect(forFrameRect: window.frame).size else { return }
        var f = window.frameRect(forContentRect: NSRect(origin: .zero, size: s))
        f.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - f.height)
        window.setFrame(f, display: true)
    }

    private func applyTheme() {
        let p = ThemeManager.shared.palette
        window.appearance = NSAppearance(named: p.chromeBackground.luminance < 0.5 ? .darkAqua : .aqua)
        window.backgroundColor = p.chromeBackground
        func walk(_ v: NSView) {
            if let f = v as? DialogField { f.style() }
            else if let l = v as? NSTextField {
                switch l.identifier?.rawValue {
                case "caption":
                    if let f = l.cell?.representedObject as? DialogField {
                        l.attributedStringValue = f.hot.attributed([.font: dialogFont, .foregroundColor: p.chromeText])
                    }
                case "muted": l.textColor = p.chromeMuted
                default: l.textColor = p.chromeText
                }
            } else if let b = v as? NSBox, b.identifier?.rawValue == "separator" { b.fillColor = p.border }
            v.needsDisplay = true
            v.subviews.forEach { if !(v is DialogField) { walk($0) } }
        }
        walk(stack)
        for sv in scrollers {
            guard let tv = sv.documentView as? NSTextView else { continue }
            tv.backgroundColor = p.panelBackground; tv.textColor = p.panelText; sv.backgroundColor = p.panelBackground
            sv.layer?.borderColor = p.border.cgColor
        }
        errorLabel.textColor = p.ansi[p.skin.isDark ? 9 : 1]
    }

    // MARK: Keyboard

    private var focusedControl: NSView? {
        if let c = window.firstResponder as? DialogControl { return c }
        return fields.first { $0.hasFocus }
    }
    private var usable: [NSView] { controls.filter { v in !v.isHiddenOrHasHiddenAncestor && (v as? NSControl)?.isEnabled ?? true } }

    func focus(_ v: NSView?) {
        guard let v else { return }
        window.makeFirstResponder(v)
        (v as? DialogField)?.currentEditor()?.selectAll(nil)
    }

    private func cycle(_ d: Int) {
        let u = usable
        guard !u.isEmpty else { return }
        guard let c = focusedControl, let i = u.firstIndex(where: { $0 === c }) else { focus(u.first); return }
        focus(u[(i + d + u.count) % u.count])
    }

    /// Up/down: the horizontally nearest control of the next row. Left/right: the neighbour within the row.
    private func moveFocus(dx: Int, dy: Int) {
        guard let c = focusedControl else { cycle(1); return }
        func rect(_ v: NSView) -> NSRect { v.convert(v.bounds, to: nil) }
        let me = rect(c)
        if dx != 0 {
            let row = usable.filter { abs(rect($0).midY - me.midY) < 6 }.sorted { rect($0).minX < rect($1).minX }
            guard row.count > 1, let i = row.firstIndex(where: { $0 === c }) else { return }
            focus(row[(i + dx + row.count) % row.count])
            return
        }
        // window coordinates grow upwards
        let ahead = usable.filter { dy > 0 ? rect($0).midY < me.midY - 6 : rect($0).midY > me.midY + 6 }
        let pool = ahead.isEmpty ? usable : ahead                      // past the last row: wrap around
        guard let rowY = pool.map({ rect($0).midY }).max(by: { dy > 0 ? $0 < $1 : $0 > $1 }) else { return }
        let x = c is DialogField ? me.minX : me.midX
        func distance(_ v: NSView) -> CGFloat { let r = rect(v); return max(0, r.minX - x, x - r.maxX) }
        focus(pool.filter { abs(rect($0).midY - rowY) < 6 }.min { distance($0) < distance($1) })
    }

    private func press(_ v: NSView) {
        if let b = v as? DialogControl { if b.isEnabled { window.makeFirstResponder(b); b.performClick(nil) } } else { focus(v) }
    }

    private func hotControl(_ e: NSEvent) -> NSView? {
        guard let k = e.charactersIgnoringModifiers?.lowercased(), !k.isEmpty else { return nil }
        return usable.first { v in (v as? DialogControl)?.hot.key == k || (v as? DialogField)?.hot.key == k }
    }

    func handleKey(_ e: NSEvent) -> Bool {
        let field = focusedControl as? DialogField
        if let ed = field?.currentEditor() as? NSTextView, ed.hasMarkedText() { return false }     // a dead key is being composed
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        switch e.keyCode {
        case 53, 109: if !e.isARepeat { onCancel?() }; return true                                 // Esc, F10
        case 36, 76:                                                                               // Enter
            guard !e.isARepeat else { return true }
            if let b = focusedControl as? DialogButton, mods.isEmpty { press(b) }
            else if let b = defaultButton { b.performClick(nil) }
            return true
        case 48:
            if mods == .option { field?.completePath(); return true }
            if mods.subtracting(.shift).isEmpty { cycle(mods.contains(.shift) ? -1 : 1); return true }
            return false
        case 126, 125:
            let d = e.keyCode == 125 ? 1 : -1
            if mods.isEmpty { moveFocus(dx: 0, dy: d); return true }
            if let f = field, mods == .option { f.stepHistory(-d); return true }
            if let f = field, mods == .command, d == 1 { f.popUpHistory(); return true }
            return false
        case 116, 121:                                                                             // PgUp, PgDn
            guard let tv = scrollers.first?.documentView else { return false }
            if e.keyCode == 116 { tv.scrollPageUp(nil) } else { tv.scrollPageDown(nil) }
            return true
        case 123, 124:
            if field != nil { return false }
            moveFocus(dx: e.keyCode == 124 ? 1 : -1, dy: 0); return true
        case 49:
            guard field == nil, mods.isEmpty else { return false }
            if !e.isARepeat, let c = focusedControl { press(c) }
            return true
        default: break
        }
        if mods == .command, e.charactersIgnoringModifiers?.lowercased() == "w" || e.charactersIgnoringModifiers == "." { onCancel?(); return true }
        if mods.contains(.control) { return false }
        // the underlined letters; ⌘Q ⌘H always, and ⌘C ⌘V… in a text field, keep their usual meaning
        if mods.contains(.command), let k = e.charactersIgnoringModifiers?.lowercased(), "qh".contains(k) || (field != nil && "acvxz".contains(k)) { return false }
        guard let c = hotControl(e) else { return field == nil && !mods.contains(.command) }
        if mods == .command || (mods.subtracting(.shift).isEmpty && field == nil) { if !e.isARepeat { press(c) }; return true }
        if mods == .option {
            // on Czech and other layouts ⌥ types characters such as [ ] @ \ — those go to the field
            if field != nil, let s = e.characters?.unicodeScalars.first, s.value > 0x20, s.value < 0x7f { return false }
            if !e.isARepeat { press(c) }
            return true
        }
        return false
    }
}

/// The small standard dialogs.
enum Dialogs {
    static let hint = "Tab ↑↓ move · Space toggle · ⌘/⌥ + letter · ⌥Tab complete · ⌥↑ history"

    static func confirm(_ title: String, _ message: String, button: String, destructive: Bool = false, window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let d = Dialog(title, width: 460)
        d.text(message, lines: 0)
        d.onCancel = { d.close { completion(false) } }
        let b = d.buttons([(button, { d.close { completion(true) } }), ("&Cancel", { d.onCancel?() })])
        b[0].destructive = destructive
        d.initialFocus = b[0]
        d.present(on: window)
    }

    static func error(_ msg: String, title: String = "Error", window: NSWindow?) {
        let d = Dialog(title, width: 520)
        d.text(msg, lines: 0)
        d.onCancel = { d.close() }
        d.buttons([("&OK", { d.close() })])
        d.present(on: window)
    }
}
