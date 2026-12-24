import AppKit
import SwiftTerm

/// A skin describes every colour the app paints with: panels, chrome and the terminal palette.
/// Skins are built in, generated from iTerm2 colour profiles, or loaded from JSON files in
/// ~/Library/Application Support/Bifold/Skins.
struct Skin: Codable, Equatable {
    var name: String
    var isDark: Bool

    // Panels
    var panelBackground: String
    var panelText: String
    var directoryText: String
    var executableText: String
    var symlinkText: String
    var hiddenText: String
    var markedText: String
    var cursorBackground: String
    var cursorText: String
    var inactiveCursorBackground: String
    var headerBackground: String
    var headerText: String
    var border: String
    var accent: String

    // Window chrome (tabs, status lines)
    var chromeBackground: String
    var chromeText: String
    var chromeMuted: String

    // Terminal
    var termBackground: String
    var termForeground: String
    var termCursor: String
    var termSelection: String
    var termBarBackground: String
    var termBarText: String
    var ansi: [String]          // 16 colours

    var panelFont: String?      // font name, nil = monospaced system
    var panelFontSize: CGFloat?
}

extension NSColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let hasAlpha = s.count == 8
        let r, g, b, a: CGFloat
        if hasAlpha {
            r = CGFloat((v >> 24) & 0xff) / 255; g = CGFloat((v >> 16) & 0xff) / 255
            b = CGFloat((v >> 8) & 0xff) / 255; a = CGFloat(v & 0xff) / 255
        } else {
            r = CGFloat((v >> 16) & 0xff) / 255; g = CGFloat((v >> 8) & 0xff) / 255
            b = CGFloat(v & 0xff) / 255; a = 1
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02x%02x%02x", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }

    var luminance: CGFloat {
        let c = usingColorSpace(.sRGB) ?? self
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
    }

    func mixed(with other: NSColor, _ t: CGFloat) -> NSColor {
        let a = usingColorSpace(.sRGB) ?? self, b = other.usingColorSpace(.sRGB) ?? other
        return NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                       green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                       blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t, alpha: 1)
    }

    var termColor: SwiftTerm.Color {
        let c = usingColorSpace(.sRGB) ?? self
        return SwiftTerm.Color(red: UInt16(max(0, min(1, c.redComponent)) * 65535),
                               green: UInt16(max(0, min(1, c.greenComponent)) * 65535),
                               blue: UInt16(max(0, min(1, c.blueComponent)) * 65535))
    }
}

/// Resolved colours, ready to paint with.
final class Palette {
    let skin: Skin
    let panelBackground, panelText, directoryText, executableText, symlinkText, hiddenText, markedText: NSColor
    let cursorBackground, cursorText, inactiveCursorBackground, headerBackground, headerText, border, accent: NSColor
    let chromeBackground, chromeText, chromeMuted: NSColor
    let termBackground, termForeground, termCursor, termSelection, termBarBackground, termBarText: NSColor
    let ansi: [NSColor]
    let panelFont: NSFont
    let panelBoldFont: NSFont
    let terminalFont: NSFont

    init(_ s: Skin, terminalFont: NSFont) {
        skin = s
        panelBackground = NSColor(hex: s.panelBackground); panelText = NSColor(hex: s.panelText)
        directoryText = NSColor(hex: s.directoryText); executableText = NSColor(hex: s.executableText)
        symlinkText = NSColor(hex: s.symlinkText); hiddenText = NSColor(hex: s.hiddenText)
        markedText = NSColor(hex: s.markedText); cursorBackground = NSColor(hex: s.cursorBackground)
        cursorText = NSColor(hex: s.cursorText); inactiveCursorBackground = NSColor(hex: s.inactiveCursorBackground)
        headerBackground = NSColor(hex: s.headerBackground); headerText = NSColor(hex: s.headerText)
        border = NSColor(hex: s.border); accent = NSColor(hex: s.accent)
        chromeBackground = NSColor(hex: s.chromeBackground); chromeText = NSColor(hex: s.chromeText)
        chromeMuted = NSColor(hex: s.chromeMuted)
        termBackground = NSColor(hex: s.termBackground); termForeground = NSColor(hex: s.termForeground)
        termCursor = NSColor(hex: s.termCursor); termSelection = NSColor(hex: s.termSelection)
        termBarBackground = NSColor(hex: s.termBarBackground); termBarText = NSColor(hex: s.termBarText)
        var a = s.ansi.map { NSColor(hex: $0) }
        while a.count < 16 { a.append(.gray) }
        ansi = Array(a.prefix(16))
        let size = s.panelFontSize ?? 13
        let f = s.panelFont.flatMap { NSFont(name: $0, size: size) } ?? Fonts.preferredMono(size: size)
        panelFont = f
        panelBoldFont = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask)
        self.terminalFont = terminalFont
    }
}

