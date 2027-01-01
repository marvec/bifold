import AppKit

/// Offset | 16 bytes | characters. Typing overwrites: a file never changes its length here. It draws only the rows on screen,
/// so the size of the file doesn't matter.
final class HexView: NSView, NSMenuItemValidation {
    var bytes = HexBytes(Data()) { didSet { cursor = 0; anchor = nil; low = false; top = 0; history.removeAllActions(); find = []; layoutRows() } }
    var editable = true
    var onChange: (() -> Void)?
    var onMove: (() -> Void)?
    var onSearch: ((Bool) -> Void)?           // open the search dialog (true: go to an offset)
    var onMessage: ((String) -> Void)?

    private(set) var cursor = 0, anchor: Int?
    private(set) var inText = false           // the cursor is in the characters, not in the hex digits
    private var low = false                   // the second digit of the byte comes next
    private var top = 0
    private var wheel: CGFloat = 0
    private let scroller = NSScroller()
    private let history = UndoManager()
    private(set) var find: [UInt8] = []
    private var searchNumber = 0
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), cw: CGFloat = 8, lh: CGFloat = 17
    static let row = 16

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        scroller.scrollerStyle = .legacy
        scroller.target = self; scroller.action = #selector(scrolled(_:))
        addSubview(scroller)
        setAccessibilityElement(true); setAccessibilityRole(.textArea); setAccessibilityLabel("Bytes of the file")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var undoManager: UndoManager? { history }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override func accessibilityValue() -> Any? { selection.map { bytes.bytes($0.lowerBound, min(64, $0.count)).map { String(format: "%02X", $0) }.joined(separator: " ") } }

    func setFont(_ f: NSFont) {
        font = f
        cw = ("0" as NSString).size(withAttributes: [.font: f]).width
        lh = ceil(f.ascender - f.descender + f.leading) + 3
        layoutRows()
    }

    // MARK: Geometry

    private var rows: Int { max(1, (bytes.count + Self.row - 1) / Self.row) }
    private var shown: Int { max(1, Int((bounds.height - 8) / lh)) }
    private var digits: Int { max(8, String(max(0, bytes.count - 1), radix: 16).count) }
    private func hexX(_ i: Int) -> CGFloat { 10 + cw * CGFloat(digits + 2 + i * 3 + (i >= 8 ? 1 : 0)) }
    private func textX(_ i: Int) -> CGFloat { hexX(Self.row) + cw * CGFloat(1 + i) }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); layoutRows() }
    private func layoutRows() {
        scroller.frame = NSRect(x: bounds.width - 15, y: 0, width: 15, height: bounds.height)
        top = max(0, min(top, rows - shown))
        scroller.isEnabled = rows > shown
        scroller.knobProportion = CGFloat(shown) / CGFloat(max(rows, shown))
        scroller.doubleValue = rows > shown ? Double(top) / Double(rows - shown) : 0
        needsDisplay = true
    }
    private func setTop(_ t: Int) { top = t; layoutRows() }
    @objc private func scrolled(_ s: NSScroller) {
        switch s.hitPart {
        case .decrementPage: setTop(top - shown)
        case .incrementPage: setTop(top + shown)
        default: top = Int((s.doubleValue * Double(max(0, rows - shown))).rounded()); needsDisplay = true
        }
    }
    override func scrollWheel(with e: NSEvent) {
        wheel -= e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / lh : e.scrollingDeltaY * 3
        let n = Int(wheel)
        if n != 0 { wheel -= CGFloat(n); setTop(top + n) }
    }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        let p = ThemeManager.shared.palette, active = window?.firstResponder === self
        p.panelBackground.setFill(); bounds.fill()
        let selected = selection, marked = p.panelBackground.mixed(with: p.accent, 0.35)
        let first = top * Self.row, data = bytes.bytes(first, (shown + 1) * Self.row)
        let zero = p.hiddenText, changed = p.syntax[.directive] ?? p.accent, other = p.syntax[.type] ?? p.panelText
        for r in 0...shown {
            let at = first + r * Self.row
            guard at < bytes.count || at == 0 else { break }
            let y = 4 + CGFloat(r) * lh
            (String(format: "%0\(digits)lX", at) as NSString).draw(at: NSPoint(x: 10, y: y), withAttributes: [.font: font, .foregroundColor: p.headerText])
            for i in 0..<Self.row {
                let o = at + i
                guard o - first < data.count else { break }
                let b = data[o - first]
                let hex = NSRect(x: hexX(i), y: y - 1, width: cw * 2, height: lh), txt = NSRect(x: textX(i), y: y - 1, width: cw, height: lh)
                if let s = selected, anchor != nil, s.contains(o) {
                    marked.setFill()
                    let joined = s.contains(o + 1) && i < Self.row - 1
                    NSRect(x: hex.minX, y: hex.minY, width: joined ? hexX(i + 1) - hex.minX : hex.width, height: lh).fill(); txt.fill()
                }
                var color = bytes.changes[o] != nil ? changed : b == 0 ? zero : b >= 32 && b < 127 ? p.panelText : other
                let isCursor = o == cursor
                if isCursor {
                    (active ? p.cursorBackground : p.inactiveCursorBackground).setFill()
                    (inText ? txt : low ? NSRect(x: hex.minX + cw, y: hex.minY, width: cw, height: lh) : hex).fill()
                    (active ? p.cursorBackground : p.border).setStroke()
                    NSBezierPath(rect: (inText ? hex : txt).insetBy(dx: 0.5, dy: 0.5)).stroke()
                }
                let plain = color
                if isCursor, active { color = p.cursorText }
                let s = NSMutableAttributedString(string: String(format: "%02X", b), attributes: [.font: font, .foregroundColor: inText ? plain : color])
                if isCursor, low, !inText { s.addAttribute(.foregroundColor, value: plain, range: NSRange(location: 0, length: 1)) }
                s.draw(at: NSPoint(x: hex.minX, y: y))
                (Self.character(b) as NSString).draw(at: NSPoint(x: txt.minX, y: y), withAttributes: [.font: font, .foregroundColor: inText ? color : plain])
            }
        }
        if bytes.count == 0 { ("Empty file" as NSString).draw(at: NSPoint(x: hexX(0), y: 4), withAttributes: [.font: font, .foregroundColor: p.chromeMuted]) }
    }
    private static func character(_ b: UInt8) -> String { b >= 32 && b < 127 ? String(UnicodeScalar(b)) : "·" }

    // MARK: Cursor

    var selection: ClosedRange<Int>? {
        guard bytes.count > 0 else { return nil }
        guard let a = anchor else { return cursor...cursor }
        return min(a, cursor)...max(a, cursor)
    }

    func go(_ to: Int, select: Bool = false, centre: Bool = false) {
        guard bytes.count > 0 else { return }
        if select { if anchor == nil { anchor = cursor } } else { anchor = nil }
        cursor = max(0, min(bytes.count - 1, to)); low = false
        let r = cursor / Self.row
        if r < top || r >= top + shown { top = centre ? r - shown / 2 : r < top ? r : r - shown + 1 }
        layoutRows(); onMove?()
    }
    func select(_ r: Range<Int>) { go(r.lowerBound, centre: true); if r.count > 1 { anchor = r.lowerBound; cursor = r.upperBound - 1 }; needsDisplay = true; onMove?() }

    override func keyDown(with e: NSEvent) {
        let m = e.modifierFlags.intersection([.command, .control, .option, .shift]), sel = m.contains(.shift), far = m.contains(.command) || m.contains(.control)
        let start = cursor - cursor % Self.row
        switch e.keyCode {
        case 123: if far { go(start, select: sel) } else if low, !sel { low = false; needsDisplay = true } else { go(cursor - 1, select: sel) }
        case 124: go(far ? start + Self.row - 1 : cursor + 1, select: sel)
        case 126: if far { go(0, select: sel) } else if cursor >= Self.row { go(cursor - Self.row, select: sel) }
        case 125: if far { go(bytes.count - 1, select: sel) } else if cursor + Self.row < bytes.count { go(cursor + Self.row, select: sel) }
        case 115: go(far ? 0 : start, select: sel)
        case 119: go(far ? bytes.count - 1 : start + Self.row - 1, select: sel)
        case 116: let t = top; go(cursor - shown * Self.row < 0 ? cursor % Self.row : cursor - shown * Self.row, select: sel); setTop(t - shown); reveal()
        case 121: let t = top; go(min(cursor + shown * Self.row, bytes.count - 1), select: sel); setTop(t + shown); reveal()
        case 48: inText.toggle(); low = false; needsDisplay = true; onMove?()
        case 51: go(cursor - 1)                                   // Backspace only moves: nothing can be deleted here
        default:
            guard m.isDisjoint(with: [.command, .control]), let c = e.characters, !c.isEmpty, c.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) })
            else { super.keyDown(with: e); return }
            type(c)
        }
    }
    private func reveal() { let r = cursor / Self.row; if r < top { setTop(r) } else if r >= top + shown { setTop(r - shown + 1) } }

    private func type(_ s: String) {
        guard editable, bytes.count > 0 else { NSSound.beep(); return }
        if anchor != nil, let r = selection { go(r.lowerBound) }
        if inText { let b = [UInt8](s.utf8); put(cursor, b); if cursor + b.count < bytes.count { go(cursor + b.count) }; return }
        for c in s {
            guard let d = c.hexDigitValue, c.isASCII else { NSSound.beep(); return }
            let old = bytes.bytes(cursor, 1)[0]
            put(cursor, [low ? (old & 0xF0) | UInt8(d) : (old & 0x0F) | UInt8(d << 4)])
            if low { if cursor + 1 < bytes.count { go(cursor + 1) } else { low = false } } else { low = true }
        }
        needsDisplay = true
    }

    private func put(_ at: Int, _ new: [UInt8]) {
        let b = Array(new.prefix(bytes.count - at))
        guard !b.isEmpty else { return }
        let old = bytes.bytes(at, b.count)
        history.registerUndo(withTarget: self) { v in v.put(at, old); v.go(at) }
        bytes.set(at, b)
        needsDisplay = true
        onChange?()
    }

    // MARK: Mouse

    private func offset(_ e: NSEvent, column: Bool) -> Int? {
        let p = convert(e.locationInWindow, from: nil)
        let r = top + Int(floor((p.y - 4) / lh))
        if column { inText = p.x >= textX(0) - cw / 2 }
        var i: Int
        if inText { i = Int(floor((p.x - textX(0)) / cw)) }
        else { let x = (p.x - hexX(0) + cw / 2) / cw; i = Int(floor((x >= 24 ? x - 1 : x) / 3)) }
        i = max(0, min(Self.row - 1, i))
        return bytes.count == 0 ? nil : max(0, min(bytes.count - 1, max(0, r) * Self.row + i))
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        if let o = offset(e, column: !e.modifierFlags.contains(.shift)) { go(o, select: e.modifierFlags.contains(.shift)) }
    }
    override func mouseDragged(with e: NSEvent) { if let o = offset(e, column: false), o != cursor { go(o, select: true) } }

    // MARK: Commands

    @objc func copy(_ sender: Any?) {
        guard let r = selection else { NSSound.beep(); return }
        guard r.count <= 16 << 20 else { onMessage?("Too much to copy: at most 16 MB"); NSSound.beep(); return }
        let b = bytes.bytes(r.lowerBound, r.count)
        EditorTextView.clipboard.clearContents()
        EditorTextView.clipboard.setString(inText ? String(data: Data(b), encoding: .utf8) ?? String(data: Data(b), encoding: .isoLatin1)! : b.map { String(format: "%02X", $0) }.joined(separator: " "), forType: .string)
    }
    @objc func paste(_ sender: Any?) {
        guard editable, let s = EditorTextView.clipboard.string(forType: .string), let r = selection else { NSSound.beep(); return }
        guard let b = inText ? [UInt8](s.utf8) : Self.parseHex(s), !b.isEmpty else { onMessage?("The clipboard holds no hex digits"); NSSound.beep(); return }
        put(r.lowerBound, b)
        if b.count > bytes.count - r.lowerBound { onMessage?("Pasted up to the end of the file") }
        go(r.lowerBound + b.count)
    }
    override func selectAll(_ sender: Any?) { guard bytes.count > 0 else { return }; anchor = 0; cursor = bytes.count - 1; low = false; needsDisplay = true; onMove?() }
    @objc func undo(_ sender: Any?) { if history.canUndo { history.undo() } else { NSSound.beep() } }
    @objc func redo(_ sender: Any?) { if history.canRedo { history.redo() } else { NSSound.beep() } }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(undo(_:)): return history.canUndo
        case #selector(redo(_:)): return history.canRedo
        case #selector(paste(_:)): return editable
        default: return true
        }
    }

    /// "4D 5A", "4d5a", "0x4D, 0x5A"
    static func parseHex(_ s: String) -> [UInt8]? {
        var d: [UInt8] = []
        for w in s.split(whereSeparator: { $0.isWhitespace || ",;".contains($0) }) {
            let w = w.lowercased().hasPrefix("0x") ? w.dropFirst(2) : w
            guard w.count % 2 == 0, w.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
            var i = w.startIndex
            while i < w.endIndex { let n = w.index(i, offsetBy: 2); d.append(UInt8(w[i..<n], radix: 16)!); i = n }
        }
        return d
    }

    override func performTextFinderAction(_ sender: Any?) {
        switch NSTextFinder.Action(rawValue: (sender as? NSMenuItem)?.tag ?? 1) {
        case .nextMatch: search(find, backwards: false)
        case .previousMatch: search(find, backwards: true)
        default: onSearch?(false)
        }
    }

    func search(_ what: [UInt8], backwards: Bool) {
        guard !what.isEmpty else { onSearch?(false); return }
        find = what
        searchNumber += 1
        let n = searchNumber, b = bytes, c = bytes.changes
        let from = backwards ? (selection?.lowerBound ?? 0) : (selection?.lowerBound ?? 0) + (anchor != nil || cursor > 0 ? 1 : 0)
        if b.count > 64 << 20 { onMessage?("Searching…") }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = b.find(what, from: from, backwards: backwards, changes: c) { DispatchQueue.main.sync { self?.searchNumber != n } }
            DispatchQueue.main.async {
                guard let self, self.searchNumber == n else { return }
                if let r { self.select(r..<r + what.count) } else { self.onMessage?("Not found"); NSSound.beep() }
            }
        }
    }
}
