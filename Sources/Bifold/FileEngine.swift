import Foundation

struct TransferOptions {
    var move = false
    /// Copy what links point to instead of the links.
    var followLinks = false
    /// Permissions, dates, owner, ACLs and extended attributes.
    var preserve = true
    /// A source folder that already exists at the destination goes inside it instead of being merged with it.
    var dive = false
    /// Rewrite relative links so they still point to the same place.
    var stableLinks = false
}

/// The recursive copy / move / delete. Runs on a worker thread; everything the user sees or decides goes through `job`.
///
/// Files are written to a temporary name beside the target and renamed over it when complete, so skipping, aborting
/// or a failure never leaves a half-written file or loses the one being replaced.
final class FileEngine {
    enum Control: Error { case abort, skip }
    struct Failure: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    let job: FileJob
    private let umaskBits: mode_t = { let u = umask(0); umask(u); return u }()
    init(_ job: FileJob) { self.job = job }

    // MARK: Helpers

    private func posix(_ what: String, _ code: Int32 = errno) -> Failure { Failure("\(what): \(String(cString: strerror(code)))") }
    private func info(_ p: String, follow: Bool = false) -> stat? {
        var st = stat()
        return (follow ? stat(p, &st) : lstat(p, &st)) == 0 ? st : nil
    }
    private func kind(_ s: stat) -> mode_t { s.st_mode & S_IFMT }
    private func isDir(_ s: stat) -> Bool { kind(s) == S_IFDIR }
    private func same(_ a: stat, _ b: stat) -> Bool { a.st_dev == b.st_dev && a.st_ino == b.st_ino }
    private func parent(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
    private func name(_ p: String) -> String { (p as NSString).lastPathComponent }
    private func real(_ p: String) -> String? {
        guard let r = realpath(p, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
    private func children(_ p: String) throws -> [String] {
        guard let d = opendir(p) else { throw posix("Can't read “\(name(p))”") }
        defer { closedir(d) }
        var out: [String] = []
        errno = 0
        while let e = readdir(d) {
            let n = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
            if n != "." && n != ".." { out.append(p == "/" ? "/" + n : p + "/" + n) }
        }
        return out.sorted()
    }

    /// Runs one step; when it fails the user picks retry, skip or abort. False = skipped.
    @discardableResult
    private func attempt(_ path: String, _ body: () throws -> Void) throws -> Bool {
        while true {
            try job.checkpoint()
            do { try body(); return true }
            catch Control.skip { job.fileEnded(); return false }
            catch let c as Control { throw c }
            catch {
                switch job.askError(error.localizedDescription, path: path) {
                case .retry: continue
                case .skip: job.fileEnded(); return false
                case .abort: throw Control.abort
                }
            }
        }
    }

    // MARK: Copy / move

    private var o = TransferOptions()
    private var openDirs: [stat] = []         // the folders being copied, to notice link loops

    func transfer(_ plan: TransferPlan, _ options: TransferOptions) throws {
        o = options
        if plan.createsDirectory {
            let ok = try attempt(plan.directory) { try FileManager.default.createDirectory(atPath: plan.directory, withIntermediateDirectories: true) }
            if !ok { return }
        }
        // Totals: a move within one volume only renames, so there is nothing to add up
        let dstDev = info(plan.directory, follow: true)?.st_dev
        var files = 0, bytes: Int64 = 0
        for it in plan.items {
            guard let s = info(it.src, follow: o.followLinks) else { continue }
            if o.move && s.st_dev == dstDev { files += 1; continue }
            try scan(it.src, s, &files, &bytes, depth: 0)
        }
        job.setTotals(files: files, bytes: bytes)
        for it in plan.items {
            try job.checkpoint()
            if try transferItem(it.src, it.dst, top: true) { job.finished(it.src) }
            DirSizeCache.shared.invalidate(URL(fileURLWithPath: it.src))
        }
        DirSizeCache.shared.invalidate(URL(fileURLWithPath: plan.directory))
    }

    private func scan(_ p: String, _ s: stat, _ files: inout Int, _ bytes: inout Int64, depth: Int) throws {
        try job.checkpoint()
        if isDir(s) {
            guard depth < 100 else { return }        // a loop of followed links; the copy itself reports it
            for c in (try? children(p)) ?? [] { if let cs = info(c, follow: o.followLinks) { try scan(c, cs, &files, &bytes, depth: depth + 1) } }
        } else {
            files += 1
            if kind(s) == S_IFREG { bytes += Int64(s.st_size) }
            if files % 200 == 0 { job.scanning(files, bytes) }
        }
    }

    /// True when all of it was copied/moved.
    private func transferItem(_ src: String, _ target: String, top: Bool) throws -> Bool {
        var complete = false
        let ok = try attempt(src) {
            var dst = target
            guard let s = info(src, follow: o.followLinks) else { throw posix("Can't read “\(name(src))”") }
            job.show(src, dst)
            if isDir(s) {
                if top, o.dive, let d = info(dst, follow: true), isDir(d), !same(d, s) { dst += "/" + name(src) }
                complete = try directory(src, dst, s)
            } else { complete = try file(src, dst, s) }
        }
        return ok && complete
    }

    /// "Foo" → "foo" on a case-insensitive volume: the target "exists", but it is the source itself.
    private func isCaseRename(_ src: String, _ dst: String) -> Bool {
        name(src) != name(dst) && real(parent(src)) == real(parent(dst))
            && name(src).compare(name(dst), options: [.caseInsensitive]) == .orderedSame
    }

    /// Renames without ever replacing something that appeared meanwhile. False = different volumes.
    private func renameNew(_ src: String, _ dst: String) throws -> Bool {
        if renamex_np(src, dst, UInt32(RENAME_EXCL)) == 0 { return true }
        var e = errno
        if e == ENOTSUP || e == EINVAL {                 // not every file system has the exclusive variant
            if rename(src, dst) == 0 { return true }
            e = errno
        }
        if e == EXDEV { return false }
        throw posix("Can't move “\(name(src))”", e)
    }

    private func directory(_ src: String, _ dst: String, _ s: stat) throws -> Bool {
        let existing = info(dst, follow: true)
        if let d = existing {
            if same(d, s) {
                if o.move, isCaseRename(src, dst) {
                    guard rename(src, dst) == 0 else { throw posix("Can't rename “\(name(src))”") }
                    job.count(); return true
                }
                throw Failure("“\(name(src))”: the source and the destination are the same directory")
            }
            if !isDir(d) { throw Failure("“\(dst)” exists and is not a directory") }
        } else if info(dst) != nil { throw Failure("“\(dst)” exists and is a broken link") }
        if let from = real(src), let to = real(parent(dst)), to == from || to.hasPrefix(from + "/") {
            throw Failure("Can't \(o.move ? "move" : "copy") the directory “\(name(src))” into itself")
        }
        if openDirs.contains(where: { same($0, s) }) { throw Failure("“\(src)” is a link to a folder it is in") }
        if o.move, existing == nil, try renameNew(src, dst) { job.count(); return true }

        let entries = try children(src)
        if existing == nil, mkdir(dst, (s.st_mode & 0o777) | 0o700) != 0 { throw posix("Can't create the directory “\(dst)”") }
        openDirs.append(s); defer { openDirs.removeLast() }
        var all = true
        for c in entries { if try !transferItem(c, dst + "/" + name(c), top: false) { all = false } }
        if existing == nil {                              // last, because adding files changes the dates
            if o.preserve { try attempt(dst) { if copyfile(src, dst, nil, copyfile_flags_t(COPYFILE_METADATA)) != 0 { throw posix("Can't set the attributes of “\(name(dst))”") } } }
            else { chmod(dst, (s.st_mode & 0o777) & ~umaskBits) }
        }
        if o.move, all { return try attempt(src) { if rmdir(src) != 0 { throw posix("Can't remove “\(src)”") } } }
        return all
    }

    private func file(_ src: String, _ wanted: String, _ s: stat) throws -> Bool {
        var dst = wanted
        var action = FileJob.Overwrite.overwrite
        var exists = false
        if let d = info(dst) {
            if same(d, info(src) ?? s) {
                if o.move, isCaseRename(src, dst) {
                    guard rename(src, dst) == 0 else { throw posix("Can't rename “\(name(src))”") }
                    job.count(); return true
                }
                throw Failure("“\(name(src))” and “\(dst)” are the same file")
            }
            if isDir(d) { throw Failure("Can't replace the directory “\(dst)” with a file") }
            action = try job.decideOverwrite(src: src, s, dst: dst, d)
            switch action {
            case .skip: job.skipped(bytes: Int64(s.st_size)); return false
            case .keepBoth: dst = TransferPlan.uniqueName(dst); job.show(src, dst); action = .overwrite
            default: exists = true
            }
        }
        let isLink = kind(s) == S_IFLNK
        var link = isLink ? try readLink(src) : ""
        var linkChanged = false
        if isLink, o.stableLinks, !link.hasPrefix("/") {
            let l = Self.relativePath(to: (parent(src) as NSString).appendingPathComponent(link), from: parent(dst))
            linkChanged = l != link; link = l
        }

        if action == .append || action == .resume {
            try append(src, dst, from: action == .resume ? Int64(info(dst, follow: true)?.st_size ?? 0) : 0)
        } else {
            if o.move, !linkChanged {
                if exists { if rename(src, dst) == 0 { job.count(); return true }; if errno != EXDEV { throw posix("Can't replace “\(dst)”") } }
                else if try renameNew(src, dst) { job.count(); return true }
            }
            try replace(dst, exists: exists) { tmp in
                switch kind(s) {
                case S_IFLNK:
                    if symlink(link, tmp) != 0 { throw posix("Can't create the link “\(dst)”") }
                    if o.preserve { _ = copyfile(src, tmp, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)) }
                case S_IFREG: try copyData(src, tmp, s)
                case S_IFIFO: if mkfifo(tmp, s.st_mode & 0o777) != 0 { throw posix("Can't create the pipe “\(dst)”") }
                default: throw Failure("“\(src)” is a device or a socket and can't be copied")
                }
            }
        }
        job.count()
        // the data is safe at the destination: now the source of a move can go
        if o.move { return try attempt(src) { if unlink(src) != 0 { throw posix("Copied, but can't remove “\(src)”") } } }
        return true
    }

    private func readLink(_ p: String) throws -> String {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        guard readlink(p, &buf, Int(PATH_MAX)) >= 0 else { throw posix("Can't read the link “\(name(p))”") }
        return String(cString: buf)
    }

    /// Builds the file under a temporary name and puts it in place in one step.
    private func replace(_ dst: String, exists: Bool, _ make: (String) throws -> Void) throws {
        let tmp = parent(dst) + "/.bifold-\(UUID().uuidString.prefix(12)).part"
        do {
            try make(tmp)
            // a copied "locked" flag would stop the rename: take it off and put it back afterwards
            let flags = info(tmp)?.st_flags ?? 0, locks = UInt32(UF_IMMUTABLE | UF_APPEND)
            if flags & locks != 0 { lchflags(tmp, flags & ~locks) }
            if exists { if rename(tmp, dst) != 0 { throw posix("Can't replace “\(dst)”") } }
            else if try !renameNew(tmp, dst) { throw Failure("Can't create “\(dst)”") }
            if flags & locks != 0 { lchflags(dst, flags) }
        } catch {
            let e = error
            lchflags(tmp, 0); unlink(tmp)
            throw e
        }
    }

    private func copyData(_ src: String, _ tmp: String, _ s: stat) throws {
        job.startFile(Int64(s.st_size))
        let nofollow = o.followLinks ? 0 : COPYFILE_NOFOLLOW
        if o.preserve {
            // same APFS volume: a clone is instant and takes no space
            if clonefile(src, tmp, UInt32(o.followLinks ? 0 : CLONE_NOFOLLOW)) == 0 { job.advance(Int64(s.st_size)); return }
            guard let state = copyfile_state_alloc() else { throw posix("Can't copy “\(name(src))”") }
            defer { copyfile_state_free(state) }
            let cb: copyfile_callback_t = { what, stage, state, _, _, ctx in
                guard what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS, let ctx, let state else { return COPYFILE_CONTINUE }
                let job = Unmanaged<FileJob>.fromOpaque(ctx).takeUnretainedValue()
                var n: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &n)
                job.fileAt(Int64(n))
                do { try job.checkpoint(inFile: true); return COPYFILE_CONTINUE } catch { job.pendingControl = error; return COPYFILE_QUIT }
            }
            job.pendingControl = nil
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(cb, to: UnsafeRawPointer.self))
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(job).toOpaque())
            if copyfile(src, tmp, state, copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | nofollow)) != 0 {
                let e = errno
                if let c = job.pendingControl { job.pendingControl = nil; throw c }
                throw posix("Can't copy “\(name(src))”", e)
            }
            job.fileAt(Int64(s.st_size))
        } else {
            let out = open(tmp, O_WRONLY | O_CREAT | O_EXCL, (s.st_mode & 0o777) | 0o200)
            guard out >= 0 else { throw posix("Can't create “\(tmp)”") }
            defer { close(out) }
            try pump(src, out, from: 0)
            fchmod(out, (s.st_mode & 0o777) & ~umaskBits)
        }
    }

    private func pump(_ src: String, _ out: Int32, from offset: Int64) throws {
        let fd = open(src, O_RDONLY)
        guard fd >= 0 else { throw posix("Can't open “\(name(src))”") }
        defer { close(fd) }
        if offset > 0 { lseek(fd, offset, SEEK_SET) }
        let size = 1 << 20
        let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 4096)
        defer { buf.deallocate() }
        while true {
            try job.checkpoint(inFile: true)
            let n = read(fd, buf, size)
            if n < 0 { if errno == EINTR { continue }; throw posix("Can't read “\(name(src))”") }
            if n == 0 { return }
            var done = 0
            while done < n {
                let w = write(out, buf + done, n - done)
                if w < 0 { if errno == EINTR { continue }; throw posix("Can't write") }
                done += w
            }
            job.advance(Int64(n))
        }
    }

    private func append(_ src: String, _ dst: String, from offset: Int64) throws {
        guard let d = info(dst, follow: true), kind(d) == S_IFREG else { throw Failure("“\(dst)” is not a regular file") }
        if let r = info(src, follow: true), same(r, d) { throw Failure("“\(name(src))” and “\(dst)” are the same file") }
        let out = open(dst, O_WRONLY | O_APPEND)
        guard out >= 0 else { throw posix("Can't open “\(dst)”") }
        defer { close(out) }
        job.startFile(Int64(info(src, follow: true)?.st_size ?? 0))
        job.advance(offset)
        do { try pump(src, out, from: offset) } catch {
            let e = error
            ftruncate(out, d.st_size)                     // back to what it was
            throw e
        }
    }

    static func relativePath(to target: String, from dir: String) -> String {
        let a = URL(fileURLWithPath: target).standardizedFileURL.pathComponents, b = URL(fileURLWithPath: dir).standardizedFileURL.pathComponents
        var i = 0
        while i < a.count, i < b.count, a[i] == b[i] { i += 1 }
        let r = Array(repeating: "..", count: b.count - i) + a[i...]
        return r.isEmpty ? "." : r.joined(separator: "/")
    }

    // MARK: Delete

    func delete(_ paths: [String], askNonEmpty: Bool) throws {
        for p in paths {
            guard let s = info(p) else { job.finished(p); continue }
            if askNonEmpty, isDir(s), let c = try? children(p), !c.isEmpty, try !job.askRecursive(p, count: c.count) { continue }
            if try deleteItem(p) { job.finished(p) }
            DirSizeCache.shared.invalidate(URL(fileURLWithPath: p))
        }
    }

    private func deleteItem(_ p: String) throws -> Bool {
        var all = true
        let ok = try attempt(p) {
            guard let s = info(p) else { return }
            job.show(p, nil)
            if isDir(s) {
                all = true
                for c in try children(p) { if try !deleteItem(c) { all = false } }
                guard all else { return }
                if rmdir(p) != 0 { throw posix("Can't delete the directory “\(name(p))”") }
            } else {
                if unlink(p) != 0 { throw posix("Can't delete “\(name(p))”") }
                job.count()
            }
        }
        return ok && all
    }

    func trash(_ paths: [String]) throws {
        job.setTotals(files: paths.count, bytes: 0)
        for p in paths {
            job.show(p, nil)
            if try attempt(p, { try FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil) }) { job.count(); job.finished(p) }
            DirSizeCache.shared.invalidate(URL(fileURLWithPath: p))
        }
    }

    // MARK: Attributes

    struct Attributes {
        var set: mode_t = 0, clear: mode_t = 0            // permission bits to turn on / off; the others stay
        var owner: uid_t?, group: gid_t?
        var recursive = false
        /// Recursively, change execute bits on folders only (chmod's X).
        var keepFileExecute = true
    }

    func change(_ paths: [String], _ a: Attributes) throws {
        for p in paths where try changeItem(p, a, top: true) { job.finished(p) }
    }

    private func changeItem(_ p: String, _ a: Attributes, top: Bool) throws -> Bool {
        var all = true
        let ok = try attempt(p) {
            all = true
            // a link named by the user stands for its target; links found inside folders are left alone
            guard let s = info(p, follow: top) else { throw posix("Can't read “\(name(p))”") }
            if kind(s) == S_IFLNK { return }
            job.show(p, nil)
            let dir = isDir(s)
            func apply() throws {
                if (a.owner != nil && a.owner != s.st_uid) || (a.group != nil && a.group != s.st_gid) {
                    if chown(p, a.owner ?? uid_t.max, a.group ?? gid_t.max) != 0 { throw posix("Can't change the owner of “\(name(p))”") }
                }
                var on = a.set, off = a.clear
                if a.recursive, a.keepFileExecute, !dir, !top { on &= ~0o111; off &= ~0o111 }
                let m = (s.st_mode & 0o7777 | on) & ~off
                if (on | off) != 0, m != s.st_mode & 0o7777, chmod(p, m) != 0 { throw posix("Can't change the permissions of “\(name(p))”") }
                job.count()
            }
            // rights being added are needed before going in, rights being removed only after
            let opens = a.clear & 0o500 == 0
            if opens { try apply() }
            if dir, a.recursive { for c in try children(p) { if try !changeItem(c, a, top: false) { all = false } } }
            if !opens { try apply() }
        }
        return ok && all
    }
}
