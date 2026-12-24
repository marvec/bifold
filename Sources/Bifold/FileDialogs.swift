import AppKit

/// The mc file dialogs behind F5–F8, ⌃X and + / −.
extension MainWindowController {
    private var prefs: UserDefaults { .standard }
    private func pref(_ k: String, _ fallback: Bool) -> Bool { prefs.object(forKey: "op.\(k)") as? Bool ?? fallback }

    /// After an operation: what was done loses its mark, the rest stays marked (as in mc).
    private func finish(_ r: FileJob.Result, _ src: PanelController, _ dst: PanelController? = nil, row: Int? = nil) {
        src.marked = src.marked.filter { !r.finished.contains($0.path) }
        src.reload(); dst?.reload()
        if !r.background {                    // a job ending in the background leaves the cursor and focus alone
            if let row { src.setCursor(row) }
            src.focus()
        }
    }

    /// Marked files, without those inside another marked folder (possible in the tree view).
    private func sources(_ p: PanelController) -> [URL] {
        let t = p.targets.map { $0.url }
        let paths = Set(t.map { $0.path })
        return t.filter { u in
            var d = u.deletingLastPathComponent()
            while d.path != "/" { if paths.contains(d.path) { return false }; d.deleteLastPathComponent() }
            return true
        }
    }

    // MARK: Copy, move, rename

    func transfer(move: Bool) {
        let src = activePanel, dst = otherPanel, urls = sources(src)
        guard !urls.isEmpty else { return }
        transferDialog(urls, to: (Archives.displayPath(dst.currentURL) ?? dst.currentURL.path) + (dst.currentURL.path == "/" ? "" : "/"),
                       title: move ? "Move" : "Copy", move: move, src: src, dst: dst)
    }

    private func transferDialog(_ urls: [URL], to: String, title: String, move: Bool, src: PanelController, dst: PanelController) {
        let d = Dialog(title, width: 640)
        let base = src.currentURL, paths = urls.map { $0.path }
        let mask = d.field("\(title) \(FileOperations.describe(urls)) with source &mask:", "*", history: "mask")
        let shell = d.check("&Using shell patterns", pref("shell", true))
        if !shell.isOn { mask.stringValue = "^(.*)$" }
        let dest = d.field("&to:", to, history: "destination", path: base)
        let preview = d.text(" ", muted: true, lines: 4)
        d.separator()
        // a move has no "follow links": within a volume it only renames
        let first = d.checks([move ? ("Preserve attri&butes", pref("preserve", true)) : ("&Follow links", false),
                              ("Di&ve into subdir if exists", false)])
        let second = move ? d.checks([("&Stable symlinks", false)], columns: 2)
                          : d.checks([("&Preserve attributes", pref("preserve", true)), ("&Stable symlinks", false)])
        let follow = move ? nil : first[0], preserve = move ? first[0] : second[0], dive = first[1], stable = second[second.count - 1]
        d.separator()

        func plan() throws -> TransferPlan {
            try TransferPlan.make(sources: paths, to: dest.stringValue, mask: mask.stringValue, patterns: shell.isOn, base: base, move: move)
        }
        func refresh() {
            do {
                let p = try plan()
                var lines = p.items.prefix(2).map { "\(($0.src as NSString).lastPathComponent) → \(Archives.displayPath(URL(fileURLWithPath: $0.dst)) ?? $0.dst)" }
                if p.items.count > 2 { lines.append("… and \(p.items.count - 2) more") }
                var notes: [String] = []
                if p.createsDirectory { notes.append("creates the directory \((p.directory as NSString).lastPathComponent)") }
                if p.unmatched > 0 { notes.append("\(p.unmatched) not matching the mask") }
                if !notes.isEmpty { lines.append("(" + notes.joined(separator: ", ") + ")") }
                preview.stringValue = lines.joined(separator: "\n")
            } catch { preview.stringValue = error.localizedDescription }
            d.fit()
        }
        mask.onChange = refresh; dest.onChange = refresh
        shell.onPress = {
            // the "everything" mask is written differently in each syntax
            if shell.isOn, mask.stringValue == "^(.*)$" { mask.stringValue = "*" } else if !shell.isOn, mask.stringValue == "*" { mask.stringValue = "^(.*)$" }
            refresh()
        }
        func start(background: Bool) {
            let p: TransferPlan
            do { p = try plan() } catch { d.showError(error.localizedDescription); return }
            let o = TransferOptions(move: move, followLinks: follow?.isOn ?? false, preserve: preserve.isOn, dive: dive.isOn, stableLinks: stable.isOn)
            // the other options are one-off choices and start switched off every time
            for (k, c) in [("shell", shell), ("preserve", preserve)] { self.prefs.set(c.isOn, forKey: "op.\(k)") }
            dest.remember(); if !["*", "^(.*)$"].contains(mask.stringValue) { mask.remember() }
            d.close {
                if background { src.focus() }
                FileOperations.transfer(p, o, background: background, window: self.window) { self.finish($0, src, dst) }
            }
        }
        d.buttons([("&OK", { start(background: false) }), ("Back&ground", { start(background: true) }), ("&Cancel", { d.onCancel?() })])
        d.text(Dialogs.hint, muted: true)
        d.onCancel = { d.close { src.focus() } }
        d.initialFocus = dest
        refresh()
        d.present(on: window)
    }

