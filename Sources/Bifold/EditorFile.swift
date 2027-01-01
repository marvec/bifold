import Foundation

/// How a text file is stored, so that it is written back exactly the way it was read.
struct TextFormat: Equatable {
    var encoding: String.Encoding = .utf8
    var bom = Data()
    var newline = "\n"

    var encodingName: String {
        let n: String
        switch encoding {
        case .utf8: n = "UTF-8"
        case .utf16LittleEndian: n = "UTF-16 LE"
        case .utf16BigEndian: n = "UTF-16 BE"
        case .windowsCP1250: n = "Windows-1250"
        default: n = "Latin-1"
        }
        return n + (encoding == .utf8 && !bom.isEmpty ? " BOM" : "")
    }
    var newlineName: String { newline == "\r\n" ? "CRLF" : newline == "\r" ? "CR" : "LF" }

    /// Never fails: bytes that are no known text are read as Latin-1, which keeps every one of them.
    static func decode(_ d: Data) -> (String, TextFormat) {
        var f = TextFormat(), body = d
        for (mark, enc) in [([0xEF, 0xBB, 0xBF], String.Encoding.utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian)] as [([UInt8], String.Encoding)]
        where d.starts(with: mark) {
            f.bom = Data(mark); f.encoding = enc; body = d.dropFirst(mark.count)
            break
        }
        var text = String(data: body, encoding: f.encoding)
        if text == nil || (f.encoding != .utf8 && text!.data(using: f.encoding) != Data(body)) {
            f = TextFormat(); body = d
            // not UTF-8: Windows-1250 covers Czech text. It has a few undefined bytes, and a file with those is taken as Latin-1
            f.encoding = .windowsCP1250
            text = String(data: body, encoding: .windowsCP1250)
            if text == nil || text!.data(using: .windowsCP1250) != Data(body) {
                f.encoding = .isoLatin1
                text = String(data: body, encoding: .isoLatin1)
            }
        }
        // The editor works with \n. A file that mixes line ends is left as it is.
        let s = (text ?? "") as NSString
        var crlf = 0, cr = 0, lf = 0, previousCR = false
        s.eachUnit { c in
            if c == 10 { if previousCR { crlf += 1; cr -= 1 } else { lf += 1 } }
            previousCR = c == 13
            if previousCR { cr += 1 }
        }
        if crlf > 0, cr == 0, lf == 0 { f.newline = "\r\n" } else if cr > 0, crlf == 0, lf == 0 { f.newline = "\r" }
        return (f.newline == "\n" ? s as String : s.replacingOccurrences(of: f.newline, with: "\n"), f)
    }

    /// nil when a character doesn't exist in this encoding.
    func encode(_ s: String) -> Data? {
        let t = newline == "\n" ? s : s.replacingOccurrences(of: "\n", with: newline)
        return t.data(using: encoding, allowLossyConversion: false).map { bom + $0 }
    }
}

extension NSString {
    func eachUnit(_ f: (unichar) -> Void) {
        var at = 0
        var buf = [unichar](repeating: 0, count: 32768)
        while at < length {
            let n = min(buf.count, length - at)
            getCharacters(&buf, range: NSRange(location: at, length: n))
            for i in 0..<n { f(buf[i]) }
            at += n
        }
    }
}

enum EditorFile {
    /// Bigger files open in hex mode, which reads only what it shows.
    static let textLimit = 32 << 20

    struct Stamp: Equatable { var modified: Date?; var size: Int; var inode: UInt64 }
    static func stamp(_ u: URL) -> Stamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: u.path) else { return nil }
        return Stamp(modified: a[.modificationDate] as? Date, size: a[.size] as? Int ?? 0, inode: (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
    }

    static func looksBinary(_ d: Data) -> Bool {
        if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) { return false }
        let head = d.prefix(65536)
        if head.contains(0) { return true }
        let control = head.reduce(0) { $0 + ($1 < 9 || ($1 > 13 && $1 < 32 && $1 != 27) ? 1 : 0) }
        return control * 100 > head.count
    }

    /// Replaces the file in one step, so a failure never leaves half of it, and keeps its permissions, tags and dates of creation.
    /// Writes into the file itself where it has other hard links, or its folder accepts no new files.
    static func write(_ d: Data, to url: URL) throws {
        let fm = FileManager.default
        let links = ((try? fm.attributesOfItem(atPath: url.path))?[.referenceCount] as? Int) ?? 0
        if links == 0 { return try d.write(to: url, options: .atomic) }              // deleted meanwhile, or new
        let folder = url.deletingLastPathComponent()
        if links == 1, access(folder.path, W_OK) == 0 {
            let tmp = folder.appendingPathComponent(".\(url.lastPathComponent.prefix(200)).bifold-\(UUID().uuidString.prefix(8))")
            var written = false
            do {
                try d.write(to: tmp)
                written = true
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
                return
            } catch {
                try? fm.removeItem(at: tmp)
                // no room for the copy: the file itself must not be touched
                if !written, (error as NSError).code == NSFileWriteOutOfSpaceError { throw error }
            }
        }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.write(contentsOf: d)
        try h.truncate(atOffset: UInt64(d.count))
        try h.synchronize()
    }
}

