import AppKit
import Security

extension Notification.Name { static let updateFound = Notification.Name("updateFound") }

/// Looks for a newer release on GitHub, offers it, and installs it.
///
/// The check runs at launch and then once a day. It only makes a button appear in the title bar: a dialog opening by
/// itself would catch the keys being typed into the terminal. An update is installed only if it carries the
/// developer's signature and Apple's notarization, whatever server it came from.
enum Updates {
    struct Release: Decodable {
        struct Asset: Decodable { let name: String, browser_download_url: URL }
        let tag_name: String, body: String?, assets: [Asset]
        var version: String { tag_name }
        var image: URL? { assets.first { $0.name == "Bifold.dmg" }?.browser_download_url }
        var page: URL { About.source.appendingPathComponent("releases/tag/\(tag_name)") }
        /// The release notes without their Markdown marks.
        var notes: String {
            (body ?? "").replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n").map { line in
                let l = line.replacingOccurrences(of: "^#+ ", with: "", options: .regularExpression)
                return l.hasPrefix("- ") || l.hasPrefix("* ") ? "• " + l.dropFirst(2) : l
            }.joined(separator: "\n").replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    // Replaced by the automated tests
    static var feed = URL(string: "https://api.github.com/repos/marvec/bifold/releases/latest")!
    static var app = Bundle.main.bundleURL
    static var current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    static var relaunch: (URL) -> Void = openWhenGone

    static var automatic: Bool {
        get { UserDefaults.standard.object(forKey: "updates.automatic") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "updates.automatic"); if newValue { checkIfDue() } }
    }
    /// The newer release to offer.
    private(set) static var available: Release? { didSet { NotificationCenter.default.post(name: .updateFound, object: nil) } }

    // MARK: - Checking

    private static var lastCheck: Date?
    private static var timer: Timer?

