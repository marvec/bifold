import AppKit

/// The editor's text: plain, with the keys programmers and mc users expect. ⇧ with any cursor key selects, as everywhere on the Mac.
final class EditorTextView: NSTextView {
    /// What Tab types, guessed from the file.
    var indent = "\t"

    static func make() -> (EditorTextView, NSLayoutManager, NSTextStorage) {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let box = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(box)
        layout.allowsNonContiguousLayout = true          // a long file opens without laying all of it out
        let v = EditorTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 100), textContainer: box)
        v.isRichText = false; v.importsGraphics = false; v.allowsUndo = true
        v.usesFindBar = true; v.isIncrementalSearchingEnabled = true
        v.isAutomaticQuoteSubstitutionEnabled = false; v.isAutomaticDashSubstitutionEnabled = false; v.isAutomaticTextReplacementEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false; v.isContinuousSpellCheckingEnabled = false; v.isGrammarCheckingEnabled = false
        v.isAutomaticLinkDetectionEnabled = false; v.isAutomaticDataDetectionEnabled = false; v.smartInsertDeleteEnabled = false
        v.isAutomaticTextCompletionEnabled = false
        v.textContainerInset = NSSize(width: 4, height: 4)
        v.isVerticallyResizable = true
        v.minSize = .zero; v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        return (v, layout, storage)
    }

    func setWrap(_ on: Bool, in scroll: NSScrollView) {
        scroll.hasHorizontalScroller = !on
        isHorizontallyResizable = !on
        autoresizingMask = on ? [.width] : [.width, .height]
        textContainer?.widthTracksTextView = on
        let w = scroll.contentSize.width
        if on { setFrameSize(NSSize(width: w, height: frame.height)); textContainer?.size = NSSize(width: max(20, w - textContainerInset.width * 2), height: .greatestFiniteMagnitude) }
        else { textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude) }
        needsDisplay = true
    }

    static func guessIndent(_ s: NSString) -> String {
        var tabs = 0, spaces: [Int: Int] = [:], run = 0, start = true
        (s.substring(to: min(s.length, 60000)) as NSString).eachUnit { c in
            if c == 10 { start = true; run = 0; return }
            guard start else { return }
            if c == 9, run == 0 { tabs += 1; start = false } else if c == 32 { run += 1 } else { if run > 1, c != 42 { spaces[run, default: 0] += 1 }; start = false }
        }
        let total = spaces.values.reduce(0, +)
        guard total > tabs else { return "\t" }
        // the widest step most of the indented lines are a multiple of
        for w in [8, 4, 3, 2] where spaces.filter({ $0.key % w == 0 }).values.reduce(0, +) * 10 >= total * 8 { return String(repeating: " ", count: w) }
        return "  "
    }

    // MARK: Keys

    override func keyDown(with e: NSEvent) {
        let m = e.modifierFlags.intersection([.command, .control, .option, .shift]), sel = m.contains(.shift)
        if m.subtracting(.shift).isEmpty {
            switch e.keyCode {
            case 115: if sel { moveToBeginningOfLineAndModifySelection(nil) } else { moveToBeginningOfLine(nil) }; return      // Home
            case 119: if sel { moveToEndOfLineAndModifySelection(nil) } else { moveToEndOfLine(nil) }; return                  // End
            case 116: if sel { pageUpAndModifySelection(nil) } else { pageUp(nil) }; return
            case 121: if sel { pageDownAndModifySelection(nil) } else { pageDown(nil) }; return
            case 114: if sel { paste(nil); return }                                                                           // ⇧Insert
            default: break
            }
        }
        if m.subtracting(.shift) == .control || m.subtracting(.shift) == .command {
            switch e.keyCode {
            case 115: if sel { moveToBeginningOfDocumentAndModifySelection(nil) } else { moveToBeginningOfDocument(nil) }; return
            case 119: if sel { moveToEndOfDocumentAndModifySelection(nil) } else { moveToEndOfDocument(nil) }; return
            case 114: if m == .control { copy(nil); return }                                                                  // ⌃Insert
            default: break
            }
        }
        super.keyDown(with: e)
    }

    override func insertNewline(_ sender: Any?) {
        let s = string as NSString, at = selectedRange().location
        let start = s.lineRange(for: NSRange(location: at, length: 0)).location
        var e = start
        while e < at, s.character(at: e) == 32 || s.character(at: e) == 9 { e += 1 }
        insertText("\n" + s.substring(with: NSRange(location: start, length: e - start)), replacementRange: selectedRange())
    }

    override func insertTab(_ sender: Any?) {
        let sel = selectedRange(), s = string as NSString
        if sel.length > 0, s.substring(with: sel).contains("\n") { shiftLines(out: false); return }
        guard indent != "\t" else { insertText("\t", replacementRange: sel); return }
        let column = sel.location - s.lineRange(for: NSRange(location: sel.location, length: 0)).location
        insertText(String(repeating: " ", count: indent.count - column % indent.count), replacementRange: sel)
    }
    override func insertBacktab(_ sender: Any?) { shiftLines(out: true) }

    private func shiftLines(out: Bool) {
        let s = string as NSString, sel = selectedRange()
        var r = s.lineRange(for: sel)
        // the last line's end stays out, so that the text after it isn't touched
        if r.length > 0, s.character(at: NSMaxRange(r) - 1) == 10 { r.length -= 1 }
        let lines = s.substring(with: r).components(separatedBy: "\n").map { l -> String in
            if !out { return l.isEmpty ? l : indent + l }
            if l.hasPrefix("\t") { return String(l.dropFirst()) }
            return String(l.dropFirst(min(indent == "\t" ? 4 : indent.count, l.prefix { $0 == " " }.count)))
        }
        let new = lines.joined(separator: "\n"), old = s.substring(with: r)
        guard new != old, shouldChangeText(in: r, replacementString: new) else { return }
        textStorage?.replaceCharacters(in: r, with: new)
        didChangeText()
        let n = (new as NSString).length
        if sel.length > 0 { setSelectedRange(NSRange(location: r.location, length: n)) }
        else { setSelectedRange(NSRange(location: max(r.location, sel.location + n - r.length), length: 0)) }
    }

    /// Tests use one of their own instead of the user's clipboard.
    static var clipboard = NSPasteboard.general
    override func copy(_ sender: Any?) {
        if Self.clipboard === NSPasteboard.general { super.copy(sender); return }
        Self.clipboard.clearContents()
        Self.clipboard.setString((string as NSString).substring(with: selectedRange()), forType: .string)
    }
    override func cut(_ sender: Any?) {
        if Self.clipboard === NSPasteboard.general { super.cut(sender); return }
        copy(sender); delete(sender)
    }

    /// Plain text only, with this editor's line ends.
    override func paste(_ sender: Any?) {
        guard isEditable, let s = Self.clipboard.string(forType: .string) else { NSSound.beep(); return }
        insertText(s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"), replacementRange: selectedRange())
        scrollRangeToVisible(selectedRange())
    }
    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func complete(_ sender: Any?) {}
}

