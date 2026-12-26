import AppKit

enum About {
    static let website = URL(string: "https://marvec.github.io/bifold/")!
    static let source = URL(string: "https://github.com/marvec/bifold")!
    static let coffee = URL(string: "https://buymeacoffee.com/marvec")!

    /// Replaced by the automated tests, which must not open a browser.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    static func show(on window: NSWindow?) {
        if window?.attachedSheet != nil { NSSound.beep(); return }
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?", build = info["CFBundleVersion"] as? String ?? "?"
        let d = Dialog("Bifold", width: 460)
        d.image(NSApp.applicationIconImage, size: 112)
        for (line, muted) in [("Version \(version) (\(build))", false),
                              ("Two panels and a terminal for the Mac", false),
                              ("© 2026 Martin Večeřa · MIT license", true),
                              ("Terminal by SwiftTerm, © Miguel de Icaza", true)] {
            d.text(line, muted: muted).alignment = .center
        }
        d.separator()
        d.text("Bifold is free. If it saves you time, buy me a coffee.").alignment = .center
        d.onCancel = { [weak d] in d?.close() }
        func link(_ u: URL) -> () -> Void { { [weak d] in d?.close { open(u) } } }
        d.buttons([("&OK", { [weak d] in d?.close() }), ("&Buy me a coffee", link(coffee))])
        d.buttons([("&Website", link(website)), ("&Source code", link(source))])
        d.initialFocus = d.defaultButton
        d.present(on: window)
    }
}
