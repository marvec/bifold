import AppKit

extension Notification.Name {
    /// Background jobs started, progressed or ended.
    static let jobsChanged = Notification.Name("bifold.jobsChanged")
}

/// One running file operation: its progress, its progress dialog, and the questions it asks.
/// The engine calls it from the worker thread; the dialogs live on the main thread.
final class FileJob {
    enum Overwrite { case overwrite, skip, append, resume, keepBoth }
    enum ErrorAnswer { case retry, skip, abort }
    struct Result {
        /// Sources done completely (skipped and failed ones are not here, so they can stay marked).
        var finished: Set<String> = []
        var aborted = false
        var background = false
    }

    /// Everything running, oldest first (main thread).
    private(set) static var active: [FileJob] = []

    let title: String
    private weak var window: NSWindow?
    private let lock = NSCondition()

    // Progress — guarded by `lock`
    private var source = "", target: String?
    private var filesDone = 0, filesTotal = 0
    private var bytesDone: Int64 = 0, bytesTotal: Int64 = 0, fileBytes: Int64 = 0, fileSize: Int64 = 0
    private var scanningNow = false
    private var aborted = false, skipRequested = false, suspended = false
    private var busyTime: TimeInterval = 0, resumedAt = Date()
    private var failures: [String] = []
    private var finishedPaths: Set<String> = []

    // Worker thread only
    var pendingControl: Error?
    private var overwriteRule: ((stat, stat) -> Bool)?
    private var keepNonZero = false
    private var skipAllErrors = false
    private var recursiveRule: Bool?

    // Main thread only
    private(set) var inBackground = false
    private var dialog: Dialog?
    private var timer: Timer?
    private var asking = 0
    private var update: (() -> Void)?

    private init(_ title: String, window: NSWindow?) { self.title = title; self.window = window }

