import AppKit
import Quartz
import UniformTypeIdentifiers

/// Text view of the preview: read-only, and the cursor keys scroll it instead of moving a caret.
final class PreviewTextView: NSTextView {
    weak var pane: PreviewPane?
    override func keyDown(with event: NSEvent) {
        if pane?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }
    override func becomeFirstResponder() -> Bool {
        let r = super.becomeFirstResponder(); if r { pane?.panel?.didFocus() }; return r
    }
}

/// The "Preview" panel type: shows the file under the cursor of the other panel.
/// Text is drawn in the skin's panel font, images are decoded at the size shown,
/// everything else (PDF, Office and iWork documents, video, audio…) goes to Quick Look.
final class PreviewPane: NSView {
    weak var panel: PanelController?

    private let textScroll = NSScrollView()
    // TextKit 1: TextKit 2 takes seconds to draw one very long line, such as a minified script
    private let textView = PreviewTextView(usingTextLayoutManager: false)
    private let imageView = NSImageView()
    private let message = NSTextField(labelWithString: "")
    private var quickLook: QLPreviewView?

    private(set) var url: URL?
    private var shownKey = ""
    private var generation = 0

    static let textLimit = 1 << 20     // show at most the first 1 MB of a text file

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        textView.pane = self
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.textContainerInset = NSSize(width: 6, height: 4)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.scrollerStyle = .overlay
        textScroll.borderType = .noBorder

        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageAlignment = .alignCenter
        imageView.animates = true

        message.alignment = .center
        message.font = NSFont.systemFont(ofSize: 12)
        message.lineBreakMode = .byTruncatingMiddle

        for v in [textScroll, imageView, message] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        for v in [textScroll, imageView] as [NSView] {
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor),
                v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            message.centerYAnchor.constraint(equalTo: centerYAnchor),
            message.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            message.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
        applyTheme()
        show(nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { panel?.didFocus(); return true }
    override func keyDown(with event: NSEvent) {
        if handleKey(event) { return }
        super.keyDown(with: event)
    }

    /// The view that takes keyboard focus when the panel is focused.
    var focusView: NSView { textScroll.isHidden ? self : textView }

    /// What is on screen, for the status line and automation.
    private(set) var kind = "none"

    /// Panel keys first (Tab, F-keys…); the cursor keys then scroll the text.
    func handleKey(_ e: NSEvent) -> Bool {
        if panel?.handleKey(e) == true { return true }
        guard !textScroll.isHidden, e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let clip = textScroll.contentView
        let line = (textView.font?.boundingRectForFont.height ?? 16)
        let page = max(line, clip.bounds.height - line * 2)
        var y = clip.bounds.origin.y
        switch e.keyCode {
        case 125: y += line * 3
        case 126: y -= line * 3
        case 121, 49: y += page
        case 116: y -= page
        case 115: y = 0
        case 119: y = .greatestFiniteMagnitude
        default: return false
        }
        let maxY = max(0, textView.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: min(max(0, y), maxY)))
        textScroll.reflectScrolledClipView(clip)
        return true
    }

    func applyTheme() {
        let p = ThemeManager.shared.palette
        layer?.backgroundColor = p.panelBackground.cgColor
        textView.backgroundColor = p.panelBackground
        textView.textColor = p.panelText
        textView.font = p.panelFont
        textView.insertionPointColor = p.panelText
        textView.selectedTextAttributes = [.backgroundColor: p.cursorBackground, .foregroundColor: p.cursorText]
        textScroll.backgroundColor = p.panelBackground
        message.textColor = p.chromeMuted
        let ap = NSAppearance(named: p.skin.isDark ? .darkAqua : .aqua)
        appearance = ap
    }

