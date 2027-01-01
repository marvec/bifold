import AppKit

/// Help / Settings: Esc or ⌘W closes the window (instead of reaching the main window's "Close Panel Tab").
final class AuxWindow: NSWindow {
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        if (mods == .command && e.charactersIgnoringModifiers == "w") || (mods.isEmpty && e.keyCode == 53) {
            performClose(nil); return true
        }
        return super.performKeyEquivalent(with: e)
    }
    override func cancelOperation(_ sender: Any?) { performClose(nil) }
}

final class HelpWindow: NSWindowController {
    static let shared = HelpWindow()

    init() {
        let w = AuxWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 700), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Bifold — Keyboard"
        super.init(window: w)
        let tv = NSTextView()
        tv.isEditable = false
        tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.string = Self.text
        tv.textContainerInset = NSSize(width: 14, height: 14)
        let sv = NSScrollView()
        sv.documentView = tv
        sv.hasVerticalScroller = true
        tv.autoresizingMask = [.width]
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: 1e7, height: 1e7)
        tv.isVerticallyResizable = true
        w.contentView = sv
        w.center()
    }
    required init?(coder: NSCoder) { fatalError() }

    func show() { showWindow(nil); window?.makeKeyAndOrderFront(nil) }

    static let text = """
    PANELS (Midnight Commander keys)
      Tab              switch panel (completes in the shell while typing a command)
      Enter            open dir / file · run the typed command
      Backspace        deletes a char while typing a command (never leaves the directory)
      ←                parent directory
      ↑ ↓ PgUp PgDn Home End   move cursor
      ← →              parent / enter (tree: collapse / expand)
      Insert, ⌃T, ⇧↑/⇧↓   mark file
      +  -  *          select group · unselect group · invert marks
      Esc              clear marks (or clear the typed command)
      ⌃Space           calculate directory size (F3 on a dir does the same)
      ⌃S               quick search: type to jump, ⌃S next match, Enter opens, Esc ends
      Path above the panel   click a folder to go there; the arrow behind it or ⌘L: type a path
      ⌥⌘=              folder under cursor (or this folder) in the other panel
      ⌃U               swap panels       ⌃R  reload
      Esc O, Esc Enter, ⌥O, ⌃Enter, ⌥Enter   put file name(s) into the command line (⇧ = full path)
      Enter on archive browse its contents (zip, tar.*, 7z, rar, iso…; an unpacked copy)
      ⌃P / ⌃N          previous / next command from history
      typing           goes to the shell command line, like mc

    VOLUMES & BOOKMARKS
      ⌥F1 / ⌥F2        volumes for the left / right panel, or Esc F1 / Esc F2; a letter picks one.
                       A panel returns to where it was on that volume; the volume it is on: to its top
                       The list also offers the file servers on the network, and Connect to Server…
      ⌃1 … ⌃9, ⌃0      go to the bookmark with that number in the toolbar
      ⌃\\               list of bookmarks         ⌃X H  bookmark this folder
      ⌘⇧B              show / hide the bookmark toolbar
      Toolbar: click opens, ⌥click in the other panel, ⌘click in a new tab, right click edits;
      drag to reorder, drop a folder to add it

    FUNCTION KEYS
      F1 help   F2 user menu   F3 view (Quick Look)
      F4 edit (⇧F4 the other way: in $EDITOR in the terminal; Settings swaps them)
      F5 copy   F6 move/rename (⇧F6 rename in place)   F7 mkdir
      F8 trash (⇧F8 delete permanently)   F9 pull-down menu   F10 quit
      ⌃X S / ⌃X V      symbolic link / relative symbolic link       ⌃X L  hard link
      ⌃X ⌃S            edit a symbolic link      ⌃X C  permissions and owner
      ⌃X J             background jobs

    EDITOR (F4)
      F2, ⌘S save     F3 side preview of Markdown / HTML     F4 hex     F5, ⌘L go to line / offset
      F6 soft wrap    F7, ⌘F search     F8, ⌥⌘F replace      ⌘G ⌘⇧G next / previous match
      Esc, F10, ⌘W    close (asks when there are changes)    ⌘+ ⌘- ⌘0  font size
      ⇧ + cursor keys, Home, End, PgUp, PgDn  select         ⌘C ⌘X ⌘V ⌘A ⌘Z ⌘⇧Z
      Tab / ⇧Tab      indent / unindent the selected lines   Home End  line      ⌘↑ ⌘↓  whole file
      Hex: type over the bytes; Tab switches between the digits and the characters;
      copying and pasting follow that side. Files over 32 MB open in hex.

    DIALOGS
      Tab ⇧Tab ↑ ↓     next / previous control (← → within a row)
      Space            toggle a check box, press a button
      Enter            the focused button, else the default one     Esc, F10  cancel
      underlined letter   that control (in a text field: with ⌘ or ⌥)
      ⌥Tab             complete a path      ⌥↑ ⌥↓  history      ⌘↓  history list
      Source mask *.tgz, to *.tar.gz renames on the way; each * ? [..] {a,b} is a group,
      also \\1…\\9 (\\0 = whole name), \\u \\l next letter, \\U \\L … \\E upper / lower case

    VIEWS & TABS
      ⌘1 list  ⌘2 tree  ⌘3 icons  ⌘4 preview (shows the other panel's file)     ⌘= / ⌘-  icon size
      Tree: Enter / double click on a folder shows it in the other panel
      ⌘T new panel tab  ⌘W close tab  ⌘⇧] / ⌘⇧[ next / previous tab
      Column header: click to sort, drag to resize/reorder, right click to pick columns
      ⌘⇧.  hidden files      ⌘⇧S  calculate all folder sizes

    TERMINAL
      ⌃O               small / large panels (more terminal)
      ⌘J               focus terminal ↔ panels
      ⌘⇧T new terminal tab  ⌘⇧W close  ⌃⇥ / ⌃⇧⇥ next / previous terminal
      Switching terminal tabs moves the active panel to that terminal's directory.
      The panel's directory follows to the shell (silent cd), and `cd` in the shell
      moves the active panel.

    UPDATES
      Bifold asks GitHub for a new version at launch and once a day; a button in the title bar offers it.
      Bifold menu: Check for Updates…      Settings (⌘,): turn the automatic check off

    THEMES
      Theme menu: appearance (system / dark / light), a skin for dark and one for light.
      Skins come built in, from every iTerm2 profile and colour preset, and from
      ~/Library/Application Support/Bifold/Skins (*.json skins, *.itermcolors files).
    """
}

