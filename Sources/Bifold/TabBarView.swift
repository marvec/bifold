import AppKit

/// Compact, skinnable tab strip. Used above each panel and above the terminal.
final class TabBarView: NSView {
    struct Tab { var title: String; var symbol: String?; var busy: Bool = false; var tooltip: String? }

    enum Style { case panel, terminal }
    private static let symbolWidth: CGFloat = 19

    var tabs: [Tab] = [] { didSet { needsLayout = true; needsDisplay = true } }
    var selectedIndex = 0 { didSet { needsDisplay = true } }
    var isActive = true { didSet { needsDisplay = true } }
    var style: Style = .panel
    var trailingText: String? { didSet { needsDisplay = true } }

    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onAdd: (() -> Void)?
    var onMenu: ((Int, NSEvent) -> Void)?

    private var tabRects: [NSRect] = []
    private var closeRects: [NSRect] = []
    private var addRect: NSRect = .zero
    private var hover: Int? { didSet { if hover != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 26) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(tracking!)
    }

    private var font: NSFont { NSFont.systemFont(ofSize: 11.5) }
    private var boldFont: NSFont { NSFont.systemFont(ofSize: 11.5, weight: .semibold) }

    private func layoutTabs() {
        tabRects = []; closeRects = []
        var x: CGFloat = 6
        let h = bounds.height
        let maxW: CGFloat = 200
        for (i, t) in tabs.enumerated() {
            let w = min(maxW, (t.symbol == nil ? 0 : Self.symbolWidth) + (t.title as NSString).size(withAttributes: [.font: i == selectedIndex ? boldFont : font]).width + 34)
            let r = NSRect(x: x, y: 3, width: w, height: h - 3)
            tabRects.append(r)
            closeRects.append(NSRect(x: r.maxX - 17, y: r.midY - 6, width: 12, height: 12))
            x += w + 2
        }
        addRect = NSRect(x: x + 2, y: 5, width: 20, height: h - 8)
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = ThemeManager.shared.palette
        layoutTabs()
        let bg = style == .terminal ? p.termBarBackground : p.chromeBackground
        let fg = style == .terminal ? p.termForeground : p.chromeText
        let muted = style == .terminal ? p.termBarText : p.chromeMuted
        bg.setFill(); bounds.fill()
        // bottom hairline
        (style == .terminal ? p.termBackground.mixed(with: p.termForeground, 0.12) : p.border).setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()

        for (i, t) in tabs.enumerated() {
            let r = tabRects[i]
            let sel = i == selectedIndex
            if sel {
                let fill = style == .terminal ? p.termBackground : p.panelBackground
                fill.setFill()
                let path = NSBezierPath(roundedRect: r.insetBy(dx: 0, dy: 0).offsetBy(dx: 0, dy: 0), xRadius: 5, yRadius: 5)
                path.fill()
                NSRect(x: r.minX, y: r.maxY - 6, width: r.width, height: 6).fill()
                // accent underline on the active panel / terminal
                (isActive ? p.accent : muted.withAlphaComponent(0.5)).setFill()
                NSRect(x: r.minX + 4, y: r.minY, width: r.width - 8, height: 2).fill()
            } else if hover == i {
                fg.withAlphaComponent(0.07).setFill()
                NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
            }
            var label = t.title
            let attrs: [NSAttributedString.Key: Any] = [
                .font: sel ? boldFont : font,
                .foregroundColor: sel ? fg : muted,
                .paragraphStyle: { let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byTruncatingMiddle; return ps }()
            ]
            if t.busy { label = "● " + label }
            var textRect = NSRect(x: r.minX + 9, y: r.minY + (r.height - 15) / 2, width: r.width - 30, height: 16)
            if let s = t.symbol, let img = NSImage(systemSymbolName: s, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: sel ? .semibold : .regular).applying(.init(paletteColors: [sel ? fg : muted]))) {
                img.draw(in: NSRect(x: textRect.minX + (Self.symbolWidth - 4 - img.size.width) / 2, y: r.midY - img.size.height / 2 + 0.5, width: img.size.width, height: img.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                textRect.origin.x += Self.symbolWidth; textRect.size.width -= Self.symbolWidth
            }
            (label as NSString).draw(in: textRect, withAttributes: attrs)
            if tabs.count > 1 && (hover == i || sel) {
                let c = closeRects[i]
                let x = NSBezierPath()
                x.move(to: NSPoint(x: c.minX + 3, y: c.minY + 3)); x.line(to: NSPoint(x: c.maxX - 3, y: c.maxY - 3))
                x.move(to: NSPoint(x: c.maxX - 3, y: c.minY + 3)); x.line(to: NSPoint(x: c.minX + 3, y: c.maxY - 3))
                muted.setStroke(); x.lineWidth = 1.2; x.stroke()
            }
        }
        // add button
        let plus = NSBezierPath()
        let a = addRect
        plus.move(to: NSPoint(x: a.midX - 4, y: a.midY)); plus.line(to: NSPoint(x: a.midX + 4, y: a.midY))
        plus.move(to: NSPoint(x: a.midX, y: a.midY - 4)); plus.line(to: NSPoint(x: a.midX, y: a.midY + 4))
        muted.setStroke(); plus.lineWidth = 1.3; plus.stroke()

        if let tt = trailingText {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular), .foregroundColor: muted]
            let s = (tt as NSString).size(withAttributes: attrs)
            let minX = (addRect.maxX + 10)
            let x = max(minX, bounds.maxX - s.width - 10)
            let w = bounds.maxX - 10 - x
            if w > 30 {
                let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byTruncatingHead; ps.alignment = .right
                var a2 = attrs; a2[.paragraphStyle] = ps
                (tt as NSString).draw(in: NSRect(x: x, y: (bounds.height - s.height) / 2 + 1, width: w, height: s.height), withAttributes: a2)
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hover = tabRects.firstIndex { $0.contains(pt) }
    }
    override func mouseExited(with event: NSEvent) { hover = nil }

    override func mouseDown(with event: NSEvent) {
        layoutTabs()
        let pt = convert(event.locationInWindow, from: nil)
        if addRect.insetBy(dx: -3, dy: -3).contains(pt) { onAdd?(); return }
        for (i, r) in tabRects.enumerated() where r.contains(pt) {
            if tabs.count > 1 && closeRects[i].insetBy(dx: -2, dy: -2).contains(pt) { onClose?(i); return }
            if event.clickCount == 2 { onAdd?(); return }
            onSelect?(i); return
        }
        if event.clickCount == 2 { onAdd?() }
    }

    override func otherMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let i = tabRects.firstIndex(where: { $0.contains(pt) }), tabs.count > 1 { onClose?(i) }
    }

    override func rightMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let i = tabRects.firstIndex(where: { $0.contains(pt) }) { onMenu?(i, event) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
