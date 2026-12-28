import AppKit
import UniformTypeIdentifiers

/// "Open with": the apps that can open the marked files, or the file under the cursor.
extension MainWindowController {
    /// Folders open in the panels, so only files (and packages, which are files to the user) count.
    static func canOpenWith(_ items: [FileItem]) -> Bool { !items.isEmpty && items.allSatisfy { !$0.isParent && (!$0.isDirectory || $0.isPackage) } }

    func fillOpenWith(_ menu: NSMenu) {
        menu.removeAllItems()
        let items = activePanel.targets
        guard Self.canOpenWith(items) else {
            menu.addItem(NSMenuItem(title: "No file selected", action: nil, keyEquivalent: ""))
            return
        }
        let (standard, others) = Self.apps(for: items.map { $0.url })
        let names = ((standard.map { [$0] } ?? []) + others).map(Self.appName)
        func add(_ app: URL, _ suffix: String = "") {
            var name = Self.appName(app)
            if names.filter({ $0 == name }).count > 1, let v = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String { name += " (\(v))" }
            let mi = NSMenuItem(title: name + suffix, action: #selector(openWithApp(_:)), keyEquivalent: "")
            mi.target = self; mi.representedObject = app; mi.toolTip = app.path
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            mi.image = icon
            menu.addItem(mi)
        }
        if let s = standard { add(s, " (default)"); menu.addItem(.separator()) }
        others.forEach { add($0) }
        if !others.isEmpty { menu.addItem(.separator()) }
        let other = NSMenuItem(title: "Other…", action: #selector(openWithOther(_:)), keyEquivalent: "")
        other.target = self
        menu.addItem(other)
    }

    /// The apps able to open all of the files: the default one, if it is the same for all, and the rest by name.
    private static func apps(for files: [URL]) -> (URL?, [URL]) {
        // one file of each type is enough to ask about
        var types: [String: URL] = [:]
        for f in files { types[(try? f.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.identifier ?? f.pathExtension] = f }
        let ws = NSWorkspace.shared
        func id(_ app: URL) -> String { Bundle(url: app)?.bundleIdentifier ?? app.path }
        var common: [URL]?, standards = Set<String>(), standard: URL?
        for f in types.values {
            var seen = Set<String>()
            let apps = ws.urlsForApplications(toOpen: f).filter { seen.insert(id($0)).inserted }       // one copy of each app
            common = common.map { $0.filter { seen.contains(id($0)) } } ?? apps
            standard = ws.urlForApplication(toOpen: f)
            standards.insert(standard.map(id) ?? "")
        }
        if standards.count != 1 { standard = nil }
        let rest = (common ?? []).filter { a in standard.map { id($0) != id(a) } ?? true }
        return (standard, rest.sorted { appName($0).localizedStandardCompare(appName($1)) == .orderedAscending })
    }

    private static func appName(_ app: URL) -> String {
        let n = FileManager.default.displayName(atPath: app.path)
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }

    @objc private func openWithApp(_ mi: NSMenuItem) {
        if let app = mi.representedObject as? URL { open(activePanel.targets.map { $0.url }, with: app) }
    }

    @objc private func openWithOther(_ sender: Any?) {
        guard let window else { return }
        let files = activePanel.targets.map { $0.url }          // now: the choice may take a while
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.message = files.count == 1 ? "Choose an app to open “\(files[0].lastPathComponent)”" : "Choose an app to open \(files.count) files"
        p.prompt = "Open"
        p.beginSheetModal(for: window) { [weak self] r in
            if r == .OK, let app = p.url { self?.open(files, with: app) }
        }
    }

    private func open(_ files: [URL], with app: URL) {
        let c = NSWorkspace.OpenConfiguration()
        c.activates = !Automation.enabled
        NSWorkspace.shared.open(files, withApplicationAt: app, configuration: c) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async { Dialogs.error(error.localizedDescription, title: "Can't open with \(Self.appName(app))", window: self?.window) }
        }
    }
}
