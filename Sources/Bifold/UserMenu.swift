import AppKit
import Quartz

/// F2 user menu, in Midnight Commander's menu file format:
///   <hotkey> <title>          — entry (starts in column 0)
///   <tab>command              — command lines (indented)
///   # comment, + / = condition lines (ignored)
/// Macros: %f file, %d dir, %s marked-or-current, %t marked, %p name, %b basename, %x extension,
/// upper case (%F %D %S %T) for the other panel, %% for a literal percent.
/// Read from ~/.config/mc/menu if present, else ~/Library/Application Support/Bifold/menu.
enum UserMenu {
    final class Entry: NSObject {
        let hotkey: Character?
        let title: String
        var command: String
        init(hotkey: Character?, title: String, command: String) { self.hotkey = hotkey; self.title = title; self.command = command }
    }

    static var bifoldFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Bifold/menu")
    }
    static var mcFile: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/mc/menu") }

    static func ensureFile() -> URL {
        if FileManager.default.fileExists(atPath: mcFile.path) { return mcFile }
        if !FileManager.default.fileExists(atPath: bifoldFile.path) {
            try? FileManager.default.createDirectory(at: bifoldFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? defaultMenu.write(to: bifoldFile, atomically: true, encoding: .utf8)
        }
        return bifoldFile
    }

    static func load() -> [Entry] {
        let u = ensureFile()
        guard let text = try? String(contentsOf: u, encoding: .utf8) else { return [] }
        var out: [Entry] = []
        for line in text.components(separatedBy: .newlines) {
            if line.isEmpty { continue }
            let first = line.first!
            if first == " " || first == "\t" {
                guard let e = out.last else { continue }
                let cmd = line.trimmingCharacters(in: .whitespaces)
                e.command += (e.command.isEmpty ? "" : "\n") + cmd
            } else if first == "#" || first == "+" || first == "=" || line.hasPrefix("shell_patterns") {
                continue
            } else {
                let rest = line.dropFirst().trimmingCharacters(in: .whitespaces)
                out.append(Entry(hotkey: first, title: "\(first)   \(rest)", command: ""))
            }
        }
        return out.filter { !$0.command.isEmpty }
    }

    static func expand(_ cmd: String, active: PanelController, other: PanelController) -> String {
        func vals(_ p: PanelController, _ c: Character) -> String {
            let cur = p.cursorItem
            switch c {
            case "f", "p": return shellQuote(cur?.name ?? "")
            case "d": return shellQuote(p.currentURL.path)
            case "x": return shellQuote(cur?.url.pathExtension ?? "")
            case "b": return shellQuote(cur?.url.deletingPathExtension().lastPathComponent ?? "")
            case "s": return p.targets.map { shellQuote($0.name) }.joined(separator: " ")
            case "t": return p.marked.isEmpty ? "" : p.targets.map { shellQuote($0.name) }.joined(separator: " ")
            default: return ""
            }
        }
        var out = ""
        var it = cmd.makeIterator()
        while let ch = it.next() {
            guard ch == "%" else { out.append(ch); continue }
            guard let m = it.next() else { break }
            if m == "%" { out.append("%"); continue }
            let lower = Character(m.lowercased())
            if "fpdxbst".contains(lower) {
                out += vals(m.isUppercase ? other : active, lower)
            } else { out.append("%"); out.append(m) }
        }
        // multi-line commands run as one shell snippet
        let lines = out.components(separatedBy: "\n").filter { !$0.isEmpty }
        return lines.count > 1 ? lines.joined(separator: "; ") : (lines.first ?? "")
    }

    static let defaultMenu = """
    # Bifold user menu (Midnight Commander format). Edit with F2 → Edit user menu…
    # Macros: %f file  %d dir  %s selected  %t tagged  %b basename  %x ext  (uppercase = other panel)

    c   Compress selection to tar.gz
    \ttar -czvf %b.tar.gz %s

    z   Zip selection
    \tzip -r %b.zip %s

    x   Extract archive here
    \tcase %f in *.tar.gz|*.tgz) tar -xzvf %f;; *.tar.bz2) tar -xjvf %f;; *.tar.xz) tar -xJvf %f;; *.zip) unzip %f;; *) echo "unknown archive";; esac

    d   Diff file with the same name in the other panel
    \tdiff -u %f %D/%f | less -R

    g   git status
    \tgit status

    l   git log (graph)
    \tgit log --oneline --graph --decorate -30

    o   Open with default app
    \topen %s

    r   Reveal in Finder
    \topen -R %f

    s   Disk usage of selection
    \tdu -sh %s

    i   Image info (sips)
    \tsips -g pixelWidth -g pixelHeight %f
    """
}

/// F3 viewer: macOS Quick Look panel over the marked files (or the one under the cursor).
final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookCoordinator()
    private var urls: [URL] = []

    func show(urls: [URL], current: URL) {
        self.urls = urls.isEmpty ? [current] : urls
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = self.urls.firstIndex(of: current) ?? 0
        if panel.isVisible { panel.reloadData() } else { panel.makeKeyAndOrderFront(nil) }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { urls[index] as NSURL }
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown, event.keyCode == 99 || event.keyCode == 53 || event.keyCode == 109 {  // F3 / Esc / F10 close
            panel.orderOut(nil); return true
        }
        return false
    }
}
