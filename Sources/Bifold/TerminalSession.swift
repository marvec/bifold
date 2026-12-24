import AppKit
import SwiftTerm

/// Writes a ZDOTDIR shim that loads the user's own zsh startup files unchanged, then adds:
///  * an OSC 7 hook so the app always knows the shell's working directory,
///  * a ZLE widget bound to a private key sequence that silently `cd`s to a directory
///    handed over in a file (panel → shell sync without echoing `cd` commands).
enum ZshBootstrap {
    static let syncKey = "\u{1b}[57361;5u"   // private CSI-u sequence, never typed by a human

    static var directory: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bifold/zsh", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func install() -> URL {
        let d = directory
        let orig = #"${BIFOLD_ORIG_ZDOTDIR:-$HOME}"#
        let files: [String: String] = [
            ".zshenv": """
            # Bifold shim — loads your own ~/.zshenv
            BIFOLD_SHIM_ZDOTDIR="$ZDOTDIR"
            ZDOTDIR="\(orig)"
            [[ -f "$ZDOTDIR/.zshenv" ]] && source "$ZDOTDIR/.zshenv"
            ZDOTDIR="$BIFOLD_SHIM_ZDOTDIR"
            """,
            ".zprofile": """
            ZDOTDIR="\(orig)"
            [[ -f "$ZDOTDIR/.zprofile" ]] && source "$ZDOTDIR/.zprofile"
            ZDOTDIR="$BIFOLD_SHIM_ZDOTDIR"
            """,
            ".zshrc": """
            # Your real zshrc runs with ZDOTDIR restored, so compinit, plugins and prompt behave as usual.
            ZDOTDIR="\(orig)"
            [[ -f "$ZDOTDIR/.zshrc" ]] && source "$ZDOTDIR/.zshrc"
            unset BIFOLD_SHIM_ZDOTDIR

            __bifold_osc7() {
              emulate -L zsh
              local LC_ALL=C p=$PWD out= c i
              for (( i = 1; i <= ${#p}; i++ )); do
                c=${p[i]}
                if [[ $c == [a-zA-Z0-9/._~-] ]]; then out+=$c; else out+=$(printf '%%%02X' "'$c"); fi
              done
              printf '\\e]7;file://%s%s\\a' "${HOST}" "$out"
            }
            autoload -Uz add-zsh-hook
            add-zsh-hook precmd __bifold_osc7
            add-zsh-hook chpwd __bifold_osc7

            __bifold_cd() {
              local d
              [[ -r "$BIFOLD_CD_FILE" ]] && d="$(<$BIFOLD_CD_FILE)"
              if [[ -n "$d" && -d "$d" && "$d" != "$PWD" ]]; then
                builtin cd -- "$d"
                local f; for f in $precmd_functions; do [[ $f == __bifold_osc7 ]] || "$f" &>/dev/null; done
                (( $+functions[precmd] )) && precmd &>/dev/null
              fi
              zle reset-prompt
            }
            zle -N __bifold_cd

            # Tell the app whether the command line has text, so panel keys (arrows, Tab, +, -) know where to go.
            # Sent as an OSC 7 with a marker the app recognises; it is not a directory.
            __bifold_cmdline() { printf '\\e]7;bifold-cmdline:%d\\a' $(( ${#BUFFER} > 0 )) }
            __bifold_cmdline_done() { printf '\\e]7;bifold-cmdline:0\\a' }
            autoload -Uz add-zle-hook-widget
            add-zle-hook-widget line-pre-redraw __bifold_cmdline
            add-zle-hook-widget line-finish __bifold_cmdline_done
            for __m in emacs viins vicmd; do bindkey -M $__m '\\e[57361;5u' __bifold_cd 2>/dev/null; done
            unset __m
            """,
        ]
        for (name, body) in files {
            let u = d.appendingPathComponent(name)
            if (try? String(contentsOf: u, encoding: .utf8)) != body { try? body.write(to: u, atomically: true, encoding: .utf8) }
        }
        return d
    }
}

protocol TerminalSessionDelegate: AnyObject {
    func sessionDirectoryChanged(_ s: TerminalSession)
    func sessionTitleChanged(_ s: TerminalSession)
    func sessionTerminated(_ s: TerminalSession)
    func sessionFocused(_ s: TerminalSession)
}

final class TerminalSession: NSView, LocalProcessTerminalViewDelegate {
    let term: LocalProcessTerminalView
    weak var sessionDelegate: TerminalSessionDelegate?
    private(set) var cwd: String
    private(set) var title: String = "zsh"
    /// Set once the shell has printed its first prompt (first OSC 7), i.e. our widget is bound.
    private(set) var ready = false
    /// Whether the shell's command line has text (reported by zle on every redraw; set locally right after typing).
    var hasInput = false
    let cdFile: URL
    private static var counter = 0