    /// Runs `work` on a worker thread. The progress dialog appears when it takes longer than a moment.
    static func run(_ title: String, window: NSWindow?, background: Bool = false, work: @escaping (FileEngine) throws -> Void, completion: @escaping (Result) -> Void) {
        let job = FileJob(title, window: window)
        job.inBackground = background
        active.append(job)
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: title)     // no idle sleep meanwhile
        let t = Timer(timeInterval: 0.15, repeats: true) { _ in job.tick() }
        RunLoop.main.add(t, forMode: .common)
        job.timer = t
        DispatchQueue.global(qos: .userInitiated).async {
            do { try work(FileEngine(job)) } catch FileEngine.Control.abort {} catch { _ = job.askError(error.localizedDescription, path: "") }
            DispatchQueue.main.async {
                t.invalidate()
                ProcessInfo.processInfo.endActivity(activity)
                active.removeAll { $0 === job }
                let end = {
                    completion(Result(finished: job.finishedPaths, aborted: job.aborted, background: job.inBackground))
                    if !job.failures.isEmpty {
                        let n = job.failures.count
                        Dialogs.error(job.failures.prefix(12).joined(separator: "\n") + (n > 12 ? "\n… and \(n - 12) more" : ""),
                                      title: "\(n) item\(n == 1 ? "" : "s") failed", window: job.window)
                    }
                    NotificationCenter.default.post(name: .jobsChanged, object: nil)
                }
                if let d = job.dialog { job.dialog = nil; d.close(end) } else { end() }
            }
        }
    }

    // MARK: Called by the engine

    /// Blocks while suspended; throws when the user aborted, or (inside a file) skipped it.
    func checkpoint(inFile: Bool = false) throws {
        lock.lock(); defer { lock.unlock() }
        while suspended && !aborted { lock.wait() }
        if aborted { throw FileEngine.Control.abort }
        if inFile && skipRequested { skipRequested = false; throw FileEngine.Control.skip }
    }
    private func locked(_ f: () -> Void) { lock.lock(); f(); lock.unlock() }
    func show(_ src: String, _ dst: String?) { locked { source = src; target = dst; scanningNow = false } }
    func scanning(_ files: Int, _ bytes: Int64) { locked { scanningNow = true; filesTotal = files; bytesTotal = bytes } }
    func setTotals(files: Int, bytes: Int64) { locked { scanningNow = false; filesTotal = files; bytesTotal = bytes } }
    func startFile(_ size: Int64) { locked { fileSize = size; fileBytes = 0; skipRequested = false } }
    func fileAt(_ n: Int64) { locked { fileBytes = min(n, fileSize) } }
    func advance(_ n: Int64) { locked { fileBytes += n } }
    func fileEnded() { locked { bytesDone += fileSize; fileSize = 0; fileBytes = 0 } }
    func count() { fileEnded(); locked { filesDone += 1 } }
    func skipped(bytes: Int64) { locked { bytesDone += bytes; filesDone += 1 } }
    func finished(_ path: String) { locked { finishedPaths.insert(path) } }

    // MARK: Questions (worker thread, answered on the main one)

    private func ask<T>(_ build: @escaping (@escaping (T) -> Void) -> Dialog) -> T {
        var answer: T!
        let done = DispatchSemaphore(value: 0)
        locked { busyTime += Date().timeIntervalSince(resumedAt) }
        DispatchQueue.main.async {
            self.asking += 1
            var d: Dialog!
            d = build { v in d.close { self.asking -= 1; answer = v; done.signal() } }
            d.present(on: self.window)
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        }
        done.wait()
        locked { resumedAt = Date() }
        return answer
    }

    func askError(_ message: String, path: String) -> ErrorAnswer {
        if skipAllErrors { locked { failures.append(message) }; return .skip }
        let title = self.title
        let (a, all): (ErrorAnswer, Bool) = ask { reply in
            let d = Dialog("Error", width: 580)
            d.text(title, muted: true)
            d.text(message, lines: 0)
            if !path.isEmpty { d.text(Archives.displayPath(URL(fileURLWithPath: path)) ?? path, muted: true) }
            d.onCancel = { reply((.abort, false)) }
            d.buttons([("&Skip", { reply((.skip, false)) }), ("Skip a&ll", { reply((.skip, true)) }), ("&Retry", { reply((.retry, false)) }), ("&Abort", { reply((.abort, false)) })])
            d.initialFocus = d.defaultButton
            return d
        }
        if all { skipAllErrors = true; locked { failures.append(message) } }
        if a == .abort { abort() }
        return a
    }

    /// Decides about an existing target: by the "all files" rule chosen earlier, else by asking.
    func decideOverwrite(src: String, _ s: stat, dst: String, _ d: stat) throws -> Overwrite {
        if keepNonZero, s.st_size == 0, d.st_size > 0 { return .skip }
        if let r = overwriteRule { return r(s, d) ? .overwrite : .skip }
        enum Choice { case one(Overwrite), all((stat, stat) -> Bool), abort }
        let (c, zero): (Choice, Bool) = ask { reply in
            let dlg = Dialog("File exists", width: 640)
            func line(_ caption: String, _ path: String, _ st: stat) {
                dlg.text("\(caption) \(Archives.displayPath(URL(fileURLWithPath: path)) ?? path)")
                let date = Fmt.date.string(from: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)))
                dlg.text("          \(Fmt.bytes(Int64(st.st_size))) bytes   \(date)", muted: true)
            }
            line("New:     ", src, s)
            line("Existing:", dst, d)
            func newer(_ a: stat, _ b: stat) -> Bool { (a.st_mtimespec.tv_sec, a.st_mtimespec.tv_nsec) > (b.st_mtimespec.tv_sec, b.st_mtimespec.tv_nsec) }
            let hints = [newer(s, d) ? "new one is newer" : newer(d, s) ? "new one is older" : "same date",
                         s.st_size > d.st_size ? "bigger" : s.st_size < d.st_size ? "smaller" : "same size"]
            dlg.text("The \(hints.joined(separator: ", ")).", muted: true)
            dlg.separator()
            let z = dlg.check("Don't overwrite with a &zero length file", false)
            func one(_ o: Overwrite) -> () -> Void { { reply((.one(o), z.isOn)) } }
            func all(_ r: @escaping (stat, stat) -> Bool) -> () -> Void { { reply((.all(r), z.isOn)) } }
            var row: [(String, () -> Void)] = [("&Yes", one(.overwrite)), ("&No", one(.skip)), ("&Keep both", one(.keepBoth))]
            let regular = s.st_mode & S_IFMT == S_IFREG && d.st_mode & S_IFMT == S_IFREG
            if regular { row.append(("A&ppend", one(.append))) }
            if regular, d.st_size > 0, d.st_size < s.st_size { row.append(("&Resume", one(.resume))) }
            dlg.buttons(row, caption: "Overwrite this file?")
            dlg.buttons([("A&ll", all { _, _ in true }), ("&Older", all(newer)), ("Non&e", all { _, _ in false }),
                         ("S&maller", all { $1.st_size < $0.st_size }), ("&Size differs", all { $0.st_size != $1.st_size })], caption: "Overwrite all files?")
            dlg.buttons([("&Abort", { reply((.abort, false)) })])
            dlg.onCancel = { reply((.abort, false)) }
            dlg.initialFocus = dlg.defaultButton
            return dlg
        }
        if zero { keepNonZero = true }
        let blocked = zero && s.st_size == 0 && d.st_size > 0
        switch c {
        case .one(let o): return blocked ? .skip : o
        case .all(let r): overwriteRule = r; return !blocked && r(s, d) ? .overwrite : .skip
        case .abort: abort(); throw FileEngine.Control.abort
        }
    }

    func askRecursive(_ path: String, count: Int) throws -> Bool {
        if let r = recursiveRule { return r }
        let (yes, all): (Bool?, Bool) = ask { reply in
            let d = Dialog("Delete", width: 540)
            d.text("The directory is not empty (\(count) item\(count == 1 ? "" : "s")). Delete it recursively?", lines: 0)
            d.text(Archives.displayPath(URL(fileURLWithPath: path)) ?? path, muted: true)
            d.onCancel = { reply((nil, false)) }
            let b = d.buttons([("&Yes", { reply((true, false)) }), ("&No", { reply((false, false)) }), ("A&ll", { reply((true, true)) }),
                               ("Non&e", { reply((false, true)) }), ("&Abort", { reply((nil, false)) })])
            b[0].destructive = true; b[2].destructive = true
            d.initialFocus = b[1]
            return d
        }
        guard let yes else { abort(); throw FileEngine.Control.abort }
        if all { recursiveRule = yes }
        return yes
    }

    // MARK: Control (main thread)

    func abort() { lock.lock(); aborted = true; lock.broadcast(); lock.unlock() }

    var isSuspended: Bool { lock.lock(); defer { lock.unlock() }; return suspended }
    func toggleSuspend() {
        lock.lock()
        suspended.toggle()
        if suspended { busyTime += Date().timeIntervalSince(resumedAt) } else { resumedAt = Date() }
        lock.broadcast(); lock.unlock()
    }

    func sendToBackground() {
        inBackground = true
        dialog?.close(); dialog = nil
        NotificationCenter.default.post(name: .jobsChanged, object: nil)
    }

    func bringToFront() { inBackground = false; NotificationCenter.default.post(name: .jobsChanged, object: nil); showDialog() }

    /// "Copying 3 items 42%"
    var summary: String {
        lock.lock(); defer { lock.unlock() }
        let f = bytesTotal > 0 ? Double(bytesDone + fileBytes) / Double(bytesTotal) : filesTotal > 0 ? Double(filesDone) / Double(filesTotal) : nil
        return title + (suspended ? " (suspended)" : scanningNow ? " (scanning)" : f.map { " \(Int(min(1, $0) * 100))%" } ?? " \(filesDone)")
    }

    private let started = Date()
    private func tick() {
        if inBackground { NotificationCenter.default.post(name: .jobsChanged, object: nil); return }
        if dialog != nil { update?() }
        else if asking == 0, Date().timeIntervalSince(started) > 0.35 { showDialog() }
    }

    private func showDialog() {
        guard dialog == nil else { return }
        let d = Dialog(title, width: 620)
        let from = d.text(" "), to = d.text(" ")
        let fileBar = d.bar(), fileText = d.text(" ", muted: true)
        d.separator()
        let totalBar = d.bar(), totalText = d.text(" ", muted: true), timeText = d.text(" ", muted: true)
        var b: [DialogButton] = []
        b = d.buttons([("&Background", { [weak self] in self?.sendToBackground() }),
                       ("&Skip file", { [weak self] in self?.locked { self?.skipRequested = true } }),
                       ("S&uspend", { [weak self] in
                           guard let self else { return }
                           self.toggleSuspend(); b[2].rename(self.isSuspended ? "&Continue" : "S&uspend")
                       }),
                       ("&Abort", { [weak self] in self?.abort() })])
        if isSuspended { b[2].rename("&Continue") }
        d.onCancel = { [weak self] in self?.abort() }
        d.initialFocus = b[0]
        let shown = { (p: String) in Archives.displayPath(URL(fileURLWithPath: p)) ?? p }
        update = { [weak self, weak d] in
            guard let self else { return }
            self.lock.lock()
            let (src, dst, fd, ft, scan) = (self.source, self.target, self.filesDone, self.filesTotal, self.scanningNow)
            let (bd, bt, fb, fs) = (self.bytesDone + self.fileBytes, self.bytesTotal, self.fileBytes, self.fileSize)
            let secs = self.busyTime + (self.suspended ? 0 : Date().timeIntervalSince(self.resumedAt))
            let state = self.aborted ? "Aborting…" : self.suspended ? "Suspended" : scan ? "Counting files…" : ""
            self.lock.unlock()
            from.stringValue = src.isEmpty ? " " : (dst == nil ? "" : "Source: ") + shown(src)
            to.stringValue = dst.map { "Target: " + shown($0) } ?? " "
            if fileBar.isHidden != (bt == 0) { fileBar.isHidden = bt == 0; fileText.isHidden = bt == 0; d?.fit() }
            fileBar.fraction = fs > 0 ? Double(fb) / Double(fs) : 0
            fileText.stringValue = fs > 0 ? "File: \(Fmt.size(fb)) of \(Fmt.size(fs))" : " "
            totalBar.fraction = scan || ft == 0 ? nil : bt > 0 ? Double(bd) / Double(bt) : Double(fd) / Double(ft)
            totalText.stringValue = "Files processed: \(fd)\(ft > 0 ? " of \(ft)" : "")" + (bt > 0 ? "    Total: \(Fmt.size(bd)) of \(Fmt.size(bt))" : "")
            var t = "Time: \(Self.clock(secs))"
            if bt > 0, bd > 0, secs > 1, !scan {
                let speed = Double(bd) / secs
                t += "    ETA: \(Self.clock(Double(max(0, bt - bd)) / speed))    \(Fmt.size(Int64(speed)))/s"
            }
            timeText.stringValue = state.isEmpty ? t : t + "    " + state
        }
        dialog = d
        update?()
        d.present(on: window)
    }

    private static func clock(_ s: Double) -> String {
        let n = Int(s.rounded())
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
    }
}

