import AppKit

/// Test hook, only active in debug builds launched with `--automation`. Never in a release: any other program could
/// drive the app through it, with the file access the user gave to Bifold.
/// Listens for distributed notifications "cz.vecera.bifold.automation" whose object is a command:
///   snap:/path/to.png             — render the main window to PNG
///   key:<keyCode>:<chars>:<mods>  — synthesize a key press (mods: c=⌘ t=⌃ o=⌥ s=⇧)
///   text:<string>                 — type characters
///   dump:/path/to.txt             — write panel/terminal state
enum Automation {
    #if DEBUG
    static let enabled = CommandLine.arguments.contains("--automation")
    #else
    static let enabled = false
    #endif

    static weak var openMenu: NSMenu?

    static func install(main: MainWindowController) {
        guard enabled else { return }
        About.open = { try? $0.absoluteString.write(toFile: "/tmp/bifold-opened.txt", atomically: true, encoding: .utf8) }
        EditorTextView.clipboard = NSPasteboard(name: NSPasteboard.Name("cz.vecera.bifold.test"))
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
            if let m = n.object as? NSMenu, m !== NSApp.mainMenu { openMenu = m }
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("cz.vecera.bifold.automation"), object: nil, queue: .main) { n in
            guard let cmd = n.object as? String else { return }
            handle(cmd, main: main)
        }
    }

    /// The dialog on top (dialogs can sit on dialogs).
    private static func topSheet(_ w: NSWindow) -> NSWindow? {
        var s = w.attachedSheet
        while let n = s?.attachedSheet { s = n }
        return s
    }

    /// Where keys go: the editor used last when there is one.
    private static func target(_ w: NSWindow) -> NSWindow {
        if let e = Editor.front?.window, e.isVisible { return topSheet(e) ?? e }
        return topSheet(w) ?? NSApp.keyWindow ?? w
    }

    static func handle(_ cmd: String, main: MainWindowController) {
        guard let w = main.window else { return }
        if cmd.hasPrefix("later:") {
            // later:<seconds>:<command> — runs in common run-loop modes, so it fires while a menu is tracking
            let parts = cmd.dropFirst(6).split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let secs = Double(parts[0]) else { return }
            let t = Timer(timeInterval: secs, repeats: false) { _ in handle(parts[1], main: main) }
            RunLoop.main.add(t, forMode: .common)
            return
        }
        if cmd.hasPrefix("screen:") {
            // A covered window's terminal doesn't draw: show the window for a moment, without focus and out of the mouse's way
            w.ignoresMouseEvents = true
            w.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                handle("capture:" + cmd.dropFirst(7), main: main)
                w.orderBack(nil)
                w.ignoresMouseEvents = false
            }
            return
        }
        if cmd.hasPrefix("capture:") {
            // screen:/path.png — every on-screen window of this app (menus included) over the main window's area
            let path = String(cmd.dropFirst(8))
            func log(_ m: String) { try? m.write(toFile: path + ".log", atomically: true, encoding: .utf8) }
            typealias ArrFn = @convention(c) (CFArray, CGRect, UInt32) -> Unmanaged<CGImage>?
            guard let s2 = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { log("dlsym"); return }
            let fromArr = unsafeBitCast(s2, to: ArrFn.self)
            // window info comes front to back; keep this process's windows
            guard let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, 0) as? [[String: Any]] else { log("list"); return }
            let ids = info.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }.compactMap { $0[kCGWindowNumber as String] as? Int }
            var ptrs: [UnsafeRawPointer?] = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
            let arr = CFArrayCreate(nil, &ptrs, ptrs.count, nil)!
            let f = w.frame, sh = NSScreen.screens[0].frame.height
            let r = CGRect(x: f.minX, y: sh - f.maxY, width: f.width, height: f.height)
            guard let img = fromArr(arr, r, 1)?.takeRetainedValue() else { log("img ids=\(ids) r=\(r)"); return }
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            return
        }
        if cmd.hasPrefix("menukey:"), let m = openMenu {       // menukey:<letter> — the open menu's item with that key (menus ignore posted events)
            let c = String(cmd.dropFirst(8))
            m.cancelTrackingWithoutAnimation()
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                        characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: 0) { _ = m.performKeyEquivalent(with: e) }
            return
        }
        if cmd.hasPrefix("menutree:"), let m = openMenu {      // menutree:/path.txt — what the open menu contains
            func tree(_ m: NSMenu, _ indent: String) -> String {
                m.items.map { "\(indent)\($0.title)\($0.state == .on ? " ✓" : "") [\($0.keyEquivalent)]\n" + ($0.submenu.map { tree($0, indent + "  ") } ?? "") }.joined()
            }
            try? tree(m, "").write(toFile: String(cmd.dropFirst(9)), atomically: true, encoding: .utf8)
            return
        }
        if cmd.hasPrefix("context:") {                          // context:<outfile>|<submenu>|<item> — lists the context menu, opens that submenu and picks the item
            let v = cmd.dropFirst(8).components(separatedBy: "|")
            guard v.count == 3, let m = main.activePanel.contextMenu() else { return }
            var out = m.items.map { $0.title }.joined(separator: "\n") + "\n--\n"
            if let sub = m.item(withTitle: v[1])?.submenu {
                sub.delegate?.menuNeedsUpdate?(sub)
                out += sub.items.map { $0.title }.joined(separator: "\n")
                var i = sub.indexOfItem(withTitle: v[2])
                if v[2].hasPrefix("/"), let first = sub.items.firstIndex(where: { $0.representedObject is URL }) {     // an app the system doesn't list
                    i = first; sub.items[i].representedObject = URL(fileURLWithPath: v[2])
                }
                if i >= 0 { sub.performActionForItem(at: i) }
            }
            try? out.write(toFile: v[0], atomically: true, encoding: .utf8)
            return
        }
        if cmd.hasPrefix("servers:") {                          // servers:<name>,<name> or servers:denied — as if found on the network
            let v = String(cmd.dropFirst(8))
            FileServers.shared.pretend(v == "denied" ? [] : v.split(separator: ",").map(String.init), denied: v == "denied")
            return
        }
        if cmd.hasPrefix("editor:") {                           // editor:<outfile> — its state; editor:<outfile>|<js> — a question to the preview
            let v = cmd.dropFirst(7).split(separator: "|", maxSplits: 1).map(String.init)
            func write(_ s: String) { try? s.write(toFile: v[0], atomically: true, encoding: .utf8) }
            guard let e = Editor.front else { write("no editor"); return }
            if v.count > 1 { e.evaluatePreview(v[1], write) } else { write("open=\(Editor.open.count) " + e.debugDump()) }
            return
        }
        if cmd.hasPrefix("send:") { target(w).firstResponder?.tryToPerform(Selector(String(cmd.dropFirst(5))), with: nil); return }
        if cmd.hasPrefix("cancelmenus") { openMenu?.cancelTrackingWithoutAnimation(); NSApp.mainMenu?.cancelTracking(); return }
        if cmd.hasPrefix("snap:") {
            var path = String(cmd.dropFirst(5))
            var named: NSWindow?
            // snap:@Window Title@/path.png — a specific window
            if path.hasPrefix("@"), let end = path.dropFirst().firstIndex(of: "@") {
                let title = String(path[path.index(after: path.startIndex)..<end])
                named = NSApp.windows.first { $0.isVisible && $0.title.hasPrefix(title) }
                path = String(path[path.index(after: end)...])
            }
            typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
            let fn = unsafeBitCast(sym, to: Fn.self)
            // kCGWindowListOptionIncludingWindow = 8, kCGWindowImageBoundsIgnoreFraming = 1
            // capture the main window, or the sheet/panel on top of it when there is one
            let target = named ?? target(w)
            guard let img = fn(.null, 8, UInt32(target.windowNumber), 1)?.takeRetainedValue() else { return }
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        } else if cmd.hasPrefix("key:") {
            let parts = cmd.dropFirst(4).split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, let code = UInt16(parts[0]) else { return }
            var flags: NSEvent.ModifierFlags = []
            if parts[2].contains("c") { flags.insert(.command) }
            if parts[2].contains("t") { flags.insert(.control) }
            if parts[2].contains("o") { flags.insert(.option) }
            if parts[2].contains("s") { flags.insert(.shift) }
            var chars = parts[1]
            if let fk = fnChars[code] { chars = String(Character(UnicodeScalar(fk)!)); flags.insert(.function) }
            post(code: code, chars: chars, flags: flags, window: target(w))
        } else if cmd.hasPrefix("text:") {
            for ch in cmd.dropFirst(5) { post(code: 0, chars: String(ch), flags: [], window: target(w)) }
        } else if cmd.hasPrefix("settext:") {
            let win = target(w)
            if let ed = win.firstResponder as? NSTextView { ed.selectAll(nil); ed.insertText(String(cmd.dropFirst(8)), replacementRange: ed.selectedRange()) }
        } else if cmd.hasPrefix("click:") {
            let title = String(cmd.dropFirst(6))
            let win = target(w)
            func find(_ v: NSView) -> NSButton? {
                if let b = v as? NSButton, b.title == title { return b }
                for s in v.subviews { if let b = find(s) { return b } }
                return nil
            }
            if let root = win.contentView?.superview ?? win.contentView, let b = find(root) { b.performClick(nil) }
        } else if cmd.hasPrefix("menu:") {
            // menu:<title> — perform the first main-menu item with this title (prefix match)
            let title = String(cmd.dropFirst(5))
            func find(_ m: NSMenu) -> (NSMenu, Int)? {
                for (i, it) in m.items.enumerated() {
                    if it.title.hasPrefix(title), it.action != nil { return (m, i) }
                    if let sub = it.submenu, let r = find(sub) { return r }
                }
                return nil
            }
            if let mm = NSApp.mainMenu, let (m, i) = find(mm), let a = m.items[i].action {
                let it = m.items[i]
                if !NSApp.sendAction(a, to: it.target ?? (main.responds(to: a) ? main as AnyObject : NSApp), from: it) { _ = NSApp.sendAction(a, to: NSApp.delegate, from: it) }
            }
        } else if cmd.hasPrefix("theme:") {
            // theme:dark | theme:light | theme:system | theme:darkskin=<name> | theme:lightskin=<name>
            let v = String(cmd.dropFirst(6))
            if let m = ThemeManager.Mode(rawValue: v) { ThemeManager.shared.mode = m }
            else if v.hasPrefix("darkskin=") { ThemeManager.shared.darkSkinName = String(v.dropFirst(9)) }
            else if v.hasPrefix("lightskin=") { ThemeManager.shared.lightSkinName = String(v.dropFirst(10)) }
            else if v == "list" { try? ThemeManager.shared.availableSkins.map { "\($0.isDark ? "D" : "L") \($0.name)" }.joined(separator: "\n").write(toFile: "/tmp/bifold-skins.txt", atomically: true, encoding: .utf8) }
        } else if cmd.hasPrefix("usermenu:") {
            let key = cmd.dropFirst(9).first
            if let e = UserMenu.load().first(where: { $0.hotkey == key }) { main.runUserMenuEntry(e) }
        } else if cmd.hasPrefix("col:") {          // col:permissions  or  col:size=140
            let v = cmd.dropFirst(4).split(separator: "=")
            if let c = Column(rawValue: String(v[0])) {
                if v.count > 1, let w = Double(v[1]) { main.activePanel.setColumnWidth(c, w) } else { main.activePanel.toggleColumn(c) }
            }
        } else if cmd == "headermenu" {
            main.activePanel.popUpHeaderMenu()
        } else if cmd.hasPrefix("termprofile:") {
            let v = String(cmd.dropFirst(12)); ThemeManager.shared.terminalProfileName = v.isEmpty ? nil : v
        } else if cmd.hasPrefix("dblclick:") {        // dblclick:<x>,<y from the window top> — a double click in the main window
            let v = cmd.dropFirst(9).split(separator: ",").compactMap { Double($0) }
            guard v.count == 2 else { return }
            let pt = NSPoint(x: v[0], y: w.frame.height - v[1])
            for n in 1...2 { for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: t, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            } }
        } else if cmd.hasPrefix("mouse:") {           // mouse:<x>,<y from the top>[,<to x>,<to y>][:mods] — a click, or a drag
            let part = cmd.dropFirst(6).split(separator: ":"), v = part[0].split(separator: ",").compactMap { Double($0) }
            guard v.count >= 2 else { return }
            var flags: NSEvent.ModifierFlags = []
            if part.count > 1 { if part[1].contains("c") { flags.insert(.command) }; if part[1].contains("o") { flags.insert(.option) } }
            func send(_ t: NSEvent.EventType, _ x: Double, _ y: Double) {
                if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: w.frame.height - y), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
            // "d": straight to the view, because a click in a window in the background only activates it for most views
            if part.count > 1, part[1].contains("d"), let root = w.contentView?.superview,
               let view = root.hitTest(NSPoint(x: v[0], y: w.frame.height - v[1])),
               let e = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: v[0], y: w.frame.height - v[1]), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                send(.leftMouseUp, v[0], v[1])
                view.mouseDown(with: e)
                return
            }
            send(.leftMouseDown, v[0], v[1])
            if v.count == 4 { for i in 1...20 { send(.leftMouseDragged, v[0] + (v[2] - v[0]) * Double(i) / 20, v[1] + (v[3] - v[1]) * Double(i) / 20) } }
            send(.leftMouseUp, v.count == 4 ? v[2] : v[0], v.count == 4 ? v[3] : v[1])
        } else if cmd.hasPrefix("update:") {         // update:<version it pretends to be>|<app to replace>|<feed>|<app opened instead of the new version>
            let v = cmd.dropFirst(7).components(separatedBy: "|")
            guard v.count == 4, let feed = URL(string: v[2]) else { return }
            Updates.current = v[0]; Updates.app = URL(fileURLWithPath: v[1]); Updates.feed = feed
            Updates.relaunch = { _ in Updates.openWhenGone(URL(fileURLWithPath: v[3])) }
            Updates.checkNow()
        } else if cmd.hasPrefix("frame") {
            try? NSStringFromRect(w.frame).write(toFile: String(cmd.dropFirst(6)), atomically: true, encoding: .utf8)
        } else if cmd.hasPrefix("wheel:") {          // wheel:<lines>  (negative = wheel down) sent to the active panel
            guard let n = Int32(cmd.dropFirst(6)), let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: n, wheel2: 0, wheel3: 0),
                  let e = NSEvent(cgEvent: cg), let v = w.firstResponder as? NSView else { return }
            v.scrollWheel(with: e)
        } else if cmd.hasPrefix("bench:") {          // bench:<n>:<outfile> — n cursor moves down, each displayed
            let v = cmd.dropFirst(6).split(separator: ":", maxSplits: 1).map(String.init)
            guard v.count == 2, let n = Int(v[0]) else { return }
            let p = main.activePanel, t0 = CACurrentMediaTime()
            for _ in 0..<n { p.moveCursor(1); w.displayIfNeeded() }
            let ms = (CACurrentMediaTime() - t0) * 1000 / Double(n)
            try? String(format: "%.2f ms/move", ms).write(toFile: v[1], atomically: true, encoding: .utf8)
        } else if cmd.hasPrefix("icon:") {           // icon:/path.png — the current Dock icon image
            if let t = NSApp.applicationIconImage?.tiffRepresentation, let r = NSBitmapImageRep(data: t) {
                try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(cmd.dropFirst(5))))
            }
        } else if cmd.hasPrefix("go:") {             // go:/path — the active panel goes there (a file: its folder, cursor on it)
            main.activePanel.navigate(to: URL(fileURLWithPath: String(cmd.dropFirst(3))))
        } else if cmd.hasPrefix("dump:") {
            let path = String(cmd.dropFirst(5))
            try? main.debugDump().write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    static let fnChars: [UInt16: Int] = [122: NSF1FunctionKey, 120: NSF2FunctionKey, 99: NSF3FunctionKey, 118: NSF4FunctionKey,
                                         96: NSF5FunctionKey, 97: NSF6FunctionKey, 98: NSF7FunctionKey, 100: NSF8FunctionKey,
                                         101: NSF9FunctionKey, 109: NSF10FunctionKey, 126: NSUpArrowFunctionKey,
                                         125: NSDownArrowFunctionKey, 123: NSLeftArrowFunctionKey, 124: NSRightArrowFunctionKey,
                                         115: NSHomeFunctionKey, 119: NSEndFunctionKey, 116: NSPageUpFunctionKey, 121: NSPageDownFunctionKey]

    static func post(code: UInt16, chars: String, flags: NSEvent.ModifierFlags, window: NSWindow) {
        let ign = flags.contains(.control) || flags.contains(.command) ? chars.lowercased() : chars
        var c = chars
        if flags.contains(.control), let s = chars.lowercased().unicodeScalars.first, s.value >= 97, s.value <= 122 {
            c = String(Character(UnicodeScalar(s.value - 96)!))
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: ign,
                                        isARepeat: false, keyCode: code) {
                // ⌘ keys go through the active app's key window, and the test app is never active: ask the editor itself
                if type == .keyDown, flags.contains(.command), window is EditorWindow, window.performKeyEquivalent(with: e) { continue }
                NSApp.postEvent(e, atStart: false)
            }
        }
    }
}