/// The bytes shown in hex mode: a file in memory, or a big one read piece by piece, with the changed bytes kept aside.
final class HexBytes {
    private var data: Data?
    private let fd: Int32
    let count: Int
    private(set) var changes: [Int: UInt8] = [:]
    var isChanged: Bool { !changes.isEmpty }

    init(_ d: Data) { data = Data(d); fd = -1; count = d.count }
    init?(file u: URL) {
        fd = open(u.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        data = nil
        count = Int(lseek(fd, 0, SEEK_END))
    }
    deinit { if fd >= 0 { close(fd) } }

    private func original(_ at: Int, _ n: Int) -> [UInt8] {
        if let d = data { return [UInt8](d[at..<at + n]) }
        var b = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = b.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + got, n - got, off_t(at + got)) }
            if r <= 0 { break }
            got += r
        }
        return b
    }

    func bytes(_ at: Int, _ n: Int, changes c: [Int: UInt8]? = nil) -> [UInt8] {
        let at = max(0, at), n = max(0, min(n, count - at))
        guard n > 0 else { return [] }
        var b = original(at, n)
        let c = c ?? changes
        if c.count < n { for (k, v) in c where k >= at && k < at + n { b[k - at] = v } }
        else if !c.isEmpty { for i in 0..<n { if let v = c[at + i] { b[i] = v } } }
        return b
    }

    func set(_ at: Int, _ new: [UInt8]) {
        guard at >= 0, at + new.count <= count, !new.isEmpty else { return }
        let old = original(at, new.count)
        for i in 0..<new.count { changes[at + i] = new[i] == old[i] ? nil : new[i] }
    }

    /// Everything with the changes applied; only for files held in memory.
    var all: Data? {
        guard var d = data else { return nil }
        for (k, v) in changes { d[k] = v }
        return d
    }

    /// The changes are in the file now.
    func commit() {
        if let d = all { data = d }
        changes = [:]
    }

    /// A big file: writes the changed bytes into it.
    func writeChanges(to u: URL) throws {
        let h = try FileHandle(forWritingTo: u)
        defer { try? h.close() }
        for (k, v) in changes.sorted(by: { $0.key < $1.key }) {
            try h.seek(toOffset: UInt64(k))
            try h.write(contentsOf: Data([v]))
        }
        try h.synchronize()
    }

    /// Off the main thread. Searches on from `start`, then from the beginning.
    func find(_ what: [UInt8], from start: Int, backwards: Bool, changes c: [Int: UInt8], cancelled: () -> Bool) -> Int? {
        let n = what.count, chunk = 1 << 20
        guard n > 0, n <= count else { return nil }
        let needle = Data(what)
        func scan(_ lo: Int, _ hi: Int) -> Int? {          // matches beginning in lo..<hi
            guard lo < hi else { return nil }
            var a = backwards ? max(lo, hi - chunk) : lo
            while true {
                if cancelled() { return nil }
                let end = min(hi, a + chunk)
                let d = Data(bytes(a, end - a + n - 1, changes: c))
                if let r = d.range(of: needle, options: backwards ? .backwards : []) { return a + r.lowerBound }
                if backwards { if a == lo { return nil }; a = max(lo, a - chunk) } else { a = end; if a >= hi { return nil } }
            }
        }
        let last = count - n + 1, s = max(0, min(start, last))
        return backwards ? scan(0, s) ?? scan(s, last) : scan(s, last) ?? scan(0, s)
    }
}
