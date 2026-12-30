import AppKit

/// The path above a panel. Every folder in it can be clicked; when there isn't enough room,
/// the first ones move into a menu under "…".
final class PathBar: NSView {
    struct Part {
        let name: String
        /// Where a click goes; nil for what isn't a folder (the file in a preview).
        let url: URL?
    }

    /// From the root, or from "~" in the home folder. An archive is a folder too: "~/file.zip/inner/dir".
    static func parts(_ url: URL, isFile: Bool = false) -> [Part] {
        var out: [Part] = [], u = url.standardizedFileURL, file = isFile
        while true {
            let target = file ? nil : u
            file = false
            if u.path == NSHomeDirectory() { out.append(Part(name: "~", url: target)); break }
            if u.path == "/" { out.append(Part(name: "/", url: target)); break }
            let archive = target == nil ? nil : Archives.archive(forRoot: u)
            out.append(Part(name: (archive ?? u).lastPathComponent, url: target))
            u = (archive ?? u).deletingLastPathComponent().standardizedFileURL
        }
        return out.reversed()
    }

    /// `child` is the next folder on the path, where the cursor should be after going up.
    var onPick: ((_ url: URL, _ child: String?) -> Void)?
    var parts: [Part] = [] { didSet { hover = nil; toolTip = parts.count > 1 ? text : nil; invalidateIntrinsicContentSize(); refresh() } }
    var font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular) { didSet { if font != oldValue { invalidateIntrinsicContentSize(); refresh() } } }
    var color = NSColor.labelColor { didSet { needsDisplay = true } }

    private var text: String { parts.indices.map { parts[$0].name + slash($0) }.joined() }
    private func slash(_ i: Int) -> String { i == parts.count - 1 || parts[i].name == "/" ? "" : "/" }
    private func width(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) }

    /// index -1 is the "…"
    private var layoutCache: [(index: Int, rect: NSRect)]?
    private var pieces: [(index: Int, rect: NSRect)] {
        if let c = layoutCache { return c }
        var widths = parts.indices.map { width(parts[$0].name + slash($0)) }
        var first = 0, total = widths.reduce(0, +)
        let more = width("…/")
        if total > bounds.width + 0.5 {
            while first < parts.count - 1, more + total > bounds.width { total -= widths[first]; first += 1 }
            // a long name is shortened rather than hidden when there is room for a good piece of it
            let room = bounds.width - more - total
            if first > 0, room > 60 { first -= 1; widths[first] = min(widths[first], room) }
        }
        var x: CGFloat = 0, out: [(index: Int, rect: NSRect)] = []
        if first > 0 { out.append((-1, NSRect(x: 0, y: 0, width: more, height: bounds.height))); x = more }
        for i in first..<max(first, parts.count) {
            let w = min(widths[i], max(0, bounds.width - x))
            out.append((i, NSRect(x: x, y: 0, width: w, height: bounds.height)))
            x += w
        }
        layoutCache = out
        return out
    }
    private func refresh() { layoutCache = nil; needsDisplay = true; window?.invalidateCursorRects(for: self) }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize {
        NSSize(width: parts.indices.reduce(0) { $0 + width(parts[$1].name + slash($1)) }, height: ceil(font.ascender - font.descender) + 4)
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); refresh() }

    override func draw(_ dirty: NSRect) {
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingMiddle
        let h = ceil(font.ascender - font.descender)
        for (i, r) in pieces {
            let s = NSMutableAttributedString(string: i < 0 ? "…/" : parts[i].name + slash(i), attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
            if i == hover { s.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: i < 0 ? 1 : (parts[i].name as NSString).length)) }
            s.draw(with: NSRect(x: r.minX, y: ((bounds.height - h) / 2).rounded(), width: r.width + 0.5, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    // MARK: - Mouse

    private var hover: Int? { didSet { if hover != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    private func clickable(_ i: Int) -> Bool { i < 0 || (i < parts.count - 1 && parts[i].url != nil) }     // the last one is where the panel is
    private func index(_ e: NSEvent) -> Int? {
        let p = convert(e.locationInWindow, from: nil)
        return pieces.first { $0.rect.contains(p) && clickable($0.index) }?.index
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseMoved(with e: NSEvent) { hover = index(e) }
    override func mouseEntered(with e: NSEvent) { hover = index(e) }
    override func mouseExited(with e: NSEvent) { hover = nil }
    override func resetCursorRects() { for (i, r) in pieces where clickable(i) { addCursorRect(r, cursor: .pointingHand) } }

    override func mouseDown(with e: NSEvent) {
        guard let i = index(e) else { return }
        if i < 0 { popUpHidden(); return }
        // like a button: it counts when the mouse is released over the same folder
        guard let up = window?.nextEvent(matching: [.leftMouseUp]), index(up) == i else { return }
        pick(i)
    }

    private func pick(_ i: Int) {
        guard parts.indices.contains(i), let u = parts[i].url else { return }
        onPick?(u, i + 1 < parts.count ? parts[i + 1].name : nil)
    }

    /// The nearest folder first, as in Finder's menu in the title bar.
    private func popUpHidden() {
        let m = NSMenu(title: "Path")
        for i in (0..<(pieces.first { $0.index >= 0 }?.index ?? 0)).reversed() {
            let mi = NSMenuItem(title: parts[i].name, action: #selector(pickHidden(_:)), keyEquivalent: "")
            mi.target = self; mi.tag = i
            mi.image = NSImage(systemSymbolName: parts[i].name == "~" ? "house" : parts[i].name == "/" ? "internaldrive" : "folder", accessibilityDescription: nil)
            m.addItem(mi)
        }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 4), in: self)
    }
    @objc private func pickHidden(_ s: NSMenuItem) { pick(s.tag) }

    // MARK: - Accessibility

    private final class Element: NSAccessibilityElement {
        var press: (() -> Void)?
        override func accessibilityPerformPress() -> Bool { press?(); return press != nil }
    }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        pieces.map { i, r in
            let e = Element()
            e.setAccessibilityRole(clickable(i) ? .button : .staticText)
            e.setAccessibilityLabel(i < 0 ? "More folders" : parts[i].name)
            e.setAccessibilityParent(self)
            e.setAccessibilityFrameInParentSpace(NSRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height))
            if clickable(i) { e.press = { [weak self] in i < 0 ? self?.popUpHidden() : self?.pick(i) } }
            return e
        }
    }
}
