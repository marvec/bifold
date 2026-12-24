import AppKit
import UniformTypeIdentifiers

final class FileItem: Hashable {
    let url: URL
    let name: String
    let isParent: Bool
    let isDirectory: Bool
    let isSymlink: Bool
    let isHidden: Bool
    let isExecutable: Bool
    let isPackage: Bool
    let size: Int64
    let modified: Date?
    let created: Date?
    let accessed: Date?
    let permissions: Int
    let owner: String
    let group: String
    let kind: String

    var path: String { url.path }
    var ext: String { isDirectory && !isPackage ? "" : url.pathExtension }

    static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .isExecutableKey, .isPackageKey,
                                          .fileSizeKey, .contentModificationDateKey, .creationDateKey,
                                          .contentAccessDateKey, .localizedTypeDescriptionKey]

    init(url: URL, parent: Bool = false) {
        self.url = url
        isParent = parent
        name = parent ? ".." : url.lastPathComponent
        let v = try? url.resourceValues(forKeys: Set(Self.keys))
        isSymlink = v?.isSymbolicLink ?? false
        var dir = v?.isDirectory ?? false
        if isSymlink, let t = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]) {
            dir = t.isDirectory ?? dir
        }
        isDirectory = parent || dir
        isHidden = !parent && ((v?.isHidden ?? false) || url.lastPathComponent.hasPrefix("."))
        isPackage = v?.isPackage ?? false
        isExecutable = !isDirectory && (v?.isExecutable ?? false)
        size = Int64(v?.fileSize ?? 0)
        modified = v?.contentModificationDate
        created = v?.creationDate
        accessed = v?.contentAccessDate
        kind = v?.localizedTypeDescription ?? ""
        // lstat only: FileManager.attributesOfItem reads xattrs, which blocks on cloud placeholders
        var st = stat()
        if lstat(url.path, &st) == 0 {
            permissions = Int(st.st_mode & 0o7777)
            owner = Self.userName(st.st_uid)
            group = Self.groupName(st.st_gid)
        } else { permissions = 0; owner = ""; group = "" }
    }

    private static var users: [uid_t: String] = [:]
    private static var groups: [gid_t: String] = [:]
    private static let idLock = NSLock()
    static func userName(_ id: uid_t) -> String {
        idLock.lock(); defer { idLock.unlock() }
        if let n = users[id] { return n }
        let n = getpwuid(id).map { String(cString: $0.pointee.pw_name) } ?? "\(id)"
        users[id] = n; return n
    }
    static func groupName(_ id: gid_t) -> String {
        idLock.lock(); defer { idLock.unlock() }
        if let n = groups[id] { return n }
        let n = getgrgid(id).map { String(cString: $0.pointee.gr_name) } ?? "\(id)"
        groups[id] = n; return n
    }

    static func == (a: FileItem, b: FileItem) -> Bool { a.url == b.url && a.isParent == b.isParent }
    func hash(into h: inout Hasher) { h.combine(url); h.combine(isParent) }

    var permissionString: String {
        let t = isSymlink ? "l" : (isDirectory ? "d" : "-")
        let chars = ["r", "w", "x"]
        var s = t
        for i in (0..<9).reversed() { s += (permissions & (1 << i)) != 0 ? chars[(8 - i) % 3] : "-" }
        return s
    }
}

enum Column: String, CaseIterable, Codable {
    case name, ext, size, modified, created, accessed, permissions, owner, group, kind

    var title: String {
        switch self {
        case .name: return "Name"
        case .ext: return "Ext"
        case .size: return "Size"
        case .modified: return "Modified"
        case .created: return "Created"
        case .accessed: return "Accessed"
        case .permissions: return "Perms"
        case .owner: return "Owner"
        case .group: return "Group"
        case .kind: return "Kind"
        }
    }

    var defaultWidth: CGFloat {
        switch self {
        case .name: return 260
        case .ext: return 50
        case .size: return 80
        case .modified, .created, .accessed: return 120
        case .permissions: return 86
        case .owner, .group: return 70
        case .kind: return 120
        }
    }

    var rightAligned: Bool { self == .size }
}

struct SortSpec: Codable, Equatable {
    var column: Column = .name
    var ascending: Bool = true
}

enum Fmt {
    static let date: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f
    }()
    static func size(_ n: Int64) -> String {
        if n < 10_000 { return "\(n)" }
        let units = ["K", "M", "G", "T", "P"]
        var v = Double(n) / 1024, i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return v < 10 ? String(format: "%.1f%@", v, units[i]) : String(format: "%.0f%@", v, units[i])
    }
    static func bytes(_ n: Int64) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.groupingSeparator = " "
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