    static func start() {
        guard !Automation.enabled else { return }
        // often, because a timer stands still while the Mac sleeps, and so that a failed check is repeated soon
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in checkIfDue() }
        checkIfDue()
    }

    private static func checkIfDue() {
        guard automatic, abs(lastCheck?.timeIntervalSinceNow ?? .infinity) > 24 * 3600 - 60 else { return }
        checkNow()
    }

    /// The silent check: a failure isn't worth a message.
    static func checkNow() {
        fetch { if case .success(let r) = $0 { offer(r, evenSkipped: false) } }
    }

    /// "Check for Updates…": always ends with an answer.
    static func check(on window: NSWindow?) {
        if window?.attachedSheet != nil { NSSound.beep(); return }
        if let r = available { show(r, on: window); return }
        fetch { result in
            switch result {
            case .failure(let e): Dialogs.error(e.localizedDescription, title: "Can't check for updates", window: window)
            case .success(let r):
                offer(r, evenSkipped: true)
                if available != nil { show(r, on: window) } else {
                    Dialogs.error("Bifold \(current) is the latest version.", title: "No update", window: window)
                }
            }
        }
    }

    private static func offer(_ r: Release, evenSkipped: Bool) {
        let skipped = !evenSkipped && UserDefaults.standard.string(forKey: "updates.skipped") == r.version
        available = isNewer(r.version, than: current) && r.image != nil && !skipped ? r : nil
    }

    private static func fetch(_ done: @escaping (Result<Release, Error>) -> Void) {
        var q = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        q.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        q.setValue("Bifold", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: q) { data, response, error in
            let result = Result<Release, Error> {
                if let error { throw error }
                if let h = response as? HTTPURLResponse, h.statusCode != 200 { throw Failure("GitHub answered with error \(h.statusCode). Please try again later.") }
                guard let data, let r = try? JSONDecoder().decode(Release.self, from: data), numbers(r.version) != nil else { throw Failure("GitHub sent an answer Bifold doesn't understand.") }
                return r
            }
            DispatchQueue.main.async {
                if case .success = result { lastCheck = Date() }
                done(result)
            }
        }.resume()
    }

    /// "1.10.0" → [1, 10, 0]; nil for anything but numbers and dots.
    static func numbers(_ v: String) -> [Int]? {
        let p = v.split(separator: ".", omittingEmptySubsequences: false).map { $0.allSatisfy { ("0"..."9").contains($0) } ? Int($0) : nil }
        return p.contains { $0 == nil } ? nil : p.compactMap { $0 }
    }
    static func isNewer(_ a: String, than b: String) -> Bool {
        guard var x = numbers(a), var y = numbers(b) else { return false }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }

    // MARK: - Offering

    static func show(_ r: Release, on window: NSWindow?) {
        if window?.attachedSheet != nil { NSSound.beep(); return }
        let d = Dialog("Bifold \(r.version) is available", width: 560)
        d.text("You have version \(current).").alignment = .center
        if !r.notes.isEmpty { d.scroller(r.notes, height: 200) }
        d.onCancel = { [weak d] in d?.close() }
        func then(_ f: @escaping () -> Void) -> () -> Void { { [weak d] in d?.close(f) } }
        if let why = obstacle {
            d.text(why, lines: 0)
            d.buttons([("&Download", then { About.open(r.image ?? r.page) }), ("&Later", then {})])
        } else {
            d.text("Bifold will restart. Programs running in its terminals will be stopped.", muted: true, lines: 0)
            d.buttons([("&Install and restart", then { install(r, on: window) }), ("&Later", then {})])
        }
        d.buttons([("&Skip this version", then { UserDefaults.standard.set(r.version, forKey: "updates.skipped"); available = nil }),
                   ("&Release page", then { About.open(r.page) })])
        d.initialFocus = d.defaultButton
        d.present(on: window)
    }

    /// Why the app can't replace itself.
    private static var obstacle: String? {
        let fm = FileManager.default
        // opened from the disk image, or from Downloads, where macOS runs a read-only copy
        if app.path.contains("/AppTranslocation/") || (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true {
            return "To install updates by itself, Bifold has to be in the Applications folder. Download the new version and drag it there."
        }
        guard fm.isWritableFile(atPath: app.deletingLastPathComponent().path), fm.isWritableFile(atPath: app.path) else {
            return "You don't have permission to change the folder Bifold is in. Download the new version and ask an administrator to install it."
        }
        return nil
    }

    // MARK: - Installing

    /// A verified new version waiting for the app to quit, in a temporary folder on the app's volume.
    private static var pending: (staged: URL, folder: URL)?
    private static var restart = false

    private static func install(_ r: Release, on window: NSWindow?) {
        guard let image = r.image else { return }
        let d = Dialog("Updating to Bifold \(r.version)", width: 460)
        let status = d.text("Downloading…"), bar = d.bar()
        let job: UpdateDownload
        do { job = try UpdateDownload(for: app) } catch { Dialogs.error(error.localizedDescription, title: "Update failed", window: window); return }
        d.onCancel = { [weak d] in job.cancel(); d?.close() }
        d.buttons([("&Cancel", { [weak d] in d?.onCancel?() })])
        d.present(on: window)
        job.progress = { bar.fraction = $0 }
        job.checking = { status.stringValue = "Checking the signature…"; bar.fraction = nil }
        job.finished = { [weak d] result in
            d?.close {
                switch result {
                case .failure(let e): Dialogs.error("\(e.localizedDescription)\n\nBifold was not changed.", title: "Update failed", window: window)
                case .success(let staged):
                    pending = (staged, job.folder)
                    NSApp.terminate(nil)
                }
            }
        }
        job.start(image, version: r.version)
    }

    /// Called once nothing prevents quitting any more. False: the update failed, stay open.
    static func installPending(on window: NSWindow?) -> Bool {
        guard let p = pending else { return true }
        pending = nil
        let old = p.folder.appendingPathComponent("Previous.app"), fm = FileManager.default
        do {
            try fm.moveItem(at: app, to: old)
            do { try fm.moveItem(at: p.staged, to: app) } catch { try fm.moveItem(at: old, to: app); throw error }
        } catch {
            // never delete the folder while it holds the only copy of the app
            if fm.fileExists(atPath: app.path) { try? fm.removeItem(at: p.folder) }
            Dialogs.error("\(error.localizedDescription)", title: "Update failed", window: window)
            return false
        }
        try? fm.removeItem(at: p.folder)
        restart = true
        return true
    }

    /// The user chose not to quit after all.
    static func forgetPending() {
        if let p = pending { try? FileManager.default.removeItem(at: p.folder) }
        pending = nil
    }

    static func willQuit() { if restart { relaunch(app) } }

    /// A small shell process outlives the app, waits for its end (at most 30 s) and opens the new version.
    static func openWhenGone(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done; exec /usr/bin/open \"$2\"",
                       "sh", "\(ProcessInfo.processInfo.processIdentifier)", app.path]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}

