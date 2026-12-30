import AppKit
import NetFS
import Network
import SystemConfiguration

/// The file servers that announce themselves on the local network, as in Finder's Network folder.
/// Looking for them makes macOS ask for the local network permission, so it starts with the first list of volumes.
final class FileServers {
    static let shared = FileServers()

    private(set) var names: [String] = []
    /// The user hasn't allowed Bifold to look at the local network.
    private(set) var denied = false
    /// Called on the main thread, also while a menu is open.
    var onChange: (() -> Void)?
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: "local."), using: .tcp)
        browser = b
        b.stateUpdateHandler = { [weak self] state in
            var denied = false, failed = false
            switch state {
            case .waiting(.dns(let e)): denied = e == DNSServiceErrorType(kDNSServiceErr_PolicyDenied)
            case .failed: failed = true
            default: break
            }
            self?.update { s in
                s.denied = denied
                if failed { s.browser?.cancel(); s.browser = nil; s.names = [] }      // the next list of volumes tries again
            }
        }
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let own = SCDynamicStoreCopyComputerName(nil, nil) as String?
            let names = Set(results.compactMap { r -> String? in
                if case .service(let name, _, _, _) = r.endpoint, name != own { return name }
                return nil
            })
            self?.update { $0.names = names.sorted { nameCompare($0, $1) == .orderedAscending } }
        }
        b.start(queue: DispatchQueue(label: "file servers"))
    }

    /// The main queue may stand still while a menu is open, the run loop doesn't.
    private func update(_ change: @escaping (FileServers) -> Void) {
        RunLoop.main.perform(inModes: [.common]) { change(self); self.onChange?() }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// For automated tests, which can't answer the question about the local network.
    func pretend(_ found: [String], denied d: Bool) { update { $0.names = found; $0.denied = d } }

    /// The name of the service instead of a host name: macOS finds the address, as when Finder connects.
    static func url(_ name: String) -> URL? {
        let ok = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return name.addingPercentEncoding(withAllowedCharacters: ok).flatMap { URL(string: "smb://\($0)._smb._tcp.local/") }
    }

    /// What the user typed: "nas", "nas/photos" and "\\nas\photos" are Windows shares, other kinds need their "nfs://".
    static func url(typed: String) -> URL? {
        var s = typed.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\", with: "/")
        if !s.contains("://") { s = "smb://" + s.drop { $0 == "/" } }
        guard let u = URL(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              ["smb", "cifs", "afp", "nfs", "http", "https", "ftp"].contains(u.scheme?.lowercased() ?? ""), !(u.host ?? "").isEmpty else { return nil }
        return u
    }

    /// Mounts what is at the address. macOS itself asks for the password and which of the server's folders to connect.
    static func connect(_ url: URL, _ done: @escaping (_ paths: [String], _ error: String?) -> Void) {
        var request: AsyncRequestID?
        let options = NSMutableDictionary(), mountOptions = NSMutableDictionary()
        let report: NetFSMountURLBlock = { status, _, points in
            var paths = points as? [String] ?? []
            if paths.isEmpty, status == EEXIST, let v = mounted(url, in: Volume.mounted()) { paths = [v.path] }
            done(paths, paths.isEmpty ? message(status) : nil)
        }
        let status = NetFSMountURLAsync(url as CFURL, nil, nil, nil, options, mountOptions, &request, .main, report)
        if status != 0 { done([], message(status)) }
    }

    /// The volume that an address is already connected as. The same server can go by several names,
    /// so a share of the same name will do if none is from a server called exactly that.
    static func mounted(_ url: URL, in list: [Volume]) -> Volume? {
        func parts(_ s: String) -> (host: String, share: String) {          // "//user@server/share" or "server:/share"
            let t = (s.removingPercentEncoding ?? s).lowercased().replacingOccurrences(of: ":/", with: "/")
            let v = t.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            return (v.first.map { String($0.split(separator: "@").last ?? "") } ?? "", v.dropFirst().joined(separator: "/"))
        }
        let wanted = parts((url.host ?? "") + url.path)
        let same = list.filter { $0.kind == .network && parts($0.source).share == wanted.share }
        return same.first { parts($0.source).host == wanted.host } ?? same.first
    }

    /// nil when the user cancelled
    private static func message(_ status: Int32) -> String? {
        switch status {
        case 0, ECANCELED, Int32(userCanceledErr): return nil
        case -5998, -6003: return "The server has no folders you can connect to."
        case EEXIST: return "It is already connected."
        case ENOENT: return "The server has no such folder."
        case EAUTH, EACCES, EPERM: return "The server refused the name or password."
        case EHOSTUNREACH, EHOSTDOWN, ETIMEDOUT, ECONNREFUSED, ENETUNREACH: return "The server doesn't answer."
        case let e where e > 0: return String(cString: strerror(e))
        default: return NSError(domain: NSOSStatusErrorDomain, code: Int(status)).localizedDescription
        }
    }
}

/// The part of the list of volumes under the mounted ones: servers to connect to.
extension MainWindowController {
    private static let networkTag = 7001

    /// Adds the servers to a list of volumes, or brings them up to date while the list is open.
    func fillServers(_ m: NSMenu, for p: PanelController, letters: Bool) {
        for i in m.items where i.tag == Self.networkTag { m.removeItem(i) }
        let servers = FileServers.shared, connect = "Connect to Server…"
        // the servers come last: the letters of the others don't change when one appears
        let keys = letters ? Array(menuLetters(m.items.map { $0.title } + [connect] + servers.names).dropFirst(m.items.count)) : []
        func add(_ title: String, _ action: Selector?, key: Int?, symbol: String?, _ object: Any? = nil, note: String = "") {
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: key.flatMap { keys.indices.contains($0) ? keys[$0] : nil } ?? "")
            mi.keyEquivalentModifierMask = []
            mi.target = self; mi.tag = Self.networkTag; mi.representedObject = object
            mi.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            if !note.isEmpty { mi.attributedTitle = volumeTitle(title, note) }
            m.addItem(mi)
        }
        let line = NSMenuItem.separator(); line.tag = Self.networkTag
        m.addItem(line)
        for (i, s) in servers.names.enumerated() {
            add(s, #selector(pickServer(_:)), key: i + 1, symbol: "server.rack", (s, p) as (String, PanelController), note: "file server")
        }
        if servers.denied { add("Allow Bifold to Find Servers…", #selector(openLocalNetworkSettings(_:)), key: nil, symbol: "lock") }
        add(connect, #selector(connectToServer(_:)), key: 0, symbol: "externaldrive.badge.plus", p)
    }

    /// The name and a note in small print
    func volumeTitle(_ name: String, _ note: String) -> NSAttributedString {
        let t = NSMutableAttributedString(string: name, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        t.append(NSAttributedString(string: "   " + note, attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        return t
    }

    @objc private func pickServer(_ s: NSMenuItem) {
        guard let (name, p) = s.representedObject as? (String, PanelController), let url = FileServers.url(name) else { return }
        connect(url, name: name, in: p)
    }

    @objc private func openLocalNetworkSettings(_ s: Any?) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
    }

    @objc private func connectToServer(_ s: NSMenuItem) {
        guard let p = s.representedObject as? PanelController else { return }
        let d = Dialog("Connect to server", width: 600)
        let f = d.field("&Address:", "", history: "server")
        d.text("nas, nas/photos, smb://…, nfs://…, https://… (WebDAV) · ⌥↑ ⌥↓ history", muted: true)
        d.onCancel = { d.close() }
        d.buttons([("C&onnect", { [weak self] in
            guard let url = FileServers.url(typed: f.stringValue) else { d.showError("“\(f.stringValue)” isn't an address of a server"); return }
            if url.password == nil { f.remember() }
            d.close { self?.connect(url, name: url.host ?? f.stringValue, in: p) }
        }), ("&Cancel", { d.onCancel?() })])
        d.present(on: window)
    }

    private func connect(_ url: URL, name: String, in p: PanelController) {
        let from = p.currentURL
        FileServers.connect(url) { [weak self] paths, error in
            guard let self else { return }
            if let error { Dialogs.error(error, title: "Can't connect to \(name)", window: self.window); return }
            // the panel goes there unless it was sent elsewhere in the meantime
            if let path = paths.first, p.currentURL == from { self.switchVolume(p, to: path) }
        }
    }
}
