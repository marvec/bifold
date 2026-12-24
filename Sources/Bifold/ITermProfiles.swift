import AppKit

/// Reads iTerm2 colour profiles: profiles from iTerm's preferences (incl. separate light/dark
/// colours), Dynamic Profiles, custom colour presets and iTerm's bundled colour presets.
struct ITermProfile {
    var name: String
    var base: TerminalColors
    var dark: TerminalColors?
    var light: TerminalColors?
    var font: NSFont?
    var isPreset = false

    var colors: TerminalColors { base }
    func colors(dark wantDark: Bool) -> TerminalColors {
        (wantDark ? dark : light) ?? base
    }
}

final class ITermProfiles {
    static let shared = ITermProfiles()

    private(set) var profiles: [ITermProfile] = []
    private(set) var defaultFont: NSFont?

    private init() { load() }

    func load() {
        var out: [ITermProfile] = []
        let prefs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.googlecode.iterm2.plist")
        var defaultGuid: String?
        if let d = NSDictionary(contentsOf: prefs) as? [String: Any] {
            defaultGuid = d["Default Bookmark Guid"] as? String
            for b in (d["New Bookmarks"] as? [[String: Any]]) ?? [] {
                if let p = Self.profile(from: b) {
                    if b["Guid"] as? String == defaultGuid { defaultFont = p.font; out.insert(p, at: 0) } else { out.append(p) }
                }
            }
            for (name, dict) in (d["Custom Color Presets"] as? [String: [String: Any]]) ?? [:] {
                if let c = Self.colors(from: dict, suffix: "") {
                    out.append(ITermProfile(name: "preset " + name, base: c, isPreset: true))
                }
            }
        }
        // Dynamic profiles (JSON, or plist)
        let dyn = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/iTerm2/DynamicProfiles")
        for f in (try? FileManager.default.contentsOfDirectory(at: dyn, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: f) else { continue }
            let obj = (try? JSONSerialization.jsonObject(with: data)) ??
                (try? PropertyListSerialization.propertyList(from: data, format: nil))
            for b in ((obj as? [String: Any])?["Profiles"] as? [[String: Any]]) ?? [] {
                if let p = Self.profile(from: b) { out.append(p) }
            }
        }
        // iTerm's bundled colour presets
        for app in ["/Applications/iTerm.app", "\(NSHomeDirectory())/Applications/iTerm.app"] {
            let u = URL(fileURLWithPath: app + "/Contents/Resources/ColorPresets.plist")
            if let d = NSDictionary(contentsOf: u) as? [String: [String: Any]] {
                for name in d.keys.sorted() {
                    if let c = Self.colors(from: d[name]!, suffix: "") {
                        out.append(ITermProfile(name: "preset " + name, base: c, isPreset: true))
                    }
                }
                break
            }
        }
        profiles = out
    }

    /// Skin names a profile expands to (one, or a light + dark pair).
    static func skinNames(for p: ITermProfile) -> [String] {
        if p.dark != nil || p.light != nil { return ["iTerm: \(p.name) (dark)", "iTerm: \(p.name) (light)"] }
        return ["iTerm: \(p.name)"]
    }

    static func profile(from b: [String: Any]) -> ITermProfile? {
        guard let name = b["Name"] as? String, let base = colors(from: b, suffix: "") else { return nil }
        var p = ITermProfile(name: name, base: base)
        if (b["Use Separate Colors for Light and Dark Mode"] as? Bool) == true {
            p.dark = colors(from: b, suffix: " (Dark)")
            p.light = colors(from: b, suffix: " (Light)")
        }
        if let f = b["Normal Font"] as? String {
            let parts = f.split(separator: " ")
            if parts.count >= 2, let size = Double(parts.last!) {
                p.font = NSFont(name: parts.dropLast().joined(separator: " "), size: size)
            }
        }
        return p
    }

    static func color(_ any: Any?) -> NSColor? {
        guard let d = any as? [String: Any] else { return nil }
        func comp(_ k: String) -> CGFloat { CGFloat((d[k] as? NSNumber)?.doubleValue ?? 0) }
        let r = comp("Red Component"), g = comp("Green Component"), b = comp("Blue Component")
        let a = d["Alpha Component"] == nil ? 1 : comp("Alpha Component")
        let space = (d["Color Space"] as? String) ?? "Calibrated"
        switch space {
        case "sRGB": return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        case "P3": return NSColor(displayP3Red: r, green: g, blue: b, alpha: a).usingColorSpace(.sRGB)
        default: return NSColor(calibratedRed: r, green: g, blue: b, alpha: a).usingColorSpace(.sRGB)
        }
    }

    static func colors(from d: [String: Any], suffix: String) -> TerminalColors? {
        var ansi: [NSColor] = []
        for i in 0..<16 {
            guard let c = color(d["Ansi \(i) Color\(suffix)"]) ?? color(d["Ansi \(i) Color"]) else { return nil }
            ansi.append(c)
        }
        let fg = color(d["Foreground Color\(suffix)"]) ?? color(d["Foreground Color"]) ?? ansi[7]
        let bg = color(d["Background Color\(suffix)"]) ?? color(d["Background Color"]) ?? ansi[0]
        let cur = color(d["Cursor Color\(suffix)"]) ?? color(d["Cursor Color"]) ?? fg
        let sel = color(d["Selection Color\(suffix)"]) ?? color(d["Selection Color"]) ?? fg.mixed(with: bg, 0.7)
        return TerminalColors(ansi: ansi, foreground: fg, background: bg, cursor: cur, selection: sel)
    }

    static func loadItermColors(_ url: URL) -> TerminalColors? {
        guard let d = NSDictionary(contentsOf: url) as? [String: Any] else { return nil }
        return colors(from: d, suffix: "")
    }
}