enum FileOperations {
    static func items(_ n: Int) -> String { n == 1 ? "1 item" : "\(n) items" }
    static func describe(_ urls: [URL]) -> String { urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : items(urls.count) }

    static func transfer(_ plan: TransferPlan, _ o: TransferOptions, background: Bool = false, window: NSWindow?, completion: @escaping (FileJob.Result) -> Void) {
        let n = plan.items.count
        let what = n == 1 ? "“\((plan.items[0].src as NSString).lastPathComponent)”" : items(n)
        let written = [plan.directory] + (o.move ? plan.items.map { $0.src } : [])
        if let why = Archives.readOnlyReason(written.map { URL(fileURLWithPath: $0) }) { Dialogs.error(why, window: window); completion(.init()); return }
        FileJob.run((o.move ? "Moving " : "Copying ") + what, window: window, background: background, work: { try $0.transfer(plan, o) }, completion: completion)
    }

    /// Files dropped on a panel: straight into its folder, with the default options.
    static func drop(_ urls: [URL], into dir: URL, move: Bool, window: NSWindow?, completion: @escaping () -> Void) {
        do {
            let plan = try TransferPlan.make(sources: urls.map { $0.path }, to: dir.path + "/", base: dir, move: move)
            transfer(plan, TransferOptions(move: move), window: window) { _ in completion() }
        } catch { if !move { Dialogs.error(error.localizedDescription, window: window) } }
    }

    static func delete(_ urls: [URL], trash: Bool, askNonEmpty: Bool, window: NSWindow?, completion: @escaping (FileJob.Result) -> Void) {
        if let why = Archives.readOnlyReason(urls) { Dialogs.error(why, window: window); completion(.init()); return }
        let paths = urls.map { $0.path }
        FileJob.run(trash ? "Moving \(describe(urls)) to Trash" : "Deleting \(describe(urls))", window: window,
                    work: { trash ? try $0.trash(paths) : try $0.delete(paths, askNonEmpty: askNonEmpty) }, completion: completion)
    }
}