/// Preferences: skins, appearance, terminal colours, sync options.
final class SettingsWindow: NSWindowController {
    static let shared = SettingsWindow()

    private let modePopup = NSPopUpButton()
    private let darkPopup = NSPopUpButton()
    private let lightPopup = NSPopUpButton()
    private let termPopup = NSPopUpButton()
    private let syncBox = NSButton(checkboxWithTitle: "Shell follows the active panel's directory", target: nil, action: nil)
    private let followBox = NSButton(checkboxWithTitle: "Active panel follows `cd` in the shell", target: nil, action: nil)
    private let editorBox = NSButton(checkboxWithTitle: "F4 opens the built-in editor instead of $EDITOR", target: nil, action: nil)
    private let updateBox = NSButton(checkboxWithTitle: "Check for updates automatically", target: nil, action: nil)

    init() {
        let w = AuxWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Bifold Settings"
        super.init(window: w)
        let grid = NSGridView(views: [
            [label("Appearance"), modePopup],
            [label("Dark skin"), darkPopup],
            [label("Light skin"), lightPopup],
            [label("Terminal colours"), termPopup],
            [NSGridCell.emptyContentView, syncBox],
            [NSGridCell.emptyContentView, followBox],
            [NSGridCell.emptyContentView, editorBox],
            [NSGridCell.emptyContentView, updateBox],
        ])
        grid.rowSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        let openSkins = NSButton(title: "Open Skins Folder", target: self, action: #selector(openSkins))
        let export = NSButton(title: "Export Current Skin…", target: self, action: #selector(exportSkin))
        let reload = NSButton(title: "Reload Skins", target: self, action: #selector(reloadSkins))
        let buttons = NSStackView(views: [openSkins, export, reload])
        let stack = NSStackView(views: [grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        w.contentView = stack
        grid.setContentHuggingPriority(.required, for: .vertical)
        for p in [modePopup, darkPopup, lightPopup, termPopup] { p.target = self; p.action = #selector(changed(_:)); p.widthAnchor.constraint(equalToConstant: 320).isActive = true }
        syncBox.target = self; syncBox.action = #selector(changed(_:))
        followBox.target = self; followBox.action = #selector(changed(_:))
        editorBox.target = self; editorBox.action = #selector(changed(_:))
        updateBox.target = self; updateBox.action = #selector(changed(_:))
        w.setContentSize(NSSize(width: max(stack.fittingSize.width, grid.fittingSize.width + 40), height: stack.fittingSize.height))
        w.center()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }

    func show() { refresh(); showWindow(nil); window?.makeKeyAndOrderFront(nil) }

    private func refresh() {
        let tm = ThemeManager.shared
        modePopup.removeAllItems(); modePopup.addItems(withTitles: ["System", "Dark", "Light"])
        modePopup.selectItem(at: ThemeManager.Mode.allCases.firstIndex(of: tm.mode) ?? 0)
        let names = tm.availableSkins.map { $0.name }
        darkPopup.removeAllItems(); darkPopup.addItems(withTitles: names); darkPopup.selectItem(withTitle: tm.darkSkinName)
        lightPopup.removeAllItems(); lightPopup.addItems(withTitles: names); lightPopup.selectItem(withTitle: tm.lightSkinName)
        termPopup.removeAllItems(); termPopup.addItem(withTitle: "From skin")
        termPopup.addItems(withTitles: ITermProfiles.shared.profiles.map { $0.name })
        if let t = tm.terminalProfileName { termPopup.selectItem(withTitle: t) } else { termPopup.selectItem(at: 0) }
        syncBox.state = UserDefaults.standard.object(forKey: "syncShell") as? Bool ?? true ? .on : .off
        followBox.state = UserDefaults.standard.object(forKey: "followShell") as? Bool ?? true ? .on : .off
        editorBox.state = Editor.isDefault ? .on : .off
        updateBox.state = Updates.automatic ? .on : .off
    }

    @objc private func changed(_ s: Any?) {
        let tm = ThemeManager.shared
        if (s as AnyObject?) === modePopup { tm.mode = ThemeManager.Mode.allCases[modePopup.indexOfSelectedItem] }
        if (s as AnyObject?) === darkPopup, let t = darkPopup.titleOfSelectedItem { tm.darkSkinName = t }
        if (s as AnyObject?) === lightPopup, let t = lightPopup.titleOfSelectedItem { tm.lightSkinName = t }
        if (s as AnyObject?) === termPopup { tm.terminalProfileName = termPopup.indexOfSelectedItem == 0 ? nil : termPopup.titleOfSelectedItem }
        UserDefaults.standard.set(syncBox.state == .on, forKey: "syncShell")
        UserDefaults.standard.set(followBox.state == .on, forKey: "followShell")
        if (s as AnyObject?) === editorBox { Editor.isDefault = editorBox.state == .on }
        if (s as AnyObject?) === updateBox { Updates.automatic = updateBox.state == .on }
    }

    @objc private func openSkins() { NSWorkspace.shared.open(ThemeManager.skinsDirectory) }
    @objc private func exportSkin() {
        if let u = ThemeManager.shared.exportCurrentSkin() { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        ThemeManager.shared.reload(); refresh()
    }
    @objc private func reloadSkins() { ITermProfiles.shared.load(); ThemeManager.shared.reload(); refresh() }
}
