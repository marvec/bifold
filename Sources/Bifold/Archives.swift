import AppKit

/// Archive VFS, the way mc's extfs works: Enter on an archive "mounts" it. It is unpacked with bsdtar (libarchive)
/// into a working folder that the panel browses, shown under the archive's own path (`/dir/x.zip/inner`).
/// Every change inside it — F5/F6/F7/F8, rename, F4 edits, drops, anything else that writes there — is noticed
/// (FSEvents) and the archive is repacked from the working folder shortly after, replacing the original atomically.
/// Formats libarchive can't write (rar, cab, lha) are mounted read-only and file operations into them are refused.
enum Archives {
    static let cacheDir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Bifold/archives", isDirectory: true)
    }()

    private static let readExts: Set<String> = ["zip", "jar", "war", "ear", "apk", "ipa", "aar", "tar", "tgz", "tbz", "tbz2", "txz",
                                                "tzst", "7z", "rar", "iso", "xar", "cpio", "cab", "lha", "lzh"]
    private static let tarSuffixes = [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.lz4", ".tar.lzma", ".tar.z"]

    static func isArchive(_ it: FileItem) -> Bool {
        guard !it.isDirectory, !it.isParent else { return false }
        let n = it.name.lowercased()
        return readExts.contains(it.ext.lowercased()) || tarSuffixes.contains { n.hasSuffix($0) }
    }

    /// bsdtar options that write this archive's format, or nil when libarchive can only read it.
    static func writeOptions(_ name: String) -> [String]? {
        let n = name.lowercased()
        let pairs: [(String, [String])] = [
            (".tar.gz", ["--format", "pax", "-z"]), (".tgz", ["--format", "pax", "-z"]),
            (".tar.bz2", ["--format", "pax", "-j"]), (".tbz", ["--format", "pax", "-j"]), (".tbz2", ["--format", "pax", "-j"]),
            (".tar.xz", ["--format", "pax", "-J"]), (".txz", ["--format", "pax", "-J"]),
            (".tar.zst", ["--format", "pax", "--zstd"]), (".tzst", ["--format", "pax", "--zstd"]),
            (".tar.lz4", ["--format", "pax", "--lz4"]), (".tar.lzma", ["--format", "pax", "--lzma"]), (".tar.z", ["--format", "pax", "-Z"]),
            (".tar", ["--format", "pax"]), (".7z", ["--format", "7zip"]), (".cpio", ["--format", "cpio"]),
            (".xar", ["--format", "xar"]), (".iso", ["--format", "iso9660"]),
        ]
        for (suffix, opts) in pairs where n.hasSuffix(suffix) { return opts }
        if ["zip", "jar", "war", "ear", "apk", "ipa", "aar"].contains((n as NSString).pathExtension) { return ["--format", "zip"] }
        return nil
    }

    // MARK: - Mounts

    final class Mount {
        let archive: URL
        let root: URL
        let writable: Bool
        fileprivate var stream: FSEventStreamRef?
        fileprivate var pending: DispatchWorkItem?
        fileprivate var warnedReadOnly = false
        init(archive: URL, root: URL) {
            self.archive = archive; self.root = root
            writable = Archives.writeOptions(archive.lastPathComponent) != nil
        }
    }

    private static var mounts: [String: Mount] = [:]        // working-folder path -> mount
    private static let saveQueue = DispatchQueue(label: "bifold.archive-save")

    /// The mount whose working folder contains `url` (any depth).
    static func mount(containing url: URL) -> Mount? {
        let cache = cacheDir.standardizedFileURL.path + "/"
        let p = url.standardizedFileURL.path
        guard p.hasPrefix(cache) else { return nil }
        // nested archives live side by side in the cache, so the first component names the mount
        guard let first = p.dropFirst(cache.count).split(separator: "/").first else { return nil }
        let rootPath = cache + first
        if let m = mounts[rootPath] { return m }
        guard let s = try? String(contentsOfFile: rootPath + ".source", encoding: .utf8) else { return nil }
        let m = Mount(archive: URL(fileURLWithPath: s), root: URL(fileURLWithPath: rootPath, isDirectory: true))
        mounts[rootPath] = m
        startWatching(m)
        return m
    }

    /// The archive a folder was unpacked from, when `url` is the top of a mount.
    static func archive(forRoot url: URL) -> URL? {
        guard let m = mount(containing: url), m.root.standardizedFileURL.path == url.standardizedFileURL.path else { return nil }
        return m.archive
    }

    /// For display: "/path/to/file.zip/inner/dir" instead of the working-folder path. Nested archives chain.
    static func displayPath(_ url: URL) -> String? {
        guard let m = mount(containing: url) else { return nil }
        let rest = url.standardizedFileURL.path.dropFirst(m.root.standardizedFileURL.path.count)
        return (displayPath(m.archive) ?? m.archive.path) + rest
    }

    /// Inverse of displayPath for typed paths: "/dir/x.zip/inner" -> the working folder, when x.zip is mounted.
    static func resolve(_ path: String) -> String {
        for m in mounts.values {
            let a = displayPath(m.archive) ?? m.archive.path
            if path == a || path.hasPrefix(a + "/") { return m.root.path + path.dropFirst(a.count) }
        }
        return path
    }

    /// Where the shell should be while the panel shows `url`: inside an archive it stays in the archive's folder, as in mc.
    static func hostFolder(_ url: URL) -> URL {
        guard let m = mount(containing: url) else { return url }
        return hostFolder(m.archive.deletingLastPathComponent())
    }

    /// A reason to refuse writing to these places, when one is inside a read-only (rar, cab…) archive.
    static func readOnlyReason(_ urls: [URL]) -> String? {
        for u in urls { if let m = mount(containing: u), !m.writable {
            return "“\(m.archive.lastPathComponent)” is read-only: this archive format can be browsed and copied from, but not written."
        } }
        return nil
    }

    // MARK: - Open

    /// Mounts (unpacking once; an unchanged archive reuses its working folder) and calls back on the main queue.
    static func open(_ archive: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        let archive = archive.standardizedFileURL
        var h: UInt64 = 5381
        for b in archive.path.utf8 { h = (h &* 33) ^ UInt64(b) }
        let root = cacheDir.appendingPathComponent(archive.lastPathComponent.replacingOccurrences(of: "/", with: "_") + "-" + String(h, radix: 16), isDirectory: true)
        let fm = FileManager.default
        if mounts[root.path] != nil, fm.fileExists(atPath: root.path) { return completion(.success(root)) }
        let stampNow = stamp(archive)
        if fm.fileExists(atPath: root.path), (try? String(contentsOfFile: root.path + ".stamp", encoding: .utf8)) == stampNow,
           (try? String(contentsOfFile: root.path + ".source", encoding: .utf8)) == archive.path {
            register(Mount(archive: archive, root: root))
            return completion(.success(root))
        }
        DispatchQueue.global(qos: .userInitiated).async {
            try? fm.removeItem(at: root)
            do {
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                let (status, msg) = bsdtar(["-xf", archive.path, "-C", root.path])
                let empty = (try? fm.contentsOfDirectory(atPath: root.path))?.isEmpty ?? true
                if status != 0 && empty {
                    try? fm.removeItem(at: root)
                    throw NSError(domain: "Bifold", code: Int(status), userInfo: [NSLocalizedDescriptionKey:
                        "Can't open \(archive.lastPathComponent): " + (msg.split(separator: "\n").first.map(String.init) ?? "unsupported archive")])
                }
                try archive.path.write(toFile: root.path + ".source", atomically: true, encoding: .utf8)
                try stampNow.write(toFile: root.path + ".stamp", atomically: true, encoding: .utf8)
                DispatchQueue.main.async { register(Mount(archive: archive, root: root)); completion(.success(root)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private static func register(_ m: Mount) {
        if let old = mounts[m.root.path] { stopWatching(old) }
        mounts[m.root.path] = m
        startWatching(m)
    }

    private static func stamp(_ u: URL) -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: u.path)
        return "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(a?[.size] ?? 0)"
    }

    @discardableResult
    private static func bsdtar(_ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        p.arguments = args
        let err = Pipe(); p.standardError = err; p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    // MARK: - Write-back

    private static func startWatching(_ m: Mount) {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(m).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Archives.changed(Unmanaged<Mount>.fromOpaque(info).takeUnretainedValue())
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [m.root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        m.stream = s
    }

    private static func stopWatching(_ m: Mount) {
        guard let s = m.stream else { return }
        FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); m.stream = nil
    }

    /// Something changed in a working folder: repack after a short quiet period.
    private static func changed(_ m: Mount) {
        guard m.writable else {
            if !m.warnedReadOnly {
                m.warnedReadOnly = true
                NotificationCenter.default.post(name: .archiveSaveFailed, object: nil, userInfo: ["message":
                    "Changes inside “\(m.archive.lastPathComponent)” can't be saved: this archive format is read-only."])
            }
            return
        }
        m.pending?.cancel()
        let w = DispatchWorkItem { m.pending = nil; save(m) }
        m.pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    /// Repacks the archive from its working folder into a temp file beside it, then swaps it in.
    private static func save(_ m: Mount, wait: Bool = false) {
        guard let opts = writeOptions(m.archive.lastPathComponent) else { return }
        let job = {
            let fm = FileManager.default
            let names = ((try? fm.contentsOfDirectory(atPath: m.root.path)) ?? []).filter { $0 != ".DS_Store" }.sorted()
            let list = fm.temporaryDirectory.appendingPathComponent("bifold-list-\(UUID().uuidString)")
            let tmp = m.archive.deletingLastPathComponent().appendingPathComponent(".\(m.archive.lastPathComponent).bifold-\(UUID().uuidString.prefix(8))")
            defer { try? fm.removeItem(at: list); try? fm.removeItem(at: tmp) }
            var failure: String?
            do {
                try Data(names.joined(separator: "\0").utf8).write(to: list)
                let (status, msg) = bsdtar(["-c"] + opts + ["--no-mac-metadata", "--exclude", ".DS_Store", "-f", tmp.path, "-C", m.root.path, "--null", "-T", list.path])
                if status != 0 { throw NSError(domain: "Bifold", code: Int(status), userInfo: [NSLocalizedDescriptionKey: msg.isEmpty ? "bsdtar failed" : msg]) }
                _ = try fm.replaceItemAt(m.archive, withItemAt: tmp)
                try stamp(m.archive).write(toFile: m.root.path + ".stamp", atomically: true, encoding: .utf8)
            } catch {
                failure = "Couldn't save “\(m.archive.lastPathComponent)”: \(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                if let f = failure { NotificationCenter.default.post(name: .archiveSaveFailed, object: nil, userInfo: ["message": f]) }
                else { NotificationCenter.default.post(name: .archiveSaved, object: m.archive) }
            }
        }
        if wait { saveQueue.sync(execute: job) } else { saveQueue.async(execute: job) }
    }

    /// Writes every pending change now (at quit).
    static func flushAll() {
        for m in mounts.values where m.pending != nil {
            m.pending?.cancel(); m.pending = nil
            save(m, wait: true)
        }
        saveQueue.sync {}
    }

    /// Drops working folders not used for a week (run at launch, off the main thread).
    static func cleanUp() {
        DispatchQueue.global(qos: .background).async {
            let fm = FileManager.default
            guard let list = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.contentAccessDateKey]) else { return }
            let old = Date().addingTimeInterval(-7 * 86400)
            for u in list where !["source", "stamp"].contains(u.pathExtension) {
                let d = (try? u.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate ?? .distantPast
                if d < old { try? fm.removeItem(at: u); try? fm.removeItem(atPath: u.path + ".source"); try? fm.removeItem(atPath: u.path + ".stamp") }
            }
        }
    }
}

extension Notification.Name {
    static let archiveSaved = Notification.Name("bifold.archiveSaved")
    static let archiveSaveFailed = Notification.Name("bifold.archiveSaveFailed")
}