    /// Shows a file (nil = nothing). The same unchanged file is not loaded twice.
    func show(_ u: URL?, emptyMessage: String = "") {
        let mtime = u.flatMap { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
        let key = u.map { $0.path + "|\(mtime?.timeIntervalSince1970 ?? 0)" } ?? "nil|" + emptyMessage
        guard key != shownKey else { return }
        shownKey = key
        url = u
        generation += 1
        let gen = generation
        guard let u else { display(.message(emptyMessage)); return }

        let scale = window?.backingScaleFactor ?? 2
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let content = PreviewPane.load(u, maxPixels: 2400, scale: scale)
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.display(content)
            }
        }
    }

    /// Forget what is shown (the panel left preview mode).
    func clear() {
        shownKey = ""; url = nil; generation += 1
        quickLook?.previewItem = nil
        display(.message(""))
    }

    enum Content {
        case message(String)
        case text(String, truncated: Bool)
        case image(NSImage)
        case quickLook(URL)
    }

    private func display(_ c: Content) {
        textScroll.isHidden = true
        imageView.isHidden = true
        message.isHidden = true
        quickLook?.isHidden = true
        let hadFocus = window?.firstResponder === textView || window?.firstResponder === self
        switch c {
        case .message(let m):
            kind = "none"
            message.stringValue = m
            message.isHidden = false
            imageView.image = nil
            quickLook?.previewItem = nil
        case .text(let s, let truncated):
            kind = "text"
            textView.string = truncated ? s + "\n\n… (only the first \(PreviewPane.textLimit >> 20) MB is shown)" : s
            applyTheme()
            textView.scroll(.zero)
            textScroll.isHidden = false
            imageView.image = nil
            quickLook?.previewItem = nil
        case .image(let img):
            kind = "image"
            imageView.image = img
            imageView.isHidden = false
            textView.string = ""
            quickLook?.previewItem = nil
        case .quickLook(let u):
            kind = "quicklook"
            textView.string = ""
            imageView.image = nil
            let q = quickLookView()
            q.isHidden = false
            q.previewItem = u as NSURL
        }
        if hadFocus, let w = window { w.makeFirstResponder(focusView) }
    }

    private func quickLookView() -> QLPreviewView {
        if let q = quickLook { return q }
        let q = QLPreviewView(frame: bounds, style: .normal)!
        q.shouldCloseWithWindow = false
        q.autostarts = false
        q.translatesAutoresizingMaskIntoConstraints = false
        addSubview(q, positioned: .below, relativeTo: message)
        NSLayoutConstraint.activate([
            q.topAnchor.constraint(equalTo: topAnchor), q.bottomAnchor.constraint(equalTo: bottomAnchor),
            q.leadingAnchor.constraint(equalTo: leadingAnchor), q.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        quickLook = q
        return q
    }

    // MARK: - Loading (background)

    static let rtfTypes: [UTType] = [.rtf, .rtfd, .flatRTFD, .html]

    static func load(_ u: URL, maxPixels: Int, scale: CGFloat) -> Content {
        let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .contentTypeKey, .isReadableKey])
        if rv?.isDirectory == true { return .quickLook(u) }
        if rv?.isReadable == false { return .message("No permission to read \(u.lastPathComponent)") }
        let type = rv?.contentType
        if let t = type, t.conforms(to: .image), let img = image(u, maxPixels: maxPixels, scale: scale) { return .image(img) }
        let isText = type.map { t in t.conforms(to: .text) && !rtfTypes.contains { t.conforms(to: $0) } } ?? false
        if isText || (type.map { !knownBinary($0) } ?? true) && looksLikeText(u) {
            if let (s, cut) = readText(u) { return .text(s, truncated: cut) }
        }
        return .quickLook(u)
    }

    /// Types Quick Look should show even if their first bytes happen to look like text.
    private static func knownBinary(_ t: UTType) -> Bool {
        [UTType.pdf, .image, .audiovisualContent, .archive, .executable, .spreadsheet, .presentation].contains { t.conforms(to: $0) }
            || rtfTypes.contains { t.conforms(to: $0) }
            || t.identifier.hasPrefix("com.microsoft.") || t.identifier.hasPrefix("com.apple.iwork") || t.identifier.hasPrefix("org.openxmlformats")
            || t.identifier.hasPrefix("org.oasis-open")
    }

    /// No NUL bytes and valid UTF-8 in the first 8 KB (a cut multi-byte character at the end is fine).
    private static func looksLikeText(_ u: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: u) else { return false }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 8192) else { return false }
        if d.isEmpty { return true }
        if d.contains(0) { return false }
        for cut in 0...3 where d.count > cut {
            if String(data: d.dropLast(cut), encoding: .utf8) != nil { return true }
        }
        return false
    }

    private static func readText(_ u: URL) -> (String, Bool)? {
        guard let h = try? FileHandle(forReadingFrom: u) else { return nil }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: textLimit + 1) else { return nil }
        let cut = d.count > textLimit
        let body = cut ? d.prefix(textLimit) : d
        if let s = String(data: body, encoding: .utf8) { return (s, cut) }
        for drop in 1...3 { if let s = String(data: body.dropLast(drop), encoding: .utf8) { return (s, cut) } }
        // not UTF-8: Windows-1250 covers Czech text, Latin-1 everything else
        if let s = String(data: body, encoding: .windowsCP1250) { return (s, cut) }
        return (String(decoding: body, as: UTF8.self), cut)
    }

    /// Decoded at the size it is shown, so large photos stay fast. Animated GIFs keep their animation.
    private static func image(_ u: URL, maxPixels: Int, scale: CGFloat) -> NSImage? {
        if u.pathExtension.lowercased() == "gif" { return NSImage(contentsOf: u) }
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return NSImage(contentsOf: u) }
        // the point size equals the original pixel size (capped), so small images are not blown up
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        var w = CGFloat(props?[kCGImagePropertyPixelWidth] as? Int ?? cg.width)
        var h = CGFloat(props?[kCGImagePropertyPixelHeight] as? Int ?? cg.height)
        if let o = props?[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }
        return NSImage(cgImage: cg, size: NSSize(width: w / scale, height: h / scale))
    }
}