/// Downloads the disk image, checks it, and leaves the checked app next to it. The callbacks run on the main thread.
final class UpdateDownload: NSObject, URLSessionDownloadDelegate {
    let folder: URL
    var progress: ((Double?) -> Void)?, checking: (() -> Void)?, finished: ((Result<URL, Error>) -> Void)?
    private var session: URLSession?
    private var version = ""
    private let lock = NSLock()
    private var isCancelled = false
    private var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return isCancelled }

    /// The folder is on the app's volume, so that the new version can take its place by a rename.
    init(for app: URL) throws {
        folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
    }

    func start(_ image: URL, version: String) {
        self.version = version
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
        session?.downloadTask(with: image).resume()
    }

    func cancel() {
        lock.lock(); isCancelled = true; lock.unlock()
        session?.invalidateAndCancel()
    }

    private func finish(_ r: Result<URL, Error>) {
        session?.finishTasksAndInvalidate()
        DispatchQueue.main.async { [self] in
            if case .success = r, !cancelled {} else { try? FileManager.default.removeItem(at: folder) }
            if !cancelled { finished?(r) }
            finished = nil; progress = nil; checking = nil
        }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite total: Int64) {
        DispatchQueue.main.async { self.progress?(total > 0 ? Double(n) / Double(total) : nil) }
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo file: URL) {
        finish(Result {
            if let h = t.response as? HTTPURLResponse, h.statusCode != 200 { throw Updates.Failure("The download failed with error \(h.statusCode).") }
            DispatchQueue.main.async { self.checking?() }
            let image = folder.appendingPathComponent("Bifold.dmg")
            try FileManager.default.moveItem(at: file, to: image)
            return try unpack(image)
        })
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { if let e { finish(.failure(e)) } }

    // MARK: Checking

    /// Signed with this developer's Developer ID certificate, and notarized by Apple.
    private static let signer = """
        anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "GK8JZ8QBNL" and notarized
        """

    private static func verify(_ u: URL, _ requirement: String) throws {
        var code: SecStaticCode?, req: SecRequirement?
        guard SecStaticCodeCreateWithPath(u as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode), req) == errSecSuccess
        else { throw Updates.Failure("The download isn't signed by Bifold's developer, so it was thrown away.") }
    }

    private func unpack(_ image: URL) throws -> URL {
        try Self.verify(image, Self.signer)              // before macOS opens it
        let mount = folder.appendingPathComponent("image"), staged = folder.appendingPathComponent("Bifold.app")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        try run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, image.path])
        defer { try? run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path]) }
        try run("/usr/bin/ditto", [mount.appendingPathComponent("Bifold.app").path, staged.path])
        try Self.verify(staged, Self.signer + " and identifier \"cz.vecera.bifold\"")
        // an older release, though properly signed, must not pass for the new one
        let info = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleShortVersionString"] as? String == version else { throw Updates.Failure("The download contains a different version than announced, so it was thrown away.") }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if let needs = info?["LSMinimumSystemVersion"] as? String, Updates.isNewer(needs, than: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)") {
            throw Updates.Failure("Bifold \(version) needs macOS \(needs) or later.")
        }
        if cancelled { throw CancellationError() }
        return staged
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Updates.Failure("The disk image couldn't be unpacked (\((tool as NSString).lastPathComponent) error \(p.terminationStatus)).") }
    }
}

/// "Update to 1.2.0" at the right end of the title bar, there only while an update is offered.
final class UpdateButton: NSTitlebarAccessoryViewController {
    private let button = Pill()

    final class Pill: NSButton {
        override var intrinsicContentSize: NSSize { NSSize(width: ceil(label.size().width) + 20, height: 19) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        private var label: NSAttributedString {
            NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: ThemeManager.shared.palette.cursorText])
        }
        override func draw(_ r: NSRect) {
            let p = ThemeManager.shared.palette, s = label.size()
            (isHighlighted ? p.accent : p.cursorBackground).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
            label.draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2))
        }
    }

    private init(_ title: String) {
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .right
        button.title = title
        button.isBordered = false; button.refusesFirstResponder = true
        button.target = self; button.action = #selector(clicked)
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: 0, y: 4, width: size.width, height: size.height)
        button.autoresizingMask = [.minYMargin, .maxYMargin]
        view = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 8, height: size.height + 8))
        view.addSubview(button)
        observer = NotificationCenter.default.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in self?.button.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }
    private var observer: NSObjectProtocol?

    /// Keeps the button of `window` up to date. It is made anew each time: the title bar never changes the width it started with.
    static func install(in window: NSWindow) {
        NotificationCenter.default.addObserver(forName: .updateFound, object: nil, queue: .main) { [weak window] _ in
            guard let window else { return }
            if let i = window.titlebarAccessoryViewControllers.firstIndex(where: { $0 is UpdateButton }) { window.removeTitlebarAccessoryViewController(at: i) }
            if let r = Updates.available { window.addTitlebarAccessoryViewController(UpdateButton("Update to \(r.version)")) }
        }
    }

    @objc private func clicked() { Updates.check(on: view.window) }
}