    init(directory: String) {
        cwd = directory
        Self.counter += 1
        cdFile = FileManager.default.temporaryDirectory.appendingPathComponent("bifold-cd-\(getpid())-\(Self.counter)")
        term = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        term.translatesAutoresizingMaskIntoConstraints = false
        addSubview(term)
        NSLayoutConstraint.activate([
            term.topAnchor.constraint(equalTo: topAnchor), term.bottomAnchor.constraint(equalTo: bottomAnchor),
            term.leadingAnchor.constraint(equalTo: leadingAnchor), term.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        term.processDelegate = self
        applyTheme()
        NotificationCenter.default.addObserver(self, selector: #selector(applyTheme), name: .themeChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { try? FileManager.default.removeItem(at: cdFile) }

    private var wantStart = false, started = false

    /// Starts the shell once the view has its real size, so zsh draws its first prompt at the right width.
    func start() { wantStart = true; startIfReady() }

    override func layout() {
        super.layout()
        startIfReady()
    }

    private func startIfReady() {
        guard wantStart, !started, window != nil, bounds.width > 100, bounds.height > 40 else { return }
        started = true
        DispatchQueue.main.async { self.launch() }   // let the terminal view adopt the new size first
    }

    private func launch() {
        let shim = ZshBootstrap.install()
        var env = ProcessInfo.processInfo.environment
        for k in ["MC_SID", "MC_TMPDIR", "TERM_SESSION_ID", "ITERM_SESSION_ID", "ITERM_PROFILE", "__CFBundleIdentifier", "XPC_SERVICE_NAME", "OLDPWD"] { env.removeValue(forKey: k) }
        if let z = env["ZDOTDIR"] { env["BIFOLD_ORIG_ZDOTDIR"] = z }
        env["ZDOTDIR"] = shim.path
        env["BIFOLD_CD_FILE"] = cdFile.path
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Bifold"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["HOME"] = env["HOME"] ?? NSHomeDirectory()
        env["USER"] = env["USER"] ?? NSUserName()
        env["SHELL"] = "/bin/zsh"
        let shell = Self.userShell()
        let execName = "-" + (shell as NSString).lastPathComponent  // login shell
        term.startProcess(executable: shell, args: ["-i"], environment: env.map { "\($0.key)=\($0.value)" }, execName: execName, currentDirectory: cwd)
    }

    static func userShell() -> String {
        if let pw = getpwuid(getuid()), let s = pw.pointee.pw_shell { let str = String(cString: s); if str.hasSuffix("zsh") { return str } }
        return "/bin/zsh"
    }

    /// True when the shell itself (not a child program like vim or less) owns the terminal.
    var isAtPrompt: Bool {
        guard let p = term.process, p.running else { return false }
        let fg = tcgetpgrp(p.childfd)
        return fg == p.shellPid || fg <= 0
    }

    /// Name of the program in the foreground, if it isn't the shell.
    var foregroundProgram: String? {
        guard let p = term.process, p.running else { return nil }
        let fg = tcgetpgrp(p.childfd)
        guard fg > 0, fg != p.shellPid else { return nil }
        var buf = [CChar](repeating: 0, count: 1024)
        if proc_name(fg, &buf, UInt32(buf.count)) > 0 { return String(cString: buf) }
        return "busy"
    }

    /// Silently change the shell's directory (only when it sits at a prompt).
    @discardableResult
    func syncDirectory(_ path: String) -> Bool {
        guard ready, path != cwd, isAtPrompt else { return false }
        do { try path.write(to: cdFile, atomically: true, encoding: .utf8) } catch { return false }
        term.send(txt: ZshBootstrap.syncKey)
        return true
    }

    func type(_ text: String) { term.send(txt: text) }
    func terminate() { term.process?.terminate() }
    var isFocused: Bool { window?.firstResponder === term }
    func focus() { window?.makeFirstResponder(term) }

    @objc func applyTheme() {
        let p = ThemeManager.shared.palette
        term.font = p.terminalFont
        term.nativeBackgroundColor = p.termBackground
        term.nativeForegroundColor = p.termForeground
        term.caretColor = p.termCursor
        term.selectedTextBackgroundColor = p.termSelection
        term.installColors(p.ansi.map { $0.termColor })
        term.needsDisplay = true
    }

    // MARK: LocalProcessTerminalViewDelegate
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        self.title = title
        sessionDelegate?.sessionTitleChanged(self)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let d = directory else { return }
        if d.hasPrefix("bifold-cmdline:") { hasInput = d.hasSuffix("1"); return }
        var path = d
        if let u = URL(string: d), u.isFileURL { path = u.path }
        else if d.hasPrefix("file://") {
            let rest = d.dropFirst(7)
            path = String(rest[(rest.firstIndex(of: "/") ?? rest.startIndex)...]).removingPercentEncoding ?? String(rest)
        }
        ready = true
        guard !path.isEmpty, path != cwd else { return }
        cwd = path
        sessionDelegate?.sessionDirectoryChanged(self)
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        sessionDelegate?.sessionTerminated(self)
    }
}