    /// One file: its new name, taken literally. Several: the move dialog with masks, within the folder.
    func rename() {
        let p = activePanel, urls = sources(p)
        guard let u = urls.first else { return }
        let dir = u.deletingLastPathComponent()
        if urls.count > 1 {
            guard urls.allSatisfy({ $0.deletingLastPathComponent() == dir }) else {
                Dialogs.error("The marked files are in different directories. Rename them one directory at a time.", window: window); return
            }
            let here = Archives.displayPath(dir) ?? dir.path
            transferDialog(urls, to: (here == "/" ? "" : here) + "/*", title: "Rename", move: true, src: p, dst: otherPanel)
            return
        }
        let old = u.lastPathComponent
        let d = Dialog("Rename")
        let f = d.field("Rename “\(old)” &to:", old, history: "rename", path: dir)
        f.selectStem = true
        d.onCancel = { d.close { p.focus() } }
        d.buttons([("&OK", {
            let new = f.stringValue
            if new == old { d.onCancel?(); return }
            do {
                let plan = try TransferPlan.make(sources: [u.path], to: new, patterns: nil, base: dir, move: true)
                let t = plan.items[0].dst
                if TransferPlan.isDirectory(t), !TransferPlan.sameFile(t, u.path) { throw NameMask.Failure("The directory “\(new)” already exists") }
                f.remember()
                d.close {
                    FileOperations.transfer(plan, TransferOptions(move: true), window: self.window) { r in
                        self.finish(r, p, self.otherPanel)
                        if !r.background, !r.finished.isEmpty, dir == p.currentURL, plan.directory == dir.path { p.navigate(to: p.currentURL, select: (t as NSString).lastPathComponent); p.focus() }
                    }
                }
            } catch { d.showError(error.localizedDescription) }
        }), ("&Cancel", { d.onCancel?() })])
        d.present(on: window)
    }

    // MARK: Make directory