/// Line numbers beside the text. A wrapped line has one, at its first row.
final class LineNumberView: NSView {
    weak var text: NSTextView?
    weak var lines: Highlighter?
    var font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    override var isFlipped: Bool { true }

    var neededWidth: CGFloat {
        let digits = max(3, String(lines?.starts.count ?? 1).count)
        return ceil(CGFloat(digits) * ("0" as NSString).size(withAttributes: [.font: font]).width) + 16
    }

    override func draw(_ dirty: NSRect) {
        let p = ThemeManager.shared.palette
        p.panelBackground.setFill(); bounds.fill()
        p.border.withAlphaComponent(0.6).setFill(); NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        guard let tv = text, let lines, let lm = tv.layoutManager, let box = tv.textContainer, let clip = tv.enclosingScrollView?.contentView else { return }
        let origin = tv.textContainerOrigin, top = clip.bounds.minY
        let current = lines.line(at: min(tv.selectedRange().location, tv.textStorage?.length ?? 0))
        func number(_ n: Int, _ r: NSRect) {
            let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: n == current ? p.panelText : p.hiddenText]
            let s = "\(n + 1)" as NSString, size = s.size(withAttributes: a)
            s.draw(at: NSPoint(x: bounds.width - 9 - size.width, y: r.minY + origin.y - top + (r.height - size.height) / 2), withAttributes: a)
        }
        let length = tv.textStorage?.length ?? 0
        if length > 0 {
            let glyphs = lm.glyphRange(forBoundingRect: clip.bounds.offsetBy(dx: -origin.x, dy: -origin.y), in: box)
            let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            var n = lines.line(at: chars.location)
            while n < lines.starts.count, lines.starts[n] < length, lines.starts[n] <= NSMaxRange(chars) {
                number(n, lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: lines.starts[n]), effectiveRange: nil))
                n += 1
            }
        }
        // the empty line at the very end has no characters
        if lines.starts.last == length {
            let r = lm.extraLineFragmentRect
            if r.height > 0 { number(lines.starts.count - 1, r) } else if length == 0 { number(0, NSRect(x: 0, y: 0, width: 0, height: lm.defaultLineHeight(for: tv.font ?? font))) }
        }
    }

    override func mouseDown(with e: NSEvent) {
        guard let tv = text, let lines else { return }
        let y = convert(e.locationInWindow, from: nil).y + (tv.enclosingScrollView?.contentView.bounds.minY ?? 0)
        let i = tv.characterIndexForInsertion(at: NSPoint(x: 0, y: y)), n = lines.line(at: min(i, tv.textStorage?.length ?? 0))
        let end = n + 1 < lines.starts.count ? lines.starts[n + 1] : tv.textStorage?.length ?? 0
        tv.setSelectedRange(NSRange(location: lines.starts[n], length: end - lines.starts[n]))
        window?.makeFirstResponder(tv)
    }
}
