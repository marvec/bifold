import AppKit

/// A mounted volume, as Finder would list it.
struct Volume {
    enum Kind { case boot, local, network }
    let path: String, name: String, kind: Kind
    let free: UInt64, size: UInt64
    /// What is mounted: a device, or "//user@server/share"
    let source: String

    var symbol: String {
        switch kind { case .boot: return "internaldrive"; case .local: return "externaldrive"; case .network: return "externaldrive.connected.to.line.below" }
    }
    /// "112G free of 466G", as in the status line
    var space: String {
        size == 0 ? "" : "\(Fmt.size(Int64(clamping: free))) free of \(Fmt.size(Int64(clamping: size)))"
    }
    func contains(_ p: String) -> Bool { path == "/" || p == path || p.hasPrefix(path + "/") }

    /// The startup volume first, the others by name. Never waits for a network volume that doesn't answer:
    /// the kernel's last known numbers are good enough for those.
    static func mounted() -> [Volume] {
        var list: UnsafeMutablePointer<statfs>?
        let n = Int(getmntinfo_r_np(&list, MNT_NOWAIT))
        guard n > 0, let list else { return [] }
        defer { Darwin.free(list) }
        func string<T>(_ t: T) -> String { withUnsafeBytes(of: t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        var out: [Volume] = []
        for i in 0..<n {
            var fs = list[i]
            guard fs.f_flags & UInt32(MNT_DONTBROWSE) == 0 else { continue }
            let path = string(fs.f_mntonname), local = fs.f_flags & UInt32(MNT_LOCAL) != 0
            if local { _ = statfs(path, &fs) }
            let name = path == "/" ? (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "/" : (path as NSString).lastPathComponent
            out.append(Volume(path: path, name: name, kind: path == "/" ? .boot : local ? .local : .network,
                              free: UInt64(fs.f_bavail) * UInt64(fs.f_bsize), size: UInt64(fs.f_blocks) * UInt64(fs.f_bsize),
                              source: string(fs.f_mntfromname)))
        }
        return out.sorted { a, b in a.path == "/" || (b.path != "/" && nameCompare(a.name, b.name) == .orderedAscending) }
    }

    static func containing(_ path: String, in list: [Volume] = mounted()) -> Volume? {
        list.filter { $0.contains(path) }.max { $0.path.count < $1.path.count }
    }
}

/// One letter per title for a pop-up menu: the first letter that is still free, so "Backup" is B as long as no other took it.
func menuLetters(_ titles: [String]) -> [String] {
    var used = Set<Character>()
    return titles.map { t in
        guard let c = t.lowercased().first(where: { $0.isASCII && $0.isLetter && !used.contains($0) }) else { return "" }
        used.insert(c)
        return String(c)
    }
}

/// Switching volumes, like drives in DOS: ⌥F1 for the left panel, ⌥F2 for the right one.
/// Each panel remembers where it was on every volume.
extension MainWindowController {
    func observeVolumes() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            // a panel can't stay on a volume that is gone
            for p in [self.left!, self.right!] where !FileManager.default.fileExists(atPath: p.currentURL.path) { p.navigate(to: URL(fileURLWithPath: NSHomeDirectory())) }
        }
    }

    @objc func leftVolumes(_ sender: Any?) { showVolumes(left) }
    @objc func rightVolumes(_ sender: Any?) { showVolumes(right) }

    func showVolumes(_ p: PanelController) {
        let m = NSMenu(title: "Volumes")
        FileServers.shared.start()
        fillVolumes(m, for: p, letters: true)
        popUp(m, at: p)
    }

    func fillVolumes(_ m: NSMenu, for p: PanelController, letters: Bool) {
        m.removeAllItems()
        let volumes = Volume.mounted(), current = Volume.containing(Archives.hostFolder(p.currentURL).path, in: volumes)?.path
        let keys = menuLetters(volumes.map { $0.name })
        for (v, k) in zip(volumes, keys) {
            let mi = NSMenuItem(title: v.name, action: #selector(pickVolume(_:)), keyEquivalent: letters ? k : "")
            mi.keyEquivalentModifierMask = []
            mi.attributedTitle = volumeTitle(v.name, v.space)
            mi.image = NSImage(systemSymbolName: v.symbol, accessibilityDescription: nil)
            mi.state = v.path == current ? .on : .off
            mi.target = self
            mi.representedObject = (v.path, p) as (String, PanelController)
            m.addItem(mi)
        }
        fillServers(m, for: p, letters: letters)
        FileServers.shared.onChange = { [weak self, weak m, weak p] in
            if let self, let m, let p { self.fillServers(m, for: p, letters: letters) }
        }
    }

    @objc private func pickVolume(_ s: NSMenuItem) {
        guard let (path, p) = s.representedObject as? (String, PanelController) else { return }
        switchVolume(p, to: path)
    }

    /// Back to where the panel was on that volume; choosing the volume it is already on goes to the top of it.
    func switchVolume(_ p: PanelController, to path: String) {
        let here = Archives.hostFolder(p.currentURL).path
        rememberVolumeFolder(p, here)
        var target = path
        if Volume.containing(here)?.path != path, var last = volumeFolders(p)[path] {
            while !FileManager.default.fileExists(atPath: last), last.count > path.count { last = (last as NSString).deletingLastPathComponent }
            if last.hasPrefix(path) { target = last }
        }
        open(URL(fileURLWithPath: target, isDirectory: true), in: p)
    }

    private func volumeFolders(_ p: PanelController) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: "volumeFolders.\(p.side)") as? [String: String] ?? [:]
    }
    func rememberVolumeFolder(_ p: PanelController, _ path: String) {
        guard let v = Volume.containing(path) else { return }
        var f = volumeFolders(p)
        f[v.path] = path
        UserDefaults.standard.set(f, forKey: "volumeFolders.\(p.side)")
    }

    /// Goes there in a panel that lists files: a preview panel turns back into a list.
    func open(_ url: URL, in p: PanelController) {
        if p.state.mode == .preview { p.setMode(.list) }
        p.navigate(to: url)
        activePanel.focus()
    }
}
