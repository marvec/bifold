import AppKit

/// Folders to get back to quickly: mc's directory hotlist, also shown as a toolbar.
struct Bookmark: Codable, Equatable {
    var name: String
    /// As shown and typed: with ~, and through archives ("~/x.zip/inner").
    var path: String

    static let changed = Notification.Name("bookmarksChanged")

    static var all: [Bookmark] {
        get {
            if let d = UserDefaults.standard.data(forKey: "bookmarks"), let b = try? JSONDecoder().decode([Bookmark].self, from: d) { return b }
            return [Bookmark(name: "Home", path: "~")] + ["Desktop", "Documents", "Downloads"].map { Bookmark(name: $0, path: "~/" + $0) }
                + [Bookmark(name: "Applications", path: "/Applications")]
        }
        set {
            if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: "bookmarks") }
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static func path(for url: URL) -> String { ((Archives.displayPath(url) ?? url.path) as NSString).abbreviatingWithTildeInPath }

    var fullPath: String { Archives.resolve((path as NSString).expandingTildeInPath) }
    /// The folder, or the archive it is in when that isn't open; nil when it's gone (or its volume isn't mounted).
    var url: URL? {
        var p = fullPath, isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
        while p.count > 1 {
            p = (p as NSString).deletingLastPathComponent
            if FileManager.default.fileExists(atPath: p, isDirectory: &isDir) { return isDir.boolValue ? nil : URL(fileURLWithPath: p) }
        }
        return nil
    }

    /// The number keys of the main row, whatever the layout types with them.
    static func number(_ e: NSEvent) -> Int? { [18, 19, 20, 21, 23, 22, 26, 28, 25, 29].firstIndex(of: e.keyCode) }
    static func key(_ i: Int) -> String { i < 10 ? "\((i + 1) % 10)" : "" }
}

enum OpenPlace { case active, other, newTab }