enum DirectoryLister {
    static func list(_ dir: URL, showHidden: Bool) throws -> [FileItem] {
        // Foundation refuses to list through a symlinked directory (ENOTDIR), so list the
        // resolved target but keep the path the user navigated through.
        let resolved = dir.resolvingSymlinksInPath()
        let urls = try FileManager.default.contentsOfDirectory(at: resolved, includingPropertiesForKeys: FileItem.keys, options: [])
        // files still being written by FileEngine have a temporary name
        var items = urls.filter { !($0.lastPathComponent.hasPrefix(".bifold-") && $0.pathExtension == "part") }.map { FileItem(url: dir.appendingPathComponent($0.lastPathComponent)) }
        if !showHidden { items.removeAll { $0.isHidden } }
        return items
    }

    static func sort(_ items: [FileItem], by spec: SortSpec, dirSizes: DirSizeCache) -> [FileItem] {
        func size(_ i: FileItem) -> Int64 { i.isDirectory ? (dirSizes.size(of: i.url) ?? -1) : i.size }
        return items.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }   // dirs first, like mc
            var r: ComparisonResult
            switch spec.column {
            case .name: r = nameCompare(a.name, b.name)
            case .ext:
                r = a.ext.localizedCaseInsensitiveCompare(b.ext)
                if r == .orderedSame { r = nameCompare(a.name, b.name) }
            case .size:
                let x = size(a), y = size(b)
                r = x == y ? nameCompare(a.name, b.name) : (x < y ? .orderedAscending : .orderedDescending)
            case .modified: r = cmp(a.modified, b.modified)
            case .created: r = cmp(a.created, b.created)
            case .accessed: r = cmp(a.accessed, b.accessed)
            case .permissions: r = a.permissions == b.permissions ? .orderedSame : (a.permissions < b.permissions ? .orderedAscending : .orderedDescending)
            case .owner: r = a.owner.compare(b.owner)
            case .group: r = a.group.compare(b.group)
            case .kind: r = a.kind.localizedCaseInsensitiveCompare(b.kind)
            }
            if r == .orderedSame { r = nameCompare(a.name, b.name) }
            return spec.ascending ? r == .orderedAscending : r == .orderedDescending
        }
    }

    private static func cmp(_ a: Date?, _ b: Date?) -> ComparisonResult {
        let x = a ?? .distantPast, y = b ?? .distantPast
        return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
    }
}

extension Notification.Name {
    static let dirSizeUpdated = Notification.Name("BifoldDirSizeUpdated")
}

/// Directory sizes, computed on demand on a background queue and cached by path.
final class DirSizeCache {
    static let shared = DirSizeCache()

    private var sizes: [URL: Int64] = [:]
    private var pending: Set<URL> = []
    private let queue = OperationQueue()
    private let lock = NSLock()

    private init() { queue.maxConcurrentOperationCount = 3; queue.qualityOfService = .utility }

    func size(of url: URL) -> Int64? { lock.lock(); defer { lock.unlock() }; return sizes[url.standardizedFileURL] }
    func isPending(_ url: URL) -> Bool { lock.lock(); defer { lock.unlock() }; return pending.contains(url.standardizedFileURL) }

    func invalidate(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        let p = url.standardizedFileURL.path
        sizes = sizes.filter { !($0.key.path.hasPrefix(p + "/") || $0.key.path == p || p.hasPrefix($0.key.path + "/")) }
    }

    func compute(_ url: URL, force: Bool = false) {
        let u = url.standardizedFileURL
        lock.lock()
        if pending.contains(u) || (!force && sizes[u] != nil) { lock.unlock(); return }
        pending.insert(u)
        lock.unlock()
        queue.addOperation { [weak self] in
            let total = Self.measure(u)
            guard let self else { return }
            self.lock.lock(); self.sizes[u] = total; self.pending.remove(u); self.lock.unlock()
            DispatchQueue.main.async { NotificationCenter.default.post(name: .dirSizeUpdated, object: u) }
        }
    }

    static func measure(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: url.resolvingSymlinksInPath(), includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += Int64(v.fileSize ?? v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        return total
    }
}

/// mc-style name order: by code point, so uppercase sorts before lowercase; digit runs compare numerically.
func nameCompare(_ a: String, _ b: String) -> ComparisonResult {
    a.compare(b, options: [.numeric])
}

/// Quotes for zsh only when needed: plain names stay as they are, like mc inserts them.
func shellQuote(_ s: String) -> String {
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./_-")
    if !s.isEmpty, !s.hasPrefix("~"), !s.hasPrefix("="), s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
