import AppKit
import Quartz

/// The title bar is transparent and covered by our views, so double-clicks there never reach AppKit's own handling:
/// do what System Settings › Desktop & Dock › "Double-click a window's title bar to" says (zoom by default).
final class MainWindow: NSWindow {
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown, e.clickCount == 2, e.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            let titlebarHeight = frame.height - contentLayoutRect.height
            let onButton = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].contains { t in
                guard let b = standardWindowButton(t), let sv = b.superview else { return false }
                return b.frame.insetBy(dx: -2, dy: -2).contains(sv.convert(e.locationInWindow, from: nil))
            }
            if !onButton, e.locationInWindow.y >= frame.height - titlebarHeight {
                switch UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleActionOnDoubleClick"] as? String {
                case "Minimize": performMiniaturize(nil)
                case "None": break
                default: performZoom(nil)        // "Maximize" / "Fill" / unset
                }
                return
            }
        }
        super.sendEvent(e)
    }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate, PanelDelegate, TerminalAreaDelegate {
    /// Closing the window quits, so it asks first while files are being copied or edited.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if FileJob.active.isEmpty, Editor.unsaved.isEmpty { return true }
        NSApp.terminate(nil); return false
    }

    private var appState = AppState.load()
    private(set) var left: PanelController!
    private(set) var right: PanelController!
    private let mainSplit = NSSplitView()
    private let panelsSplit = NSSplitView()
    private let terminal = TerminalArea()
    private let keyBar = FunctionKeyBar()
    private let bookmarkBar = BookmarkBar()
    private var bookmarkBarHeight: NSLayoutConstraint!
    private var programmaticSplit = false
    private var saveWork: DispatchWorkItem?

    /// True while the user has typed into the command line from the panels (mc behaviour:
    /// typing goes to the shell; + - * only select files when the line is empty).
    /// The current terminal's command line has text: Tab, arrows, +, - etc. then go to the shell.
    private var commandLineDirty: Bool {
        get { terminal.current?.hasInput ?? false }
        set { terminal.current?.hasInput = newValue }
    }
    /// Directory the shell should move to once it is back at a prompt.
    private var pendingShellDir: String?
    /// Paths we pushed to the shell ourselves, so their OSC 7 echoes don't bounce back.
    private var recentlyPushed: [String: Date] = [:]
    private var syncTimer: Timer?
    /// F4 / user-menu editor runs: 0 = idle, 1 = waiting for the program to start, 2 = running.
    private var commandWatch = 0
    private var commandWatchStarted = Date.distantPast
    private var restoreLayoutAfterCommand: Bool {
        get { commandWatch != 0 }
        set { commandWatch = newValue ? 1 : 0; commandWatchStarted = Date() }
    }
    private var firstResponderObserver: NSKeyValueObservation?

    var syncShellWithPanel: Bool {
        get { UserDefaults.standard.object(forKey: "syncShell") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "syncShell") }
    }
    var followShellInPanel: Bool {
        get { UserDefaults.standard.object(forKey: "followShell") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "followShell") }
    }

    var activePanel: PanelController { appState.activeRight ? right : left }
    var otherPanel: PanelController { appState.activeRight ? left : right }

    init() {
        let w = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Bifold"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        UpdateButton.install(in: w)
        w.minSize = NSSize(width: 700, height: 420)
        w.setFrameAutosaveName("BifoldMain")
        w.tabbingMode = .disallowed
        super.init(window: w)
        w.delegate = self
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        guard let w = window else { return }
        let root = ThemedBackgroundView()
        root.kind = .chrome
        root.wantsLayer = true
        w.contentView = root

        left = PanelController(side: "left", state: appState.left)
        right = PanelController(side: "right", state: appState.right)
        left.delegate = self; right.delegate = self

        panelsSplit.isVertical = true
        panelsSplit.dividerStyle = .thin
        panelsSplit.delegate = self
        panelsSplit.addArrangedSubview(left.view)
        panelsSplit.addArrangedSubview(right.view)

        mainSplit.isVertical = false
        mainSplit.dividerStyle = .thin
        mainSplit.delegate = self
        mainSplit.addArrangedSubview(panelsSplit)
        mainSplit.addArrangedSubview(terminal)
        terminal.delegate = self

        keyBar.onKey = { [weak self] n in self?.functionKey(n, shift: false) }
        keyBar.onJobs = { [weak self] in self?.showJobs(nil) }

        bookmarkBar.main = self
        Editor.main = self
        bookmarkBarHeight = bookmarkBar.heightAnchor.constraint(equalToConstant: 0)

        for v in [bookmarkBar, mainSplit, keyBar] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            bookmarkBar.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            bookmarkBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bookmarkBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bookmarkBarHeight,
            mainSplit.topAnchor.constraint(equalTo: bookmarkBar.bottomAnchor),
            mainSplit.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            mainSplit.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            keyBar.topAnchor.constraint(equalTo: mainSplit.bottomAnchor),
            keyBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            keyBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            keyBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            keyBar.heightAnchor.constraint(equalToConstant: 22),
        ])

        layoutBookmarkBar()
        observeVolumes()

        let dirs = appState.terminalDirs.filter { FileManager.default.fileExists(atPath: $0) }
        for d in (dirs.isEmpty ? [activePanelPathFromState()] : dirs) { terminal.addSession(directory: d, focus: false) }
        terminal.select(min(appState.terminalSelected, terminal.sessions.count - 1), focus: false)

        left.isActive = !appState.activeRight
        right.isActive = appState.activeRight
        // the panel wins at startup: the shell follows it once its first prompt is up
        pendingShellDir = shellPath(activePanel)
        if appState.largeFraction < 0.4 || appState.largeFraction > 0.92 { appState.largeFraction = 0.66 }
        if appState.smallFraction < 0.1 || appState.smallFraction > 0.5 { appState.smallFraction = 0.28 }

        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: .themeChanged, object: nil)
        NotificationCenter.default.addObserver(forName: .archiveSaveFailed, object: nil, queue: .main) { [weak self] n in
            Dialogs.error(n.userInfo?["message"] as? String ?? "Couldn't save the archive", window: self?.window)
        }
        themeChanged()

        firstResponderObserver = w.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.firstResponderChanged() }
        }
        syncTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.syncTick() }
    }

    func layoutBookmarkBar() {
        bookmarkBar.isHidden = !showsBookmarkBar
        bookmarkBarHeight.constant = showsBookmarkBar ? BookmarkBar.height : 0
        bookmarkBar.current = Bookmark.path(for: activePanel.currentURL)
        guard launched else { return }
        window?.contentView?.layoutSubtreeIfNeeded()
        applySplit(animated: false)
    }

    private func activePanelPathFromState() -> String {
        let s = appState.activeRight ? appState.right : appState.left
        return s.tabs[min(s.selected, s.tabs.count - 1)].path
    }

    func showAndLayout() {
        showWindow(nil)
        window?.center()
        window?.setFrameUsingName("BifoldMain")
        window?.contentView?.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            self.window?.contentView?.layoutSubtreeIfNeeded()
            self.applySplit(animated: false)
            self.programmaticSplit = true
            self.panelsSplit.setPosition(self.panelsSplit.bounds.width / 2, ofDividerAt: 0)
            self.programmaticSplit = false
            self.launched = true
            self.activePanel.focus()
            self.refreshPreviews()
        }
        // the split view settles its subviews over a couple of layout passes after launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.applySplit(animated: false) }
    }

    @objc private func themeChanged() {
        window?.contentView?.needsDisplay = true
        window?.backgroundColor = ThemeManager.shared.palette.chromeBackground
        keyBar.needsDisplay = true
        mainSplit.needsDisplay = true
        panelsSplit.needsDisplay = true
    }

    // MARK: - Split / Ctrl-O

    private func applySplit(animated: Bool) {
        let h = mainSplit.bounds.height
        guard h > 100 else { return }
        let f = appState.largePanels ? appState.largeFraction : appState.smallFraction
        let pos = (h * f).rounded()
        programmaticSplit = true
        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.allowsImplicitAnimation = true
                self.mainSplit.setPosition(pos, ofDividerAt: 0)
                self.mainSplit.layoutSubtreeIfNeeded()
            }, completionHandler: { self.programmaticSplit = false; self.repaintAfterSplit() })
        } else {
            mainSplit.setPosition(pos, ofDividerAt: 0)
            programmaticSplit = false
            repaintAfterSplit()
        }
    }

    /// An animated divider move can leave the newly exposed part of the panels unpainted:
    /// lay everything out again at its final size and redraw it all.
    private func repaintAfterSplit() {
        mainSplit.needsLayout = true
        mainSplit.layoutSubtreeIfNeeded()
        func walk(_ v: NSView) {
            v.needsDisplay = true
            if let t = v as? NSTableView { t.tile() }
            v.subviews.forEach(walk)
        }
        walk(panelsSplit)
    }

    @objc func togglePanelSize(_ sender: Any? = nil) {
        appState.largePanels.toggle()
        applySplit(animated: true)
        scheduleSave()
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        splitView === mainSplit ? 120 : 220
    }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        splitView === mainSplit ? splitView.bounds.height - 90 : splitView.bounds.width - 220
    }
    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !programmaticSplit, (notification.object as? NSSplitView) === mainSplit,
              let ev = NSApp.currentEvent, ev.type == .leftMouseDragged, ev.window === window else { return }   // only user drags
        let h = mainSplit.bounds.height
        guard h > 0, let top = mainSplit.arrangedSubviews.first else { return }
        let f = max(0.1, min(0.92, top.frame.height / h))
        if appState.largePanels { appState.largeFraction = f } else { appState.smallFraction = f }
        scheduleSave()
    }
    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool { true }

    func windowDidResize(_ notification: Notification) {
        // keep the panels/terminal proportion of the current mode
        applySplit(animated: false)
    }

    // MARK: - Persistence

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    func save() {
        appState.left = left.sideState
        appState.right = right.sideState
        appState.terminalDirs = terminal.directories
        appState.terminalSelected = terminal.selected
        appState.save()
    }

    func windowWillClose(_ notification: Notification) { save(); NSApp.terminate(nil) }

    // MARK: - PanelDelegate

    /// AppKit hands the first table focus while the window is being shown; ignore that until our own focus call.
    private var launched = false

    func panelBecameActive(_ p: PanelController) {
        guard launched else { return }
        setActive(p === right)
    }

    private func setActive(_ rightActive: Bool) {
        if appState.activeRight != rightActive {
            appState.activeRight = rightActive
            scheduleSave()
            requestShellSync(shellPath(activePanel))
        }
        left.isActive = !rightActive
        right.isActive = rightActive
        bookmarkBar.current = Bookmark.path(for: activePanel.currentURL)
        left.updateTabs(); right.updateTabs()
    }

    func panel(_ p: PanelController, didChangeDirectory url: URL) {
        let folder = Archives.hostFolder(url).path
        rememberVolumeFolder(p, folder)
        if p === activePanel { requestShellSync(folder); bookmarkBar.current = Bookmark.path(for: url) }
        scheduleSave()
    }

    func panel(_ p: PanelController, showInOtherPanel url: URL) {
        let o = p === left ? right! : left!
        o.navigate(to: url)
    }

    func panelWantsVolumes(_ p: PanelController) { p.focus(); showVolumes(p) }

    func panelStateChanged(_ p: PanelController) { scheduleSave(); refreshPreviews() }

    // MARK: - Preview panels

    func panelCursorChanged(_ p: PanelController) {
        let o = p === left ? right! : left!
        if o.state.mode == .preview { o.showPreview(p.cursorItem) }
    }

    /// A preview panel shows the other panel's cursor file; two preview panels show nothing.
    private func refreshPreviews() {
        for (p, o) in [(left!, right!), (right!, left!)] where p.state.mode == .preview {
            if o.state.mode == .preview { p.showPreview(nil, emptyMessage: "Both panels are in preview mode") }
            else { p.showPreview(o.cursorItem) }
        }
    }

    // MARK: - Panel ↔ shell sync

    private func requestShellSync(_ path: String) {
        guard syncShellWithPanel else { return }
        pendingShellDir = path
        syncTick()
    }

    private func syncTick() {
        guard let s = terminal.current else { return }
        let now = Date()
        recentlyPushed = recentlyPushed.filter { now.timeIntervalSince($0.value) < 3 }
        if let d = pendingShellDir {
            if d == s.cwd { pendingShellDir = nil }
            else if s.isAtPrompt {
                if s.syncDirectory(d) { recentlyPushed[d] = now }
                pendingShellDir = nil
            }
        }
        if commandWatch == 1 && !s.isAtPrompt { commandWatch = 2 }
        if commandWatch == 1 && now.timeIntervalSince(commandWatchStarted) > 5 { commandWatch = 0 }   // never started
        if commandWatch == 2, s.isAtPrompt {
            commandWatch = 0
            if !appState.largePanels { togglePanelSize() }
            activePanel.reload()
            activePanel.focus()
        }
    }

    // MARK: - TerminalAreaDelegate

    func terminalArea(_ t: TerminalArea, switchedTo s: TerminalSession) {
        // switching terminal tabs moves the active panel to that terminal's directory
        if shellPath(activePanel) != s.cwd {
            pendingShellDir = nil
            activePanel.navigate(to: URL(fileURLWithPath: s.cwd, isDirectory: true))
            pendingShellDir = nil
        }
        scheduleSave()
    }

    func terminalArea(_ t: TerminalArea, directoryChanged s: TerminalSession) {
        guard followShellInPanel else { return }
        if recentlyPushed[s.cwd] != nil { recentlyPushed[s.cwd] = nil; return }
        if pendingShellDir != nil { return }   // a panel move is on its way to the shell
        if shellPath(activePanel) != s.cwd {
            activePanel.navigate(to: URL(fileURLWithPath: s.cwd, isDirectory: true))
            pendingShellDir = nil
        }
    }

    private func firstResponderChanged() {
        if terminal.isFocused { terminalAreaFocused(terminal) }
        terminal.refreshStatus()
    }

    func terminalAreaFocused(_ t: TerminalArea) {
        left.isActive = false; right.isActive = false
        left.updateTabs(); right.updateTabs()
    }

    func terminalAreaStateChanged(_ t: TerminalArea) { scheduleSave() }

    // MARK: - Keys

    private func sendToShell(_ s: String) { terminal.current?.type(s) }

    /// The mc key map for the panels. Returns true when the key was consumed.
    func panel(_ p: PanelController, handleKey e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = e.keyCode
        if ctrlXPending {
            ctrlXPending = false
            if !ctrlXKey(e) { NSSound.beep() }
            return true
        }
        if p.quickSearch != nil {
            if mods == .control && e.charactersIgnoringModifiers?.lowercased() == "s" { p.quickSearchNext(); return true }
            switch code {
            case 53: p.endQuickSearch(); return true                                   // Esc
            case 51: p.quickSearchBackspace(); return true                             // Backspace
            case 36, 76: p.endQuickSearch(); p.activateCursor(); return true           // Enter
            default: break
            }
            if mods.subtracting(.shift).isEmpty, let c = e.characters, !c.isEmpty,
               c.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7f && !(0xF700...0xF8FF).contains($0.value) }) {
                p.quickSearchType(c); return true
            }
            p.endQuickSearch()   // any other key ends the search and does its usual job
        }
        if let w = escPending {           // the key right after Esc
            w.cancel(); escPending = nil
            if code == 53 { escapeAction(p); return true }                          // Esc Esc: cancel at once
            if mods.isDisjoint(with: [.command, .control, .option]), metaKey(code: code, e: e, shift: mods.contains(.shift)) { return true }
            escapeAction(p)
        }
        if mods == .option || mods == [.option, .shift], metaKey(code: code, e: e, shift: mods.contains(.shift)) { return true }
        if mods == .command {
            switch e.charactersIgnoringModifiers {
            case "1": p.setMode(.list); return true
            case "2": p.setMode(.tree); return true
            case "3": p.setMode(.grid); return true
            case "4": p.setMode(.preview); return true
            case "=", "+": p.adjustGridSize(24); return true
            case "-": p.adjustGridSize(-24); return true
            default: return false
            }
        }
        if mods.contains(.command) { return false }
        // a preview panel has no cursor: the cursor keys scroll what it shows
        if p.state.mode == .preview, [125, 126, 123, 124, 115, 119, 116, 121].contains(code) { return false }

        if let f = Self.functionKeyNumber(e) {
            functionKey(f, shift: mods.contains(.shift))
            return true
        }

        switch code {
        case 48: // Tab
            if commandLineDirty { sendToShell("\t"); return true }
            setActive(!appState.activeRight); otherPanelFocusAfterSwitch(); return true
        case 36, 76: // Return
            if mods.contains(.control) || mods.contains(.option) {
                insertNamesIntoCommandLine(fullPath: mods.contains(.shift)); return true
            }
            if commandLineDirty { sendToShell("\r"); commandLineDirty = false; return true }
            p.activateCursor(); return true
        case 51: // Backspace: only edits the command line; it never leaves the directory
            if commandLineDirty { sendToShell("\u{7f}") }
            return true
        case 53: // Esc — as in mc, also a Meta prefix: Esc O / Esc Enter; on its own it acts after a short pause
            let w = DispatchWorkItem { [weak self, weak p] in
                guard let self, let p else { return }
                self.escPending = nil; self.escapeAction(p)
            }
            escPending = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
            return true
        case 114: // Insert / Help key
            p.toggleMark(); return true
        case 115: p.setCursor(0); return true                       // Home
        case 119: p.setCursor(p.rowCount - 1); return true          // End
        case 116: p.moveCursor(-pageRows(p)); return true           // Page up
        case 121: p.moveCursor(pageRows(p)); return true            // Page down
        case 126, 125: // Up / Down
            if mods.contains(.shift) {
                p.toggleMark(advance: false)
                p.moveCursor(code == 126 ? -1 : 1); return true
            }
            if p.state.mode == .grid { return false }
            p.moveCursor(code == 126 ? -1 : 1); return true
        case 123, 124: // Left / Right
            if commandLineDirty { sendToShell(code == 123 ? "\u{1b}[D" : "\u{1b}[C"); return true }
            if p.state.mode == .tree { p.expandOrCollapse(code == 124); return true }
            if p.state.mode == .grid { return false }
            if code == 123 { p.goUp() } else if let it = p.cursorItem, it.isDirectory { p.activateCursor() }
            return true
        default: break
        }

        if mods == .control {
            if let n = Bookmark.number(e) { openBookmark(n); return true }                       // ⌃1 … ⌃0
            if code == 42 || e.charactersIgnoringModifiers == "\\" { showBookmarks(nil); return true }   // ⌃\
        }
        if mods.contains(.control) {
            switch e.charactersIgnoringModifiers?.lowercased() {
            case " ": p.computeDirSize(forCursor: true); return true
            case "t": p.toggleMark(); return true
            case "s": p.startQuickSearch(); return true
            case "u": swapPanels(); return true
            case "r": p.reload(); otherPanel.reload(); return true
            case "c": if commandLineDirty { sendToShell("\u{03}"); commandLineDirty = false }; return true
            case "x": ctrlXPending = true; return true
            case "l": sendToShell("\u{0c}"); return true
            case "p", "n":
                // command history, as in mc
                sendToShell(e.charactersIgnoringModifiers?.lowercased() == "p" ? "\u{1b}[A" : "\u{1b}[B"); commandLineDirty = true; return true
            default: return true
            }
        }

        guard let chars = e.characters, !chars.isEmpty else { return false }
        // ⌥ is allowed: on Czech and other layouts * is ⌥8, so the character decides, not the key
        if !commandLineDirty && mods.isDisjoint(with: [.command, .control]) {
            switch chars {
            case "+": selectGroup(mark: true); return true
            case "-", "\\": selectGroup(mark: false); return true
            case "*": p.invertMarks(); return true
            default: break
            }
        }
        // Everything else is typed into the shell's command line
        if chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7f }) {
            if !commandLineDirty && chars == " " { return true }
            sendToShell(chars)
            commandLineDirty = true
            return true
        }
        return false
    }

    private func otherPanelFocusAfterSwitch() { activePanel.focus() }

    private var escPending: DispatchWorkItem?
    private var ctrlXPending = false

    /// What a lone Esc does: clear the typed command, else the marks.
    private func escapeAction(_ p: PanelController) {
        if commandLineDirty { sendToShell("\u{15}"); commandLineDirty = false; return }
        if !p.marked.isEmpty { p.clearMarks() }
    }

    /// Meta (Esc-prefixed or ⌥) panel commands. Returns true when the key was one.
    private func metaKey(code: UInt16, e: NSEvent, shift: Bool) -> Bool {
        switch code {
        case 31, 36, 76:        // O, Enter: put the highlighted file name(s) into the command line (⇧ = full path)
            insertNamesIntoCommandLine(fullPath: shift); return true
        case 122: showVolumes(left); return true            // F1, F2
        case 120: showVolumes(right); return true
        default: return false
        }
    }

    private func pageRows(_ p: PanelController) -> Int {
        max(1, Int(p.view.bounds.height / 20) - 4)
    }

    static func functionKeyNumber(_ e: NSEvent) -> Int? {
        let map: [UInt16: Int] = [122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10, 103: 11, 111: 12]
        return map[e.keyCode]
    }

    func functionKey(_ n: Int, shift: Bool) {
        let p = activePanel
        switch n {
        case 1: showHelp(nil)
        case 2: showUserMenu()
        case 3: viewFile(nil)
        case 4: edit(builtin: Editor.isDefault != shift)
        case 5: copyFiles(nil)
        case 6: if shift { renameInPlace(nil) } else { moveFiles(nil) }
        case 7: makeDirectory(nil)
        case 8: if shift { deleteFiles(permanent: true) } else { deleteFiles(permanent: false) }
        case 9: showPullDownMenu()
        case 10: NSApp.terminate(nil)
        default: break
        }
        _ = p
    }

    // MARK: - Commands

    @objc func focusTerminalToggle(_ sender: Any?) {
        if terminal.isFocused { activePanel.focus() } else if let s = terminal.current { s.focus() }
    }

    @objc func swapPanels(_ sender: Any? = nil) {
        let l = left.currentURL, r = right.currentURL
        left.navigate(to: r); right.navigate(to: l)
    }

    @objc func newPanelTab(_ sender: Any?) { activePanel.newTab() }
    @objc func closePanelTab(_ sender: Any?) { activePanel.closeTab() }
    @objc func nextPanelTab(_ sender: Any?) { activePanel.nextTab(1) }
    @objc func prevPanelTab(_ sender: Any?) { activePanel.nextTab(-1) }
    @objc func newTerminal(_ sender: Any?) { terminal.addSession(directory: shellPath(activePanel), focus: false); activePanel.focus() }

    /// The directory the shell should be in for this panel (an archive's own folder while the panel is inside it, as in mc).
    private func shellPath(_ p: PanelController) -> String { Archives.hostFolder(p.currentURL).path }
    @objc func closeTerminal(_ sender: Any?) { terminal.close() }
    @objc func nextTerminal(_ sender: Any?) { terminal.next(1) }
    @objc func prevTerminal(_ sender: Any?) { terminal.next(-1) }

    @objc func setListMode(_ sender: Any?) { activePanel.setMode(.list) }
    @objc func setTreeMode(_ sender: Any?) { activePanel.setMode(.tree) }
    @objc func setGridMode(_ sender: Any?) { activePanel.setMode(.grid) }
    @objc func setPreviewMode(_ sender: Any?) { activePanel.setMode(.preview) }
    @objc func biggerIcons(_ sender: Any?) { activePanel.adjustGridSize(24) }
    @objc func smallerIcons(_ sender: Any?) { activePanel.adjustGridSize(-24) }
    @objc func toggleHidden(_ sender: Any?) { activePanel.toggleHidden() }
    @objc func toggleAutoDirSizes(_ sender: Any?) { activePanel.toggleAutoDirSizes() }
    @objc func calculateDirSizes(_ sender: Any?) { activePanel.computeDirSize(forCursor: false) }
    @objc func reloadPanels(_ sender: Any?) { left.reload(); right.reload() }
    @objc func goToFolder(_ sender: Any?) { activePanel.goToFolder() }
    @objc func sortBy(_ sender: NSMenuItem) { if let c = sender.representedObject as? Column { activePanel.setSort(c) } }
    @objc func toggleSyncShell(_ sender: Any?) { syncShellWithPanel.toggle() }
    @objc func toggleFollowShell(_ sender: Any?) { followShellInPanel.toggle() }
    @objc func goHome(_ sender: Any?) { activePanel.navigate(to: URL(fileURLWithPath: NSHomeDirectory())) }
    @objc func goParent(_ sender: Any?) { activePanel.goUp() }
    /// Opens the folder under the cursor in the other panel, or the current folder when the cursor is on a file / "..".
    @objc func samePathInOther(_ sender: Any?) {
        if let it = activePanel.cursorItem, it.isDirectory, !it.isPackage, !it.isParent { otherPanel.navigate(to: it.url) }
        else { otherPanel.navigate(to: activePanel.currentURL) }
    }

    @objc func revealInFinder(_ sender: Any?) {
        let t = activePanel.targets.map { $0.url }
        if t.isEmpty { NSWorkspace.shared.open(activePanel.currentURL) } else { NSWorkspace.shared.activateFileViewerSelecting(t) }
    }

    @objc func copyPaths(_ sender: Any?) {
        let t = activePanel.targets.map { $0.path }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString((t.isEmpty ? [activePanel.currentURL.path] : t).joined(separator: "\n"), forType: .string)
    }

    @objc func openSelection(_ sender: Any?) { activePanel.activateCursor() }

    private func insertNamesIntoCommandLine(fullPath: Bool) {
        let names = activePanel.targets.map { fullPath ? $0.path : $0.name }
        let text = (names.isEmpty ? [activePanel.currentURL.path] : names).map(shellQuote).joined(separator: " ") + " "
        sendToShell(text)
        commandLineDirty = true
    }

    @objc func selectGroupMenu(_ sender: Any?) { selectGroup(mark: true) }
    @objc func unselectGroupMenu(_ sender: Any?) { selectGroup(mark: false) }
    @objc func invertSelectionMenu(_ sender: Any?) { activePanel.invertMarks() }

    // F3
    @objc func viewFile(_ sender: Any?) {
        guard let it = activePanel.cursorItem else { return }
        if it.isDirectory && !it.isPackage { activePanel.computeDirSize(forCursor: true); return }
        QuickLookCoordinator.shared.show(urls: activePanel.targets.map { $0.url }, current: it.url)
    }

    // F4 — the built-in editor, or $EDITOR in the terminal, which gets the bigger half until you return to the prompt. ⇧F4 is the other one
    @objc func editFile(_ sender: Any?) { edit(builtin: Editor.isDefault) }
    private func edit(builtin: Bool) {
        guard let it = activePanel.cursorItem, !it.isParent else { return }
        if builtin { if !it.isDirectory { Editor.edit(it.url) } else { NSSound.beep() }; return }
        if it.isDirectory && !it.isPackage { return }
        guard let s = terminal.current, s.isAtPrompt else { NSWorkspace.shared.open(it.url); return }
        if commandLineDirty { sendToShell("\u{15}"); commandLineDirty = false }
        if appState.largePanels { togglePanelSize(); restoreLayoutAfterCommand = true }
        s.type(" ${VISUAL:-${EDITOR:-vi}} \(shellQuote(it.path))\r")
        s.focus()
    }

    // F5
    @objc func copyFiles(_ sender: Any?) { transfer(move: false) }
    // F6
    @objc func moveFiles(_ sender: Any?) { transfer(move: true) }

    // ⇧F6
    @objc func renameInPlace(_ sender: Any?) { rename() }
    // F7
    @objc func makeDirectory(_ sender: Any?) { makeDirectoryDialog() }
    // F8, ⇧F8
    @objc func deleteMenu(_ sender: Any?) { deleteFiles(permanent: false) }
    @objc func deletePermanentMenu(_ sender: Any?) { deleteFiles(permanent: true) }
    // ⌃X S, V, L, ⌃S, C, J
    @objc func symlinkFiles(_ sender: Any?) { linkDialog(.symbolic) }
    @objc func relativeSymlinkFiles(_ sender: Any?) { linkDialog(.relative) }
    @objc func hardLinkFiles(_ sender: Any?) { linkDialog(.hard) }
    @objc func editSymlink(_ sender: Any?) { editSymlinkDialog() }
    @objc func changeAttributes(_ sender: Any?) { attributesDialog() }
    @objc func showJobs(_ sender: Any?) { jobsDialog() }

    /// The key after ⌃X. Returns false when it means nothing.
    private func ctrlXKey(_ e: NSEvent) -> Bool {
        let ctrl = e.modifierFlags.contains(.control)
        switch e.charactersIgnoringModifiers?.lowercased() {
        case "s": if ctrl { editSymlink(nil) } else { symlinkFiles(nil) }
        case "v": relativeSymlinkFiles(nil)
        case "l": hardLinkFiles(nil)
        case "c", "o": changeAttributes(nil)
        case "j": showJobs(nil)
        case "h": addBookmark(nil)
        default: return e.keyCode == 53
        }
        return true
    }

    // F2
    func showUserMenu() {
        let entries = UserMenu.load()
        let m = NSMenu(title: "User menu")
        for (i, e) in entries.enumerated() {
            let mi = NSMenuItem(title: e.title, action: #selector(runUserMenu(_:)), keyEquivalent: e.hotkey.map { String($0).lowercased() } ?? "")
            mi.keyEquivalentModifierMask = []
            mi.tag = i
            mi.target = self
            mi.representedObject = e
            m.addItem(mi)
        }
        if !entries.isEmpty { m.addItem(.separator()) }
        let edit = NSMenuItem(title: "Edit user menu…", action: #selector(editUserMenu(_:)), keyEquivalent: "")
        edit.target = self
        m.addItem(edit)
        popUp(m, at: activePanel)
    }

    @objc private func runUserMenu(_ sender: NSMenuItem) {
        guard let e = sender.representedObject as? UserMenu.Entry else { return }
        runUserMenuEntry(e)
    }

    func runUserMenuEntry(_ e: UserMenu.Entry) {
        guard let s = terminal.current else { return }
        let cmd = UserMenu.expand(e.command, active: activePanel, other: otherPanel)
        if commandLineDirty { sendToShell("\u{15}") }
        commandLineDirty = false
        s.type(cmd + "\r")
    }

    @objc private func editUserMenu(_ sender: Any?) {
        let u = UserMenu.ensureFile()
        if Editor.isDefault { Editor.edit(u); return }
        if let s = terminal.current, s.isAtPrompt {
            if appState.largePanels { togglePanelSize(); restoreLayoutAfterCommand = true }
            s.type(" ${VISUAL:-${EDITOR:-vi}} \(shellQuote(u.path))\r")
            s.focus()
        } else { NSWorkspace.shared.open(u) }
    }

    // F9 — the menu bar as a pull-down at the active panel
    func showPullDownMenu(in view: NSView? = nil) {
        guard let main = NSApp.mainMenu else { return }
        let m = NSMenu(title: "Menu")
        for item in main.items.dropFirst() {
            guard let sub = item.submenu else { continue }
            refresh(sub)
            let mi = NSMenuItem(title: sub.title, action: nil, keyEquivalent: "")
            mi.submenu = sub.copy() as? NSMenu
            m.addItem(mi)
        }
        if let v = view { m.popUp(positioning: nil, at: NSPoint(x: 12, y: v.isFlipped ? 12 : v.bounds.height - 12), in: v) } else { popUp(m, at: activePanel) }
    }

    /// Menus filled when they open are empty until then, and so would be their copy.
    private func refresh(_ m: NSMenu) {
        m.delegate?.menuNeedsUpdate?(m)
        m.items.forEach { if let s = $0.submenu { refresh(s) } }
    }

    func popUp(_ m: NSMenu, at p: PanelController) { m.popUp(positioning: nil, at: NSPoint(x: 12, y: 52), in: p.view) }

    @objc func showHelp(_ sender: Any?) { HelpWindow.shared.show() }

    func debugDump() -> String {
        func panelInfo(_ p: PanelController) -> String {
            let marked = p.marked.map { $0.lastPathComponent }.sorted().joined(separator: ",")
            return "path=\(p.currentURL.path) mode=\(p.state.mode.rawValue) tabs=\(p.tabs.map { $0.title }) sel=\(p.selectedTab) cursor=\(p.cursorItem?.name ?? "-") marked=[\(marked)] rows=\(p.rowCount) sort=\(p.state.sort.column.rawValue)\(p.state.sort.ascending ? "↑" : "↓") cols=\(p.state.columns.map { $0.rawValue }) preview=\(p.previewDescription)"
        }
        var s = "active=\(appState.activeRight ? "right" : "left") largePanels=\(appState.largePanels) dirty=\(commandLineDirty)\n"
        s += "left:  " + panelInfo(left) + "\n"
        s += "right: " + panelInfo(right) + "\n"
        s += "terminals=\(terminal.sessions.map { $0.cwd }) selected=\(terminal.selected) atPrompt=\(terminal.current?.isAtPrompt ?? false) fg=\(terminal.current?.foregroundProgram ?? "-") focused=\(terminal.isFocused)\n"
        s += "firstResponder=\(String(describing: window?.firstResponder.map { type(of: $0) }))\n"
        s += "bookmarkBar=\(bookmarkBar.isHidden ? "hidden" : "shown") h=\(bookmarkBar.frame.height) current=\(bookmarkBar.current) \(Bookmark.all.map { $0.name })\n"
        s += "skin=\(ThemeManager.shared.palette.skin.name)\n"
        if let t = terminal.current?.term {
            s += "termcolors bg=\(t.nativeBackgroundColor.hexString) fg=\(t.nativeForegroundColor.hexString) caret=\(t.caretColor.hexString) profile=\(ThemeManager.shared.terminalProfileName ?? "-")\n"
        }
        let qlOn = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
        s += "quicklook=\(qlOn) \(qlOn ? (QLPreviewPanel.shared().currentPreviewItem?.previewItemURL?.lastPathComponent ?? "-") : "-")\n"
        if let d = terminal.current?.term.getBufferAsData(), let txt = String(data: d, encoding: .utf8) {
            let lines = txt.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
            s += "--- terminal (last 25 lines) ---\n" + lines.filter { !$0.isEmpty }.suffix(25).joined(separator: "\n")
            s += "\n--- raw head ---\n" + lines.prefix(4).joined(separator: "⏎\n")
        }
        return s
    }

    // MARK: - Context menu

    func panel(_ p: PanelController, contextMenuFor items: [FileItem]) -> NSMenu? {
        let m = NSMenu()
        func add(_ t: String, _ s: Selector, _ k: String = "") {
            let mi = NSMenuItem(title: t, action: s, keyEquivalent: ""); mi.target = self
            if !k.isEmpty { mi.title = "\(t)\t\(k)" }
            m.addItem(mi)
        }
        add("Open", #selector(openSelection(_:)))
        if Self.canOpenWith(items) {
            let mi = NSMenuItem(title: "Open with", action: nil, keyEquivalent: ""), sub = NSMenu(title: "Open With")
            sub.delegate = NSApp.delegate as? NSMenuDelegate            // filled when it opens
            mi.submenu = sub
            m.addItem(mi)
        }
        add("Quick Look  (F3)", #selector(viewFile(_:)))
        add("Edit  (F4)", #selector(editFile(_:)))
        m.addItem(.separator())
        add("Copy to other panel  (F5)", #selector(copyFiles(_:)))
        add("Move to other panel  (F6)", #selector(moveFiles(_:)))
        add("Rename  (⇧F6)", #selector(renameInPlace(_:)))
        add("New folder  (F7)", #selector(makeDirectory(_:)))
        add("Move to Trash  (F8)", #selector(deleteMenu(_:)))
        m.addItem(.separator())
        add("Symbolic link…  (⌃X S)", #selector(symlinkFiles(_:)))
        add("Permissions & owner…  (⌃X C)", #selector(changeAttributes(_:)))
        m.addItem(.separator())
        add("Calculate folder size  (⌃Space)", #selector(calcCursorSize(_:)))
        add("Reveal in Finder", #selector(revealInFinder(_:)))
        add("Copy path", #selector(copyPaths(_:)))
        return m
    }
    @objc func calcCursorSize(_ sender: Any?) { activePanel.computeDirSize(forCursor: true) }

    // Menu validation
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleHidden(_:)): item.state = activePanel.state.showHidden ? .on : .off
        case #selector(toggleAutoDirSizes(_:)): item.state = activePanel.state.autoDirSizes ? .on : .off
        case #selector(toggleSyncShell(_:)): item.state = syncShellWithPanel ? .on : .off
        case #selector(toggleFollowShell(_:)): item.state = followShellInPanel ? .on : .off
        case #selector(toggleBookmarkBar(_:)): if item.menu?.title == "View" { item.state = showsBookmarkBar ? .on : .off }
        case #selector(togglePanelSize(_:)): item.title = appState.largePanels ? "Smaller Panels (Bigger Terminal)" : "Bigger Panels"
        case #selector(setListMode(_:)): item.state = activePanel.state.mode == .list ? .on : .off
        case #selector(setTreeMode(_:)): item.state = activePanel.state.mode == .tree ? .on : .off
        case #selector(setGridMode(_:)): item.state = activePanel.state.mode == .grid ? .on : .off
        case #selector(setPreviewMode(_:)): item.state = activePanel.state.mode == .preview ? .on : .off
        case #selector(sortBy(_:)):
            if let c = item.representedObject as? Column { item.state = activePanel.state.sort.column == c ? .on : .off }
        default: break
        }
        return true
    }
}

/// mc-style function key bar at the bottom of the window.
final class FunctionKeyBar: NSView {
    var onKey: ((Int) -> Void)?
    var onJobs: (() -> Void)?
    /// What runs in the background, shown at the right end.
    private var jobs = "" { didSet { if jobs != oldValue { needsDisplay = true } } }
    private var keysWidth: CGFloat { jobs.isEmpty ? bounds.width : max(500, bounds.width - 330) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(forName: .jobsChanged, object: nil, queue: .main) { [weak self] _ in
            let b = FileJob.active.filter { $0.inBackground }
            guard self?.onJobs != nil else { return }          // the editor's bar has no room for them
            self?.jobs = b.isEmpty ? "" : (b.count == 1 ? b[0].summary : "\(b.count) background jobs")
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    var labels = ["Help", "Menu", "View", "Edit", "Copy", "RenMov", "Mkdir", "Delete", "PullDn", "Quit"]
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let p = ThemeManager.shared.palette
        p.chromeBackground.setFill(); bounds.fill()
        let w = keysWidth / CGFloat(labels.count)
        let numAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold), .foregroundColor: p.chromeText]
        let lblAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: p.cursorText]
        for (i, l) in labels.enumerated() {
            let x = CGFloat(i) * w
            let n = "\(i + 1)" as NSString
            let ns = n.size(withAttributes: numAttrs)
            n.draw(at: NSPoint(x: x + 6, y: (bounds.height - ns.height) / 2), withAttributes: numAttrs)
            let r = NSRect(x: x + 8 + ns.width, y: 3, width: w - ns.width - 12, height: bounds.height - 6)
            p.cursorBackground.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            let ls = (l as NSString).size(withAttributes: lblAttrs)
            (l as NSString).draw(at: NSPoint(x: r.minX + 5, y: r.midY - ls.height / 2), withAttributes: lblAttrs)
        }
        if !jobs.isEmpty {
            let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingMiddle
            ("⌃X J  " + jobs as NSString).draw(in: NSRect(x: keysWidth + 8, y: 4, width: bounds.width - keysWidth - 14, height: bounds.height - 4),
                                               withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: p.accent, .paragraphStyle: para])
        }
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        if x > keysWidth { onJobs?(); return }
        let i = Int(x / (keysWidth / CGFloat(labels.count)))
        if i >= 0 && i < labels.count { onKey?(i + 1) }
    }
}
