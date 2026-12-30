import AppKit

protocol TerminalAreaDelegate: AnyObject {
    func terminalArea(_ t: TerminalArea, switchedTo s: TerminalSession)
    func terminalArea(_ t: TerminalArea, directoryChanged s: TerminalSession)
    func terminalAreaFocused(_ t: TerminalArea)
    func terminalAreaStateChanged(_ t: TerminalArea)
}

/// Tabs + status bar + the terminal sessions (styled like the RRC Runner terminal).
final class TerminalArea: NSView, TerminalSessionDelegate {
    weak var delegate: TerminalAreaDelegate?
    private(set) var sessions: [TerminalSession] = []
    private(set) var selected = 0
    private let tabBar = TabBarView()
    private let statusBar = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let container = NSView()
    private var pollTimer: Timer?

    var current: TerminalSession? { sessions.indices.contains(selected) ? sessions[selected] : nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        tabBar.style = .terminal
        tabBar.onSelect = { [weak self] i in self?.select(i, focus: true) }
        tabBar.onClose = { [weak self] i in self?.close(i) }
        tabBar.onAdd = { [weak self] in self?.addSession(directory: self?.current?.cwd ?? NSHomeDirectory(), focus: true) }
        tabBar.onMenu = { [weak self] i, e in self?.tabMenu(i, e) }

        statusLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        statusLabel.lineBreakMode = .byTruncatingHead
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.alignment = .right
        hintLabel.stringValue = "⌃O panels size · ⌘J focus · ⌘⇧T new terminal"
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        statusBar.wantsLayer = true

        for v in [tabBar, statusBar, container] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        for v in [statusLabel, hintLabel] { v.translatesAutoresizingMaskIntoConstraints = false; statusBar.addSubview(v) }
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: 27),
            statusBar.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            statusBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 22),
            statusLabel.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 10),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: statusLabel.trailingAnchor, constant: 12),
            hintLabel.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -10),
            hintLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            container.topAnchor.constraint(equalTo: statusBar.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            container.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            container.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: .themeChanged, object: nil)
        themeChanged()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in self?.refreshStatus() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    @objc private func themeChanged() {
        let p = ThemeManager.shared.palette
        layer?.backgroundColor = p.termBackground.cgColor
        statusBar.layer?.backgroundColor = p.termBarBackground.cgColor
        statusLabel.textColor = p.termBarText
        hintLabel.textColor = p.termBarText.withAlphaComponent(0.7)
        tabBar.needsDisplay = true
    }

    @discardableResult
    func addSession(directory: String, focus: Bool) -> TerminalSession {
        let s = TerminalSession(directory: directory)
        s.sessionDelegate = self
        s.translatesAutoresizingMaskIntoConstraints = false
        s.isHidden = true
        container.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            s.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            s.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            s.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        sessions.insert(s, at: sessions.isEmpty ? 0 : selected + 1)
        s.start()
        select(sessions.firstIndex(of: s)!, focus: focus)
        delegate?.terminalAreaStateChanged(self)
        return s
    }

    func select(_ i: Int, focus: Bool) {
        guard sessions.indices.contains(i) else { return }
        let changed = i != selected
        selected = i
        for (j, s) in sessions.enumerated() { s.isHidden = j != i }
        updateTabs()
        if focus { sessions[i].focus() }
        if changed || true { delegate?.terminalArea(self, switchedTo: sessions[i]) }
        delegate?.terminalAreaStateChanged(self)
    }

    func next(_ d: Int) { guard sessions.count > 1 else { return }; select((selected + d + sessions.count) % sessions.count, focus: isFocused) }

    func close(_ i: Int? = nil) {
        let i = i ?? selected
        guard sessions.indices.contains(i) else { return }
        let s = sessions[i]
        s.terminate()
        removeSession(s)
    }

    private func removeSession(_ s: TerminalSession) {
        guard let i = sessions.firstIndex(of: s) else { return }
        s.removeFromSuperview()
        sessions.remove(at: i)
        if sessions.isEmpty { addSession(directory: s.cwd, focus: false); return }
        if selected >= sessions.count { selected = sessions.count - 1 } else if i < selected { selected -= 1 }
        select(selected, focus: false)
    }

    private func tabMenu(_ i: Int, _ e: NSEvent) {
        let m = NSMenu()
        let n = NSMenuItem(title: "New Terminal Here", action: #selector(menuNew(_:)), keyEquivalent: ""); n.tag = i; n.target = self
        let c = NSMenuItem(title: "Close Terminal", action: #selector(menuClose(_:)), keyEquivalent: ""); c.tag = i; c.target = self
        m.addItem(n); m.addItem(c)
        NSMenu.popUpContextMenu(m, with: e, for: tabBar)
    }
    @objc private func menuNew(_ s: NSMenuItem) { addSession(directory: sessions[s.tag].cwd, focus: true) }
    @objc private func menuClose(_ s: NSMenuItem) { close(s.tag) }

    func updateTabs() {
        tabBar.tabs = sessions.map { s in
            let dir = s.cwd == NSHomeDirectory() ? "~" : (s.cwd as NSString).lastPathComponent
            let prog = s.foregroundProgram
            return TabBarView.Tab(title: prog.map { "\($0) · \(dir)" } ?? dir, symbol: nil, busy: prog != nil, tooltip: s.cwd)
        }
        tabBar.selectedIndex = selected
        refreshStatus()
    }

    var isFocused: Bool { current?.isFocused ?? false }

    func refreshStatus() {
        guard let s = current else { return }
        tabBar.isActive = isFocused
        let dir = s.cwd.replacingOccurrences(of: NSHomeDirectory(), with: "~", options: .anchored)
        let p = ThemeManager.shared.palette
        if let prog = s.foregroundProgram {
            statusLabel.stringValue = "● \(prog) running · \(dir)"
            statusLabel.textColor = p.ansi[11]
        } else {
            statusLabel.stringValue = "\(dir)"
            statusLabel.textColor = p.termBarText
        }
        // keep tab titles fresh (busy markers)
        let busy = sessions.map { $0.foregroundProgram != nil }
        if busy != tabBar.tabs.map({ $0.busy }) { updateTabs() }
    }

    var directories: [String] { sessions.map { $0.cwd } }

    // MARK: TerminalSessionDelegate
    func sessionDirectoryChanged(_ s: TerminalSession) {
        updateTabs()
        if s === current { delegate?.terminalArea(self, directoryChanged: s) }
        delegate?.terminalAreaStateChanged(self)
    }
    func sessionTitleChanged(_ s: TerminalSession) {}
    func sessionTerminated(_ s: TerminalSession) { DispatchQueue.main.async { self.removeSession(s) } }
    func sessionFocused(_ s: TerminalSession) { tabBar.isActive = true; delegate?.terminalAreaFocused(self) }
}