extension MainWindowController {
    var showsBookmarkBar: Bool {
        get { UserDefaults.standard.object(forKey: "bookmarkBar") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "bookmarkBar") }
    }
    @objc func toggleBookmarkBar(_ sender: Any?) { showsBookmarkBar.toggle(); layoutBookmarkBar() }

    func openBookmark(_ i: Int, _ place: OpenPlace = .active) {
        let all = Bookmark.all
        guard all.indices.contains(i) else { NSSound.beep(); return }
        guard let u = all[i].url else {
            Dialogs.error("“\(all[i].name)” can't be found:\n\(all[i].path)", title: "Bookmark", window: window); return
        }
        if place == .newTab { activePanel.newTab() }
        open(u, in: place == .other ? otherPanel : activePanel)
    }

    // ⌃\
    @objc func showBookmarks(_ sender: Any?) {
        let m = NSMenu(title: "Bookmarks")
        fillBookmarks(m, letters: true)
        popUp(m, at: activePanel)
    }

    func fillBookmarks(_ m: NSMenu, letters: Bool) {
        m.removeAllItems()
        let all = Bookmark.all, keys = menuLetters(all.map { $0.name }), here = Bookmark.path(for: activePanel.currentURL)
        for (i, b) in all.enumerated() {
            let mi = NSMenuItem(title: b.name + (i < 10 ? "  (⌃\(Bookmark.key(i)))" : ""), action: #selector(pickBookmark(_:)), keyEquivalent: letters ? keys[i] : "")
            mi.keyEquivalentModifierMask = []
            mi.tag = i; mi.target = self; mi.toolTip = b.path
            mi.state = b.path == here ? .on : .off
            m.addItem(mi)
        }
        if !all.isEmpty { m.addItem(.separator()) }
        let add = NSMenuItem(title: "Add Current Folder…  (⌃X H)", action: #selector(addBookmark(_:)), keyEquivalent: ""); add.target = self
        m.addItem(add)
        let sub = NSMenu(title: "Edit")
        for (i, b) in all.enumerated() {
            let mi = NSMenuItem(title: b.name, action: #selector(editBookmarkItem(_:)), keyEquivalent: "")
            mi.tag = i; mi.target = self
            sub.addItem(mi)
        }
        let edit = NSMenuItem(title: "Edit Bookmark", action: nil, keyEquivalent: ""); edit.submenu = sub; edit.isEnabled = !all.isEmpty
        m.addItem(edit)
    }
    @objc private func pickBookmark(_ s: NSMenuItem) { openBookmark(s.tag) }
    @objc private func editBookmarkItem(_ s: NSMenuItem) { editBookmark(s.tag) }

    // ⌃X H
    @objc func addBookmark(_ sender: Any?) { addBookmark(activePanel.currentURL) }

    func addBookmark(_ url: URL, at position: Int? = nil) {
        let path = Bookmark.path(for: url)
        if let i = Bookmark.all.firstIndex(where: { $0.path == path }) { editBookmark(i); return }
        let name = path == "~" ? "Home" : path == "/" ? "/" : (path as NSString).lastPathComponent
        bookmarkDialog("Add bookmark", Bookmark(name: name, path: path), index: nil, position: position ?? Bookmark.all.count)
    }

    func editBookmark(_ i: Int) {
        guard Bookmark.all.indices.contains(i) else { return }
        bookmarkDialog("Edit bookmark", Bookmark.all[i], index: i, position: i)
    }

    private func bookmarkDialog(_ title: String, _ b: Bookmark, index: Int?, position: Int) {
        let d = Dialog(title)
        let name = d.field("&Name:", b.name)
        let path = d.field("&Folder:", b.path, history: "goto", path: activePanel.currentURL)
        let pos = d.fieldRow([("&Position in the toolbar:", "\(position + 1)", 50)])[0]
        d.onCancel = { d.close { self.activePanel.focus() } }
        var buttons: [(String, () -> Void)] = [(index == nil ? "&Add" : "&OK", {
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { d.showError("Enter a name"); return }
            var new = Bookmark(name: n, path: path.stringValue)
            // the folder of a disk that isn't connected now may stay as it is
            if new.path != b.path {
                let u = URL(fileURLWithPath: new.fullPath, relativeTo: self.activePanel.currentURL).standardizedFileURL
                var isDir: ObjCBool = false
                guard !new.path.isEmpty, FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else {
                    d.showError(new.path.isEmpty ? "Enter a folder" : "“\(new.path)” isn't a folder"); return
                }
                new.path = Bookmark.path(for: u)
            }
            guard let p = Int(pos.stringValue), p > 0 else { d.showError("The position is a number from 1"); return }
            var all = Bookmark.all
            if let i = index { all.remove(at: i) }
            all.insert(new, at: min(p - 1, all.count))
            Bookmark.all = all
            d.close { self.activePanel.focus() }
        })]
        if let i = index { buttons.append(("&Remove", { Bookmark.all.remove(at: i); d.close { self.activePanel.focus() } })) }
        buttons.append(("&Cancel", { d.onCancel?() }))
        d.buttons(buttons)
        d.present(on: window)
    }

    /// The menu of a bookmark in the toolbar (nil: beside them).
    func bookmarkMenu(_ i: Int?) -> NSMenu {
        let m = NSMenu()
        func add(_ t: String, _ s: Selector) {
            let mi = NSMenuItem(title: t, action: s, keyEquivalent: ""); mi.target = self; mi.tag = i ?? 0
            m.addItem(mi)
        }
        if i != nil {
            add("Open", #selector(pickBookmark(_:)))
            add("Open in Other Panel", #selector(openBookmarkInOther(_:)))
            add("Open in New Tab", #selector(openBookmarkInTab(_:)))
            m.addItem(.separator())
            add("Edit…", #selector(editBookmarkItem(_:)))
            add("Remove", #selector(removeBookmark(_:)))
            m.addItem(.separator())
        }
        add("Add Current Folder…  (⌃X H)", #selector(addBookmark(_:)))
        add("Hide Bookmark Toolbar", #selector(toggleBookmarkBar(_:)))
        return m
    }
    @objc private func openBookmarkInOther(_ s: NSMenuItem) { openBookmark(s.tag, .other) }
    @objc private func openBookmarkInTab(_ s: NSMenuItem) { openBookmark(s.tag, .newTab) }
    @objc private func removeBookmark(_ s: NSMenuItem) { if Bookmark.all.indices.contains(s.tag) { Bookmark.all.remove(at: s.tag) } }
}

/// The bookmarks above the panels, numbered like the function keys: ⌃1 … ⌃0.
/// Drag to reorder; a folder dropped here becomes a bookmark.
final class BookmarkBar: NSView {
    static let height: CGFloat = 25
    weak var main: MainWindowController?
    /// The active panel's folder: its bookmark is highlighted.
    var current = "" { didSet { if current != oldValue { needsDisplay = true } } }

    private var items: [Bookmark] = Bookmark.all
    private var rects: [NSRect] = []
    private var addRect = NSRect.zero, moreRect = NSRect.zero          // more: when they don't all fit
    private var hover: Int? { didSet { if hover != oldValue { needsDisplay = true } } }
    private var dropAt: Int? { didSet { if dropAt != oldValue { needsDisplay = true } } }
    private var pressed: Int?, pressPoint = NSPoint.zero, dragging = false
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        setAccessibilityLabel("Bookmarks")
        NotificationCenter.default.addObserver(forName: Bookmark.changed, object: nil, queue: .main) { [weak self] _ in self?.items = Bookmark.all; self?.arrange() }
        NotificationCenter.default.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in self?.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); arrange() }

    private let font = NSFont.systemFont(ofSize: 11.5)
    private let numberFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
    private func numberWidth(_ i: Int) -> CGFloat { i < 10 ? 13 : 0 }

    private func arrange() {
        rects = []; moreRect = .zero
        var x: CGFloat = 6
        let end = bounds.width - 54               // room for » and +
        for (i, b) in items.enumerated() {
            let w = min(170, ceil((b.name as NSString).size(withAttributes: [.font: font]).width) + numberWidth(i) + 17)
            if x + w > end { moreRect = NSRect(x: x, y: 2, width: 22, height: bounds.height - 4); x += 24; break }
            rects.append(NSRect(x: x, y: 2, width: w, height: bounds.height - 4))
            x += w + 3
        }
        addRect = NSRect(x: x + 1, y: 2, width: 22, height: bounds.height - 4)
        removeAllToolTips()
        for r in rects + [addRect, moreRect] where r.width > 0 { addToolTip(r, owner: self, userData: nil) }
        needsDisplay = true
    }

    @objc func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        if let i = index(at: point) { return items[i].path + (i < 10 ? "  (⌃\(Bookmark.key(i)))" : "") }
        return addRect.contains(point) ? "Bookmark the current folder (⌃X H)" : "All bookmarks (⌃\\)"
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = ThemeManager.shared.palette
        p.chromeBackground.setFill(); bounds.fill()
        p.border.setFill(); NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        for (i, r) in rects.enumerated() {
            let here = items[i].path == current, lit = pressed == i && dragging
            if here || lit || hover == i {
                (here ? p.panelBackground : p.chromeText.withAlphaComponent(lit ? 0.16 : 0.08)).setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            }
            let n = numberWidth(i)
            if n > 0 { (Bookmark.key(i) as NSString).draw(at: NSPoint(x: r.minX + 7, y: r.minY + 3), withAttributes: [.font: numberFont, .foregroundColor: here ? p.accent : p.chromeMuted]) }
            (items[i].name as NSString).draw(in: NSRect(x: r.minX + 8 + n, y: r.minY + 3, width: r.width - n - 13, height: 16),
                                             withAttributes: [.font: font, .foregroundColor: here ? p.panelText : p.chromeText, .paragraphStyle: para])
        }
        let muted: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: p.chromeMuted]
        ("+" as NSString).draw(at: NSPoint(x: addRect.minX + 6, y: 2), withAttributes: muted)
        if moreRect.width > 0 { ("»" as NSString).draw(at: NSPoint(x: moreRect.minX + 6, y: 1), withAttributes: muted) }
        if let i = dropAt {
            p.accent.setFill()
            NSRect(x: (i < rects.count ? rects[i].minX : rects.last?.maxX ?? 4) - 2, y: 3, width: 2, height: bounds.height - 6).fill()
        }
    }

    private func index(at pt: NSPoint) -> Int? { rects.firstIndex { $0.contains(pt) } }
    private func point(_ e: NSEvent) -> NSPoint { convert(e.locationInWindow, from: nil) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseMoved(with e: NSEvent) { hover = index(at: point(e)) }
    override func mouseExited(with e: NSEvent) { hover = nil }

    override func mouseDown(with e: NSEvent) {
        let pt = point(e)
        if addRect.contains(pt) { main?.addBookmark(nil) }
        else if moreRect.contains(pt) { main?.showBookmarks(nil) }
        else { pressed = index(at: pt); pressPoint = pt; dragging = false }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let from = pressed else { return }
        let pt = point(e)
        if !dragging, abs(pt.x - pressPoint.x) < 5 { return }
        dragging = true; hover = nil
        // swap once the pointer is over the other one's half, so items of different widths don't flicker
        if let to = index(at: NSPoint(x: pt.x, y: bounds.midY)), to != from, to > from ? pt.x > rects[to].midX : pt.x < rects[to].midX {
            items.insert(items.remove(at: from), at: to)
            pressed = to
            arrange()
        }
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        guard let i = pressed else { return }
        let moved = dragging
        pressed = nil; dragging = false; needsDisplay = true
        if moved { if items != Bookmark.all { Bookmark.all = items }; return }
        guard index(at: point(e)) == i else { return }
        main?.openBookmark(i, e.modifierFlags.contains(.command) ? .newTab : e.modifierFlags.contains(.option) ? .other : .active)
    }
    override func otherMouseUp(with e: NSEvent) { if let i = index(at: point(e)) { main?.openBookmark(i, .newTab) } }
    override func menu(for e: NSEvent) -> NSMenu? { main?.bookmarkMenu(index(at: point(e))) }

    // MARK: Folders dropped from a panel or Finder

    private func folder(_ info: NSDraggingInfo) -> URL? {
        let u = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard u?.count == 1, let f = u?.first, (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        return f
    }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { draggingUpdated(info) }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        guard folder(info) != nil else { dropAt = nil; return [] }
        let x = convert(info.draggingLocation, from: nil).x
        dropAt = rects.firstIndex { x < $0.midX } ?? rects.count
        // panels offer copy and move only
        return info.draggingSourceOperationMask.contains(.link) ? .link : .copy
    }
    override func draggingExited(_ info: NSDraggingInfo?) { dropAt = nil }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let at = dropAt
        dropAt = nil
        guard let u = folder(info) else { return false }
        DispatchQueue.main.async { self.main?.addBookmark(u, at: at) }
        return true
    }
}
