import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    var main: MainWindowController!
    private var monitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        ThemeManager.shared.startObservingAppearance()
        Archives.cleanUp()
        ThemeManager.shared.apply()
        updateAppIcon()
        NotificationCenter.default.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateAppIcon() }
        }
        buildMenu()
        main = MainWindowController()
        main.showAndLayout()
        installKeyMonitor()
        Automation.install(main: main)
        Updates.start()
        if !Automation.enabled { NSApp.activate(ignoringOtherApps: true) }      // tests must not take the keyboard away
    }

    /// The Dock icon follows the app's own light/dark theme (Finder shows the light .icns).
    private var iconIsDark: Bool?
    private func updateAppIcon() {
        let dark = ThemeManager.shared.isDark
        guard dark != iconIsDark,
              let u = Bundle.main.url(forResource: dark ? "Bifold-Dark" : "Bifold-Light", withExtension: "png"),
              let img = NSImage(contentsOf: u) else { return }
        iconIsDark = dark
        NSApp.applicationIconImage = img
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting while files are being copied asks first, then stops the jobs cleanly (no partial files stay behind).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !Editor.unsaved.isEmpty {
            guard !askingToQuit else { return .terminateCancel }
            askingToQuit = true
            Editor.settleAll { ok in
                self.askingToQuit = false
                if ok { NSApp.terminate(nil) } else { Updates.forgetPending() }
            }
            return .terminateCancel
        }
        guard !FileJob.active.isEmpty else { return Updates.installPending(on: main.window) ? .terminateNow : .terminateCancel }
        guard !askingToQuit else { return .terminateCancel }
        askingToQuit = true
        Dialogs.confirm("File operations are running", FileJob.active.map { $0.summary }.joined(separator: "\n") + "\n\nStop them and quit?",
                        button: "&Stop and quit", destructive: true, window: main.window) { ok in
            self.askingToQuit = false
            guard ok else { Updates.forgetPending(); return }
            FileJob.active.forEach { $0.abort() }
            self.quitWhenIdle()
        }
        return .terminateCancel
    }
    private var askingToQuit = false
    private func quitWhenIdle() {
        if FileJob.active.isEmpty { NSApp.terminate(nil) } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.quitWhenIdle() } }
    }

    func applicationWillTerminate(_ notification: Notification) { Archives.flushAll(); main?.save(); Updates.willQuit() }

    /// Shortcuts that must work everywhere, including while the terminal has focus.
    private func installKeyMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            // Help / Settings: Esc and ⌘W close them (the menu's ⌘W would close a panel tab instead)
            if let w = e.window as? AuxWindow {
                let m = e.modifierFlags.intersection([.command, .control, .option, .shift])
                if (m == .command && e.charactersIgnoringModifiers == "w") || (m.isEmpty && e.keyCode == 53) { w.performClose(nil); return nil }
                return e
            }
            guard let self, let main = self.main, e.window === main.window else { return e }
            let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
            if mods == .control && e.keyCode == 31 { main.togglePanelSize(); return nil }               // ⌃O
            if mods == .command && e.keyCode == 38 { main.focusTerminalToggle(nil); return nil }       // ⌘J
            if e.keyCode == 48 && mods.contains(.control) {                                            // ⌃Tab
                if mods.contains(.shift) { main.prevTerminal(nil) } else { main.nextTerminal(nil) }
                return nil
            }
            // Home / End / PgUp / PgDn: NSTableView would scroll without moving the cursor
            if [115, 119, 116, 121].contains(e.keyCode), mods.isDisjoint(with: [.command, .control, .option]),
               let v = main.window?.firstResponder as? PanelContentView, let p = v.panel, p.handleKey(e) { return nil }
            return e
        }
    }

    @objc private func showAbout(_ sender: Any?) { About.show(on: main.window) }
    @objc private func checkForUpdates(_ sender: Any?) { Updates.check(on: main.window) }
    func validateMenuItem(_ mi: NSMenuItem) -> Bool {
        if mi.action == #selector(checkForUpdates(_:)) { mi.title = Updates.available.map { "Update to Bifold \($0.version)…" } ?? "Check for Updates…" }
        return true
    }

    // MARK: - Menu

    private func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil, tag: Int = 0) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
        mi.keyEquivalentModifierMask = mods
        mi.target = target
        mi.tag = tag
        return mi
    }

    private func buildMenu() {
        let bar = NSMenu()

        // App
        let app = NSMenu(title: "Bifold")
        app.addItem(item("About Bifold", #selector(showAbout(_:)), target: self))
        app.addItem(item("Check for Updates…", #selector(checkForUpdates(_:)), target: self))
        app.addItem(.separator())
        app.addItem(item("Settings…", #selector(showSettings(_:)), ",", target: self))
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Bifold", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Bifold  (F10)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(bar, app)

        // File
        let file = NSMenu(title: "File")
        file.addItem(item("New Panel Tab", #selector(MainWindowController.newPanelTab(_:)), "t"))
        file.addItem(item("Close Panel Tab", #selector(MainWindowController.closePanelTab(_:)), "w"))
        file.addItem(item("Next Panel Tab", #selector(MainWindowController.nextPanelTab(_:)), "]", [.command, .shift]))
        file.addItem(item("Previous Panel Tab", #selector(MainWindowController.prevPanelTab(_:)), "[", [.command, .shift]))
        file.addItem(.separator())
        file.addItem(item("New Terminal Tab", #selector(MainWindowController.newTerminal(_:)), "t", [.command, .shift]))
        file.addItem(item("Close Terminal Tab", #selector(MainWindowController.closeTerminal(_:)), "w", [.command, .shift]))
        file.addItem(item("Next Terminal  (⌃Tab)", #selector(MainWindowController.nextTerminal(_:))))
        file.addItem(item("Previous Terminal  (⌃⇧Tab)", #selector(MainWindowController.prevTerminal(_:))))
        file.addItem(.separator())
        file.addItem(item("Open", #selector(MainWindowController.openSelection(_:)), "o"))
        let openWith = NSMenu(title: "Open With"); openWith.delegate = self
        let openWithItem = NSMenuItem(title: "Open With", action: nil, keyEquivalent: ""); openWithItem.submenu = openWith
        file.addItem(openWithItem)
        file.addItem(item("View  (F3)", #selector(MainWindowController.viewFile(_:)), "y"))
        file.addItem(item("Edit  (F4)", #selector(MainWindowController.editFile(_:)), "e"))
        file.addItem(item("Save", #selector(Editor.saveDocument(_:)), "s"))
        file.addItem(item("Copy  (F5)", #selector(MainWindowController.copyFiles(_:))))
        file.addItem(item("Move / Rename  (F6)", #selector(MainWindowController.moveFiles(_:))))
        file.addItem(item("Rename in Place  (⇧F6)", #selector(MainWindowController.renameInPlace(_:))))
        file.addItem(item("Make Directory  (F7)", #selector(MainWindowController.makeDirectory(_:)), "n", [.command, .shift]))
        file.addItem(item("Move to Trash  (F8)", #selector(MainWindowController.deleteMenu(_:)), "\u{8}"))
        file.addItem(item("Delete Permanently  (⇧F8)", #selector(MainWindowController.deletePermanentMenu(_:)), "\u{8}", [.command, .option]))
        file.addItem(.separator())
        file.addItem(item("Symbolic Link…  (⌃X S)", #selector(MainWindowController.symlinkFiles(_:))))
        file.addItem(item("Relative Symbolic Link…  (⌃X V)", #selector(MainWindowController.relativeSymlinkFiles(_:))))
        file.addItem(item("Hard Link…  (⌃X L)", #selector(MainWindowController.hardLinkFiles(_:))))
        file.addItem(item("Edit Symbolic Link…  (⌃X ⌃S)", #selector(MainWindowController.editSymlink(_:))))
        file.addItem(item("Permissions & Owner…  (⌃X C)", #selector(MainWindowController.changeAttributes(_:))))
        file.addItem(item("Background Jobs…  (⌃X J)", #selector(MainWindowController.showJobs(_:))))
        file.addItem(.separator())
        file.addItem(item("Reveal in Finder", #selector(MainWindowController.revealInFinder(_:)), "r", [.command, .shift]))
        file.addItem(item("Copy Path", #selector(MainWindowController.copyPaths(_:)), "c", [.command, .option]))
        add(bar, file)

        // Edit
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        for (title, action, key, mods) in [("Find…", NSTextFinder.Action.showFindInterface, "f", NSEvent.ModifierFlags.command), ("Find and Replace…", .showReplaceInterface, "f", [.command, .option]),
                                           ("Find Next", .nextMatch, "g", .command), ("Find Previous", .previousMatch, "g", [.command, .shift])] {
            edit.addItem(item(title, #selector(NSResponder.performTextFinderAction(_:)), key, mods, tag: action.rawValue))
        }
        edit.addItem(.separator())
        edit.addItem(item("Select Group…  (+)", #selector(MainWindowController.selectGroupMenu(_:))))
        edit.addItem(item("Unselect Group…  (-)", #selector(MainWindowController.unselectGroupMenu(_:))))
        edit.addItem(item("Invert Selection  (*)", #selector(MainWindowController.invertSelectionMenu(_:))))
        add(bar, edit)

        // View
        let view = NSMenu(title: "View")
        view.addItem(item("List", #selector(MainWindowController.setListMode(_:)), "1"))
        view.addItem(item("Tree", #selector(MainWindowController.setTreeMode(_:)), "2"))
        view.addItem(item("Icons", #selector(MainWindowController.setGridMode(_:)), "3"))
        view.addItem(item("Preview", #selector(MainWindowController.setPreviewMode(_:)), "4"))
        view.addItem(item("Bigger Icons", #selector(MainWindowController.biggerIcons(_:)), "="))
        view.addItem(item("Smaller Icons", #selector(MainWindowController.smallerIcons(_:)), "-"))
        view.addItem(.separator())
        let sort = NSMenu(title: "Sort By")
        for c in Column.allCases {
            let mi = item(c.title, #selector(MainWindowController.sortBy(_:)))
            mi.representedObject = c
            sort.addItem(mi)
        }
        let sortItem = NSMenuItem(title: "Sort By (again = reverse)", action: nil, keyEquivalent: ""); sortItem.submenu = sort
        view.addItem(sortItem)
        view.addItem(item("Show Hidden Files", #selector(MainWindowController.toggleHidden(_:)), ".", [.command, .shift]))
        view.addItem(item("Always Calculate Folder Sizes", #selector(MainWindowController.toggleAutoDirSizes(_:))))
        view.addItem(item("Calculate Folder Sizes Now", #selector(MainWindowController.calculateDirSizes(_:)), "s", [.command, .shift]))
        view.addItem(item("Reload", #selector(MainWindowController.reloadPanels(_:)), "r"))
        view.addItem(.separator())
        view.addItem(item("Bookmark Toolbar", #selector(MainWindowController.toggleBookmarkBar(_:)), "b", [.command, .shift]))
        view.addItem(item("Smaller Panels  (⌃O)", #selector(MainWindowController.togglePanelSize(_:))))
        view.addItem(item("Focus Terminal / Panels  (⌘J)", #selector(MainWindowController.focusTerminalToggle(_:))))
        view.addItem(item("Swap Panels  (⌃U)", #selector(MainWindowController.swapPanels(_:))))
        view.addItem(item("Same Folder in Other Panel", #selector(MainWindowController.samePathInOther(_:)), "=", [.command, .option]))
        view.addItem(.separator())
        view.addItem(item("Shell Follows Panel", #selector(MainWindowController.toggleSyncShell(_:))))
        view.addItem(item("Panel Follows Shell", #selector(MainWindowController.toggleFollowShell(_:))))
        view.addItem(.separator())
        let editor = NSMenu(title: "Editor")
        editor.addItem(item("Side Preview  (F3)", #selector(Editor.toggleSidePreview(_:))))
        editor.addItem(item("Hex  (F4)", #selector(Editor.toggleHex(_:))))
        editor.addItem(item("Go to Line…  (F5)", #selector(Editor.goToLine(_:))))
        editor.addItem(item("Soft Wrap  (F6)", #selector(Editor.toggleWrap(_:))))
        let editorItem = NSMenuItem(title: "Editor", action: nil, keyEquivalent: ""); editorItem.submenu = editor
        view.addItem(editorItem)
        add(bar, view)

        // Go
        let go = NSMenu(title: "Go")
        go.addItem(item("Go to Folder…", #selector(MainWindowController.goToFolder(_:)), "l"))
        go.addItem(item("Home", #selector(MainWindowController.goHome(_:)), "h", [.command, .shift]))
        go.addItem(item("Enclosing Folder", #selector(MainWindowController.goParent(_:)), String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))))
        go.addItem(.separator())
        for title in ["Volume", "Bookmarks"] {
            let sub = NSMenu(title: title); sub.delegate = self
            let mi = NSMenuItem(title: title, action: nil, keyEquivalent: ""); mi.submenu = sub
            go.addItem(mi)
        }
        go.addItem(item("Left Panel's Volumes…  (⌥F1)", #selector(MainWindowController.leftVolumes(_:))))
        go.addItem(item("Right Panel's Volumes…  (⌥F2)", #selector(MainWindowController.rightVolumes(_:))))
        go.addItem(item("Bookmark List…  (⌃\\)", #selector(MainWindowController.showBookmarks(_:))))
        add(bar, go)

        // Theme
        let theme = NSMenu(title: "Theme")
        theme.delegate = self
        add(bar, theme)

        // Window / Help
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        add(bar, window)
        NSApp.windowsMenu = window

        let help = NSMenu(title: "Help")
        help.addItem(item("Keyboard Shortcuts  (F1)", #selector(MainWindowController.showHelp(_:)), "?"))
        add(bar, help)

        NSApp.mainMenu = bar
    }

    private func add(_ bar: NSMenu, _ m: NSMenu) {
        let i = NSMenuItem(title: m.title, action: nil, keyEquivalent: "")
        i.submenu = m
        bar.addItem(i)
    }

    /// Not in menuNeedsUpdate, which also runs when AppKit looks for a shortcut.
    func menuWillOpen(_ menu: NSMenu) { if menu.title == "Volume" { FileServers.shared.start() } }

    // Theme menu is rebuilt on open so it always lists current skins / iTerm profiles.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.title == "Volume" { main?.fillVolumes(menu, for: main.activePanel, letters: false); return }
        if menu.title == "Open With" { main?.fillOpenWith(menu); return }
        if menu.title == "Bookmarks" { main?.fillBookmarks(menu, letters: false); return }
        guard menu.title == "Theme" else { return }
        let tm = ThemeManager.shared
        menu.removeAllItems()
        for (i, m) in ThemeManager.Mode.allCases.enumerated() {
            let mi = item(["System Appearance", "Dark", "Light"][i], #selector(setMode(_:)), target: self, tag: i)
            mi.state = tm.mode == m ? .on : .off
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        func skinMenu(_ title: String, current: String, dark: Bool) -> NSMenuItem {
            let sub = NSMenu(title: title)
            let groups: [(String, [Skin])] = [
                ("Built in", tm.availableSkins.filter { s in BuiltinSkins.all.contains { $0.name == s.name } }),
                ("iTerm2 profiles", tm.availableSkins.filter { $0.name.hasPrefix("iTerm: ") && !$0.name.hasPrefix("iTerm: preset ") }),
                ("iTerm2 colour presets", tm.availableSkins.filter { $0.name.hasPrefix("iTerm: preset ") }),
                ("Custom (Skins folder)", tm.availableSkins.filter { s in !s.name.hasPrefix("iTerm: ") && !BuiltinSkins.all.contains { $0.name == s.name } }),
            ]
            for (g, skins) in groups where !skins.isEmpty {
                let h = NSMenuItem(title: g, action: nil, keyEquivalent: ""); h.isEnabled = false
                sub.addItem(h)
                for s in skins {
                    let mi = item((s.isDark ? "● " : "○ ") + s.name, #selector(pickSkin(_:)), target: self, tag: dark ? 1 : 0)
                    mi.representedObject = s.name
                    mi.state = s.name == current ? .on : .off
                    sub.addItem(mi)
                }
            }
            let it = NSMenuItem(title: "\(title): \(current)", action: nil, keyEquivalent: "")
            it.submenu = sub
            return it
        }
        menu.addItem(skinMenu("Dark Skin", current: tm.darkSkinName, dark: true))
        menu.addItem(skinMenu("Light Skin", current: tm.lightSkinName, dark: false))
        let term = NSMenu(title: "Terminal Colours")
        let fromSkin = item("From Skin", #selector(pickTerminalProfile(_:)), target: self)
        fromSkin.state = tm.terminalProfileName == nil ? .on : .off
        term.addItem(fromSkin)
        term.addItem(.separator())
        for p in ITermProfiles.shared.profiles {
            let mi = item(p.name, #selector(pickTerminalProfile(_:)), target: self)
            mi.representedObject = p.name
            mi.state = tm.terminalProfileName == p.name ? .on : .off
            term.addItem(mi)
        }
        let ti = NSMenuItem(title: "Terminal Colours (iTerm2)", action: nil, keyEquivalent: ""); ti.submenu = term
        menu.addItem(ti)
        menu.addItem(.separator())
        menu.addItem(item("Open Skins Folder", #selector(openSkins(_:)), target: self))
        menu.addItem(item("Export Current Skin as JSON", #selector(exportSkin(_:)), target: self))
        menu.addItem(item("Reload Skins & iTerm Profiles", #selector(reloadSkins(_:)), target: self))
    }

    @objc func setMode(_ s: NSMenuItem) { ThemeManager.shared.mode = ThemeManager.Mode.allCases[s.tag] }
    @objc func pickSkin(_ s: NSMenuItem) {
        guard let n = s.representedObject as? String else { return }
        if s.tag == 1 { ThemeManager.shared.darkSkinName = n } else { ThemeManager.shared.lightSkinName = n }
    }
    @objc func pickTerminalProfile(_ s: NSMenuItem) { ThemeManager.shared.terminalProfileName = s.representedObject as? String }
    @objc func openSkins(_ s: Any?) { NSWorkspace.shared.open(ThemeManager.skinsDirectory) }
    @objc func exportSkin(_ s: Any?) {
        if let u = ThemeManager.shared.exportCurrentSkin() { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        ThemeManager.shared.reload()
    }
    @objc func reloadSkins(_ s: Any?) { ITermProfiles.shared.load(); ThemeManager.shared.reload() }
    @objc func showSettings(_ s: Any?) { SettingsWindow.shared.show() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