enum Fonts {
    static let candidates = ["JetBrainsMonoNFM-Regular", "JetBrainsMonoNF-Regular", "JetBrainsMono Nerd Font Mono",
                             "JetBrainsMono-Regular", "SFMono-Regular", "Menlo-Regular"]
    static func preferredMono(size: CGFloat) -> NSFont {
        for n in candidates { if let f = NSFont(name: n, size: size) { return f } }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

enum BuiltinSkins {
    // Classic mc / Dos Navigator blue.
    static let midnight = Skin(
        name: "Midnight (classic)", isDark: true,
        panelBackground: "#0b2a7a", panelText: "#cfd8ff", directoryText: "#ffffff", executableText: "#7dff8a",
        symlinkText: "#9fe8ff", hiddenText: "#7f8fc6", markedText: "#ffe066", cursorBackground: "#2fb8c6",
        cursorText: "#001428", inactiveCursorBackground: "#284b9e", headerBackground: "#0b2a7a", headerText: "#ffe066",
        border: "#7f9be6", accent: "#2fb8c6",
        chromeBackground: "#081f5c", chromeText: "#e6ebff", chromeMuted: "#8b9ad0",
        termBackground: "#000000", termForeground: "#d0d0d0", termCursor: "#d0d0d0", termSelection: "#264f78",
        termBarBackground: "#0d0d0f", termBarText: "#9aa0b0",
        ansi: ["#000000", "#c23621", "#25bc24", "#adad27", "#492ee1", "#d338d3", "#33bbc8", "#cbcccd",
               "#818383", "#fc391f", "#31e722", "#eaec23", "#5833ff", "#f935f8", "#14f0f0", "#e9ebeb"],
        panelFont: nil, panelFontSize: nil)

    static let navigator = Skin(
        name: "Navigator (cyan)", isDark: true,
        panelBackground: "#00807f", panelText: "#e8fffd", directoryText: "#ffffff", executableText: "#b6ff7a",
        symlinkText: "#c6f6ff", hiddenText: "#7ac0bf", markedText: "#ffff55", cursorBackground: "#000000",
        cursorText: "#55ffff", inactiveCursorBackground: "#1f5f5e", headerBackground: "#00807f", headerText: "#ffff55",
        border: "#9ee6e4", accent: "#ffff55",
        chromeBackground: "#004f4e", chromeText: "#e8fffd", chromeMuted: "#86c6c4",
        termBackground: "#000000", termForeground: "#c0c0c0", termCursor: "#c0c0c0", termSelection: "#00807f",
        termBarBackground: "#0b0b0b", termBarText: "#8fb5b4",
        ansi: ["#000000", "#aa0000", "#00aa00", "#aa5500", "#0000aa", "#aa00aa", "#00aaaa", "#aaaaaa",
               "#555555", "#ff5555", "#55ff55", "#ffff55", "#5555ff", "#ff55ff", "#55ffff", "#ffffff"],
        panelFont: nil, panelFontSize: nil)

    // Warm greys + orange accent, dark terminal.
    static let graphite = Skin(
        name: "Graphite (dark)", isDark: true,
        panelBackground: "#232325", panelText: "#ecebe8", directoryText: "#f0b37e", executableText: "#8bd48f",
        symlinkText: "#8ab4f8", hiddenText: "#7d7a73", markedText: "#ffcc66", cursorBackground: "#e07a45",
        cursorText: "#ffffff", inactiveCursorBackground: "#3a3a3d", headerBackground: "#2c2c2f", headerText: "#9a968d",
        border: "#38383b", accent: "#e07a45",
        chromeBackground: "#1c1c1e", chromeText: "#ecebe8", chromeMuted: "#9a968d",
        termBackground: "#16171a", termForeground: "#d9d6cf", termCursor: "#f0b37e", termSelection: "#3a3d45",
        termBarBackground: "#16171a", termBarText: "#7d7a73",
        ansi: ["#16171a", "#ff8a80", "#8bd48f", "#ffcc66", "#8ab4f8", "#d7a6f0", "#7fd4d0", "#d9d6cf",
               "#5a5c63", "#ffaaa2", "#a8e6ab", "#ffdc8c", "#a9c8fb", "#e4c0f5", "#a3e4e1", "#ffffff"],
        panelFont: nil, panelFontSize: nil)

    static let paper = Skin(
        name: "Paper (light)", isDark: false,
        panelBackground: "#fffdf8", panelText: "#23201b", directoryText: "#9a4a1f", executableText: "#2e7d32",
        symlinkText: "#2a5db0", hiddenText: "#a39c8e", markedText: "#b3261e", cursorBackground: "#b5562b",
        cursorText: "#ffffff", inactiveCursorBackground: "#e9e3d6", headerBackground: "#f6f4ef", headerText: "#7a7366",
        border: "#e3ddd0", accent: "#b5562b",
        chromeBackground: "#f6f4ef", chromeText: "#23201b", chromeMuted: "#7a7366",
        termBackground: "#16171a", termForeground: "#d9d6cf", termCursor: "#f0b37e", termSelection: "#3a3d45",
        termBarBackground: "#16171a", termBarText: "#7d7a73",
        ansi: ["#16171a", "#ff8a80", "#8bd48f", "#ffcc66", "#8ab4f8", "#d7a6f0", "#7fd4d0", "#d9d6cf",
               "#5a5c63", "#ffaaa2", "#a8e6ab", "#ffdc8c", "#a9c8fb", "#e4c0f5", "#a3e4e1", "#ffffff"],
        panelFont: nil, panelFontSize: nil)

    static let all = [midnight, navigator, graphite, paper]
}

/// Build a full skin out of a terminal colour scheme (16 ANSI + fg/bg/cursor/selection).
/// Panels take the terminal background; directories/executables/marks use ANSI accents.
func skinFromTerminalColors(name: String, colors: TerminalColors) -> Skin {
    let bg = colors.background, fg = colors.foreground
    let dark = bg.luminance < 0.5
    let a = colors.ansi
    let chrome = dark ? bg.mixed(with: .black, 0.25) : bg.mixed(with: .black, 0.04)
    let header = dark ? bg.mixed(with: .white, 0.06) : bg.mixed(with: .black, 0.05)
    let accent = colors.cursor.luminance > 0.05 && abs(colors.cursor.luminance - bg.luminance) > 0.2 ? colors.cursor : a[4]
    let cursorText = accent.luminance > 0.55 ? NSColor.black : NSColor.white
    return Skin(
        name: name, isDark: dark,
        panelBackground: bg.hexString, panelText: fg.hexString,
        directoryText: (dark ? a[12] : a[4]).hexString,
        executableText: (dark ? a[10] : a[2]).hexString,
        symlinkText: (dark ? a[14] : a[6]).hexString,
        hiddenText: fg.mixed(with: bg, 0.5).hexString,
        markedText: (dark ? a[11] : a[1]).hexString,
        cursorBackground: accent.hexString, cursorText: cursorText.hexString,
        inactiveCursorBackground: fg.mixed(with: bg, 0.82).hexString,
        headerBackground: header.hexString, headerText: fg.mixed(with: bg, 0.35).hexString,
        border: fg.mixed(with: bg, 0.8).hexString, accent: accent.hexString,
        chromeBackground: chrome.hexString, chromeText: fg.hexString, chromeMuted: fg.mixed(with: bg, 0.45).hexString,
        termBackground: bg.hexString, termForeground: fg.hexString, termCursor: colors.cursor.hexString,
        termSelection: colors.selection.hexString,
        termBarBackground: chrome.hexString, termBarText: fg.mixed(with: bg, 0.45).hexString,
        ansi: a.map { $0.hexString },
        panelFont: nil, panelFontSize: nil)
}

struct TerminalColors {
    var ansi: [NSColor]
    var foreground: NSColor
    var background: NSColor
    var cursor: NSColor
    var selection: NSColor
}

extension Notification.Name {
    static let themeChanged = Notification.Name("BifoldThemeChanged")
}

/// Holds the active skin. Picks the dark or light skin depending on appearance mode.
final class ThemeManager {
    static let shared = ThemeManager()

    enum Mode: String, CaseIterable { case system, dark, light }

    private(set) var palette: Palette
    private(set) var availableSkins: [Skin] = []
    private var appearanceObserver: NSKeyValueObservation?

    var mode: Mode {
        get { Mode(rawValue: UserDefaults.standard.string(forKey: "themeMode") ?? "system") ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "themeMode"); apply() }
    }
    var darkSkinName: String {
        get { UserDefaults.standard.string(forKey: "darkSkin") ?? defaultSkinName(dark: true) }
        set { UserDefaults.standard.set(newValue, forKey: "darkSkin"); apply() }
    }
    var lightSkinName: String {
        get { UserDefaults.standard.string(forKey: "lightSkin") ?? defaultSkinName(dark: false) }
        set { UserDefaults.standard.set(newValue, forKey: "lightSkin"); apply() }
    }
    /// Optional iTerm profile whose palette overrides the terminal colours of any skin.
    var terminalProfileName: String? {
        get { UserDefaults.standard.string(forKey: "terminalProfile") }
        set { UserDefaults.standard.set(newValue, forKey: "terminalProfile"); apply() }
    }

    var isDark: Bool {
        switch mode {
        case .dark: return true
        case .light: return false
        case .system:
            return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    private init() {
        palette = Palette(BuiltinSkins.graphite, terminalFont: Fonts.preferredMono(size: 13))
        reload()
    }

    private var lastAppliedDark: Bool?

    func startObservingAppearance() {
        // only a real light/dark switch re-applies: apply() itself sets NSApp.appearance, which fires this again
        appearanceObserver = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.lastAppliedDark != self.isDark else { return }
                self.apply()
            }
        }
    }

    static var skinsDirectory: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bifold/Skins", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func reload() {
        var skins = BuiltinSkins.all
        for p in ITermProfiles.shared.profiles {
            let names = ITermProfiles.skinNames(for: p)
            if names.count == 2 {
                skins.append(skinFromTerminalColors(name: names[0], colors: p.colors(dark: true)))
                skins.append(skinFromTerminalColors(name: names[1], colors: p.colors(dark: false)))
            } else {
                skins.append(skinFromTerminalColors(name: names[0], colors: p.colors))
            }
        }
        // User skins: *.json (Skin) and *.itermcolors
        if let files = try? FileManager.default.contentsOfDirectory(at: Self.skinsDirectory, includingPropertiesForKeys: nil) {
            for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if f.pathExtension == "json", let d = try? Data(contentsOf: f), let s = try? JSONDecoder().decode(Skin.self, from: d) {
                    skins.append(s)
                } else if f.pathExtension == "itermcolors", let c = ITermProfiles.loadItermColors(f) {
                    skins.append(skinFromTerminalColors(name: f.deletingPathExtension().lastPathComponent, colors: c))
                }
            }
        }
        availableSkins = skins
        apply()
    }

    /// First-run default: the user's default iTerm profile when it matches the appearance,
    /// otherwise the Graphite / Paper skins.
    func defaultSkinName(dark: Bool) -> String {
        if let p = ITermProfiles.shared.profiles.first(where: { !$0.isPreset }) {
            for n in ITermProfiles.skinNames(for: p) {
                if let s = availableSkins.first(where: { $0.name == n }), s.isDark == dark { return n }
            }
        }
        return dark ? BuiltinSkins.graphite.name : BuiltinSkins.paper.name
    }

    func skin(named n: String) -> Skin? { availableSkins.first { $0.name == n } }

    func apply() {
        let wantDark = isDark
        var skin = skin(named: wantDark ? darkSkinName : lightSkinName)
            ?? availableSkins.first { $0.isDark == wantDark }
            ?? BuiltinSkins.graphite
        if let tp = terminalProfileName, let p = ITermProfiles.shared.profiles.first(where: { $0.name == tp }) {
            let c = p.colors(dark: wantDark)
            skin.termBackground = c.background.hexString; skin.termForeground = c.foreground.hexString
            skin.termCursor = c.cursor.hexString; skin.termSelection = c.selection.hexString
            skin.ansi = c.ansi.map { $0.hexString }
        }
        let termFont = ITermProfiles.shared.defaultFont ?? Fonts.preferredMono(size: 13)
        palette = Palette(skin, terminalFont: termFont)
        let want: NSAppearance? = mode != .system ? NSAppearance(named: wantDark ? .darkAqua : .aqua) : nil
        if NSApp.appearance?.name != want?.name { NSApp.appearance = want }
        lastAppliedDark = wantDark
        NotificationCenter.default.post(name: .themeChanged, object: nil)
    }

    /// Write the active skin as JSON into the skins directory so the user can tweak it.
    func exportCurrentSkin() -> URL? {
        var s = palette.skin
        s.name = s.name + " (custom)"
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(s) else { return nil }
        let safe = s.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "")
        let url = Self.skinsDirectory.appendingPathComponent(safe + ".json")
        try? d.write(to: url)
        return url
    }
}