    func makeDirectoryDialog() {
        let p = activePanel, dir = p.currentURL
        let d = Dialog("Create a new directory")
        let f = d.field("Enter directory &name:", "", history: "mkdir", path: dir)
        let c = d.checks([("Create &parent directories", pref("mkdir.parents", true)), ("&Enter the new directory", pref("mkdir.enter", false))])
        d.onCancel = { d.close { p.focus() } }
        d.buttons([("&OK", {
            guard !f.stringValue.isEmpty else { d.showError("Enter a name"); return }
            let u = URL(fileURLWithPath: Archives.resolve((f.stringValue as NSString).expandingTildeInPath), relativeTo: dir).standardizedFileURL
            if let why = Archives.readOnlyReason([u]) { d.showError(why); return }
            if FileManager.default.fileExists(atPath: u.path) { d.showError("“\(f.stringValue)” already exists"); return }
            do { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: c[0].isOn) } catch { d.showError(error.localizedDescription); return }
            f.remember()
            self.prefs.set(c[0].isOn, forKey: "op.mkdir.parents"); self.prefs.set(c[1].isOn, forKey: "op.mkdir.enter")
            d.close {
                if c[1].isOn { p.navigate(to: u) } else {
                    // the cursor goes to the new directory, or to the first new part of a longer path
                    let here = dir.standardizedFileURL.path, prefix = here == "/" ? "/" : here + "/"
                    if u.path.hasPrefix(prefix), let n = u.path.dropFirst(prefix.count).split(separator: "/").first { p.navigate(to: dir, select: String(n)) } else { p.reload() }
                }
                self.otherPanel.reload()
                p.focus()
            }
        }), ("&Cancel", { d.onCancel?() })])
        d.present(on: window)
    }

    // MARK: Delete

    func deleteFiles(permanent: Bool) {
        let p = activePanel, urls = sources(p)
        guard !urls.isEmpty else { return }
        let d = Dialog("Delete")
        d.text(urls.count == 1 ? "Delete “\(urls[0].lastPathComponent)”?" : "Delete \(urls.count) items?")
        if urls.count > 1 { d.text(urls.prefix(6).map { "  " + $0.lastPathComponent }.joined(separator: "\n") + (urls.count > 6 ? "\n  …" : ""), muted: true, lines: 7) }
        let size = d.text("Counting…", muted: true)
        d.separator()
        let trash = d.check("Move to &Trash (can be restored)", !permanent)
        let ask = d.check("Ask before deleting each non-&empty directory", pref("askNonEmpty", false))
        var b: [DialogButton] = []
        func refresh() {
            ask.isEnabled = !trash.isOn
            b[0].rename(trash.isOn ? "&Move to Trash" : "&Delete"); b[0].destructive = !trash.isOn
        }
        var counting = true
        d.onCancel = { counting = false; d.close { p.focus() } }
        b = d.buttons([("&Delete", {
            counting = false
            self.prefs.set(ask.isOn, forKey: "op.askNonEmpty")
            let row = p.cursorRow
            d.close {
                FileOperations.delete(urls, trash: trash.isOn, askNonEmpty: ask.isOn, window: self.window) { self.finish($0, p, self.otherPanel, row: row) }
            }
        }), ("&Cancel", { d.onCancel?() })])
        trash.onPress = refresh
        refresh()
        d.initialFocus = b[0]
        d.present(on: window)
        // what is about to go: counted while the question is open
        DispatchQueue.global(qos: .userInitiated).async { [weak size] in
            var files = 0, dirs = 0, bytes: Int64 = 0
            func add(_ path: String) {
                var st = stat()
                guard lstat(path, &st) == 0 else { return }
                if st.st_mode & S_IFMT == S_IFDIR { dirs += 1 } else { files += 1; bytes += Int64(st.st_size) }
            }
            for u in urls {
                add(u.path)
                if (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
                for case let n as String in FileManager.default.enumerator(atPath: u.path) ?? .init() { add(u.path + "/" + n); if !counting { return } }
            }
            DispatchQueue.main.async { size?.stringValue = "\(files) file\(files == 1 ? "" : "s"), \(dirs) director\(dirs == 1 ? "y" : "ies"), \(Fmt.bytes(bytes)) bytes" }
        }
    }

    // MARK: Links

    enum LinkKind { case symbolic, relative, hard }

    func linkDialog(_ kind: LinkKind) {
        let p = activePanel, other = otherPanel, urls = sources(p)
        guard !urls.isEmpty else { return }
        let dir = Archives.displayPath(other.currentURL) ?? other.currentURL.path, single = urls.count == 1
        let folder = dir == "/" ? "/" : dir + "/"
        let d = Dialog(kind == .hard ? "Hard link" : "Symbolic link", width: 620)
        // the target can be edited for a single symbolic link
        let target = single && kind != .hard ? d.field("Link &pointing to:", urls[0].path) : nil
        let name = d.field(target != nil ? "&named:" : "Link \(FileOperations.describe(urls)) &to:", folder + (single ? urls[0].lastPathComponent : ""), history: "link", path: p.currentURL)
        let relative = kind == .hard ? nil : d.check("&Relative link", kind == .relative)
        var edited = false
        func plan() throws -> TransferPlan { try TransferPlan.make(sources: urls.map { $0.path }, to: name.stringValue, patterns: nil, base: p.currentURL, move: false) }
        func pointing(_ src: String, _ dst: String) -> String {
            relative?.isOn == true ? FileEngine.relativePath(to: src, from: (dst as NSString).deletingLastPathComponent) : src
        }
        func refresh() { if !edited, let t = target, let i = (try? plan())?.items.first { t.stringValue = pointing(i.src, i.dst) } }
        target?.onChange = { edited = true }
        name.onChange = refresh
        relative?.onPress = { edited = false; refresh() }
        refresh()
        d.onCancel = { d.close { p.focus() } }
        d.buttons([("&OK", {
            do {
                let pl = try plan()
                if pl.createsDirectory { throw NameMask.Failure("The directory “\(pl.directory)” doesn't exist") }
                if let why = Archives.readOnlyReason([URL(fileURLWithPath: pl.directory)]) { throw NameMask.Failure(why) }
                for i in pl.items {
                    let ok = kind == .hard ? link(i.src, i.dst) : symlink(target?.stringValue ?? pointing(i.src, i.dst), i.dst)
                    if ok != 0 { throw NameMask.Failure("“\((i.dst as NSString).lastPathComponent)”: \(String(cString: strerror(errno)))") }
                }
                name.remember()
                d.close { p.marked = []; p.reload(); other.reload(); p.focus() }
            } catch { d.showError(error.localizedDescription); p.reload(); other.reload() }
        }), ("&Cancel", { d.onCancel?() })])
        d.initialFocus = name
        d.present(on: window)
    }

    func editSymlinkDialog() {
        let p = activePanel
        guard let it = p.cursorItem, !it.isParent else { return }
        guard it.isSymlink, let old = try? FileManager.default.destinationOfSymbolicLink(atPath: it.path) else {
            Dialogs.error("“\(it.name)” is not a symbolic link.", title: "Edit symlink", window: window); return
        }
        let d = Dialog("Edit symlink", width: 620)
        let f = d.field("Symlink “\(it.name)” &points to:", old, path: it.url.deletingLastPathComponent())
        d.onCancel = { d.close { p.focus() } }
        d.buttons([("&OK", {
            guard !f.stringValue.isEmpty else { d.showError("Enter a path"); return }
            if let why = Archives.readOnlyReason([it.url]) { d.showError(why); return }
            let tmp = it.url.deletingLastPathComponent().path + "/.bifold-\(UUID().uuidString.prefix(12))"
            if symlink(f.stringValue, tmp) != 0 || Darwin.rename(tmp, it.path) != 0 {
                let e = String(cString: strerror(errno)); unlink(tmp); d.showError(e); return
            }
            d.close { p.reload(); p.focus() }
        }), ("&Cancel", { d.onCancel?() })])
        d.present(on: window)
    }

    // MARK: Permissions and owner

    func attributesDialog() {
        let p = activePanel, urls = sources(p)
        let stats: [stat] = urls.compactMap { var s = stat(); return stat($0.path, &s) == 0 ? s : nil }
        guard let first = stats.first else { return }
        let hasDirs = stats.contains { $0.st_mode & S_IFMT == S_IFDIR }
        let d = Dialog("Permissions and owner", width: 600)
        d.text(FileOperations.describe(urls))
        d.separator()
        let bits: [(String, mode_t)] = [("&Read by owner", 0o400), ("&Write by owner", 0o200), ("E&xecute by owner", 0o100),
                                        ("R&ead by group", 0o040), ("Wr&ite by group", 0o020), ("Exec&ute by group", 0o010),
                                        ("Re&ad by others", 0o004), ("Write &by others", 0o002), ("Execute by ot&hers", 0o001),
                                        ("&Set user ID", 0o4000), ("Set &group ID", 0o2000), ("Stic&ky", 0o1000)]
        var boxes: [DialogCheck] = []
        for r in stride(from: 0, to: 12, by: 3) { boxes += d.checks(bits[r..<r + 3].map { ($0.0, first.st_mode & $0.1 != 0) }) }
        for (b, bit) in zip(boxes, bits) where Set(stats.map { $0.st_mode & bit.1 }).count > 1 { b.allowsMixedState = true; b.state = .mixed }
        d.separator()
        let sameOwner = Set(stats.map { $0.st_uid }).count == 1, sameGroup = Set(stats.map { $0.st_gid }).count == 1
        let owner = sameOwner ? FileItem.userName(first.st_uid) : "", group = sameGroup ? FileItem.groupName(first.st_gid) : ""
        let fs = d.fieldRow([("&Octal:", "", 60), ("Ow&ner:", owner, 130), ("Grou&p:", group, 130)])
        func showOctal() {
            fs[0].stringValue = boxes.contains { $0.state == .mixed } ? "" : String(zip(boxes, bits).reduce(0) { $1.0.isOn ? $0 | Int($1.1.1) : $0 }, radix: 8).leftPad(4)
        }
        showOctal()
        for b in boxes { b.onPress = showOctal }
        func octal() -> mode_t? { let s = fs[0].stringValue; return s.count <= 4 ? mode_t(s, radix: 8) : nil }
        fs[0].onChange = { if let m = octal() { for (b, bit) in zip(boxes, bits) { b.state = m & bit.1 != 0 ? .on : .off } } }
        let deep = hasDirs ? d.check("Also everything inside the directories (recursive&ly)", false) : nil
        let keepX = hasDirs ? d.check("… but leave execute rights o&f files inside as they are", true) : nil
        keepX?.isEnabled = false
        deep?.onPress = { keepX?.isEnabled = deep?.isOn ?? false }
        if stats.count > 1 { d.text("[-] differs between the files and stays as it is; so does an empty owner or group", muted: true) }
        d.onCancel = { d.close { p.focus() } }
        d.buttons([("OK", {
            var a = FileEngine.Attributes()
            if !fs[0].stringValue.isEmpty, octal() == nil { d.showError("“\(fs[0].stringValue)” is not an octal mode such as 0644"); return }
            for (b, bit) in zip(boxes, bits) { if b.state == .on { a.set |= bit.1 } else if b.state == .off { a.clear |= bit.1 } }
            let u = fs[1].stringValue, g = fs[2].stringValue
            if !u.isEmpty { guard let id = getpwnam(u)?.pointee.pw_uid ?? uid_t(u) else { d.showError("There is no user “\(u)”"); return }; if u != owner || deep?.isOn == true { a.owner = id } }
            if !g.isEmpty { guard let id = getgrnam(g)?.pointee.gr_gid ?? gid_t(g) else { d.showError("There is no group “\(g)”"); return }; if g != group || deep?.isOn == true { a.group = id } }
            if let why = Archives.readOnlyReason(urls) { d.showError(why); return }
            a.recursive = deep?.isOn ?? false; a.keepFileExecute = keepX?.isOn ?? true
            d.close {
                FileJob.run("Changing attributes of \(FileOperations.describe(urls))", window: self.window, work: { try $0.change(urls.map { $0.path }, a) }) { self.finish($0, p, self.otherPanel) }
            }
        }), ("&Cancel", { d.onCancel?() })])
        d.present(on: window)
    }

    // MARK: Background jobs

    func jobsDialog() {
        let jobs = FileJob.active.filter { $0.inBackground }
        if jobs.count == 1 { jobs[0].bringToFront(); return }
        let d = Dialog("Background jobs", width: 600)
        if jobs.isEmpty { d.text("Nothing is running in the background.") }
        for (i, j) in jobs.prefix(9).enumerated() {
            d.buttons([("&\(i + 1)  \(j.summary)", { d.close { if FileJob.active.contains(where: { $0 === j }) { j.bringToFront() } } })])
        }
        d.onCancel = { d.close { self.activePanel.focus() } }
        d.buttons([("&Close", { d.onCancel?() })])
        d.present(on: window)
    }

    // MARK: Select group

    func selectGroup(mark: Bool) {
        let p = activePanel
        let d = Dialog(mark ? "Select group" : "Unselect group", width: 500)
        let f = d.field("&Pattern (several separated by ;):", prefs.string(forKey: "groupPattern") ?? "*", history: "group")
        let c = d.checks([("&Files only", pref("group.filesOnly", true)), ("Case &sensitive", pref("group.case", false))])
        let shell = d.check("&Using shell patterns", pref("group.shell", true))
        d.onCancel = { d.close { p.focus() } }
        d.buttons([("&OK", {
            guard !f.stringValue.isEmpty else { d.showError("Enter a pattern"); return }
            do { try p.markGroup(.init(pattern: f.stringValue, filesOnly: c[0].isOn, caseSensitive: c[1].isOn, shell: shell.isOn), mark: mark) }
            catch { d.showError("“\(f.stringValue)” isn't a valid regular expression"); return }
            f.remember()
            self.prefs.set(f.stringValue, forKey: "groupPattern")
            for (k, b) in [("filesOnly", c[0]), ("case", c[1]), ("shell", shell)] { self.prefs.set(b.isOn, forKey: "op.group.\(k)") }
            d.close { p.focus() }
        }), ("&Cancel", { d.onCancel?() })])
        d.present(on: window)
    }
}

private extension String {
    func leftPad(_ n: Int) -> String { String(repeating: "0", count: max(0, n - count)) + self }
}
