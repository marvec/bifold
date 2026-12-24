import Foundation

/// mc's source mask / destination mask renaming.
///   shell patterns: `*.tgz` → `*.tar.gz`; each * ? [..] {a,b} is a group, * and ? in the destination take them in order
///   regular expressions: `^(.*)\.tgz$` → `\1.tar.gz`
///   both: \1…\9 a group, \0 the whole name, \u \l next letter upper/lower, \U \L … \E a run of letters
struct NameMask {
    struct Failure: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    let regex: NSRegularExpression
    let destination: String
    let shell: Bool

    init(source: String, destination: String, shell: Bool) throws {
        self.shell = shell
        self.destination = destination
        let src = source.isEmpty ? (shell ? "*" : "^(.*)$") : source
        do { regex = try NSRegularExpression(pattern: shell ? Self.regexFromShell(src) : src, options: [.dotMatchesLineSeparators]) }
        catch { throw Failure(shell ? "The source mask “\(src)” isn't a valid pattern" : "“\(src)” isn't a valid regular expression") }
        try check()
    }

    private func check() throws {
        var stars = 0, i = destination.startIndex
        while i < destination.endIndex {
            let c = destination[i]; i = destination.index(after: i)
            if c == "\\", i < destination.endIndex {
                if let n = destination[i].wholeNumberValue, n > regex.numberOfCaptureGroups { throw Failure("\\\(n): the source mask has only \(regex.numberOfCaptureGroups) group\(regex.numberOfCaptureGroups == 1 ? "" : "s")") }
                i = destination.index(after: i)
            } else if shell, c == "*" || c == "?" { stars += 1 }
        }
        if stars > regex.numberOfCaptureGroups { throw Failure("The destination has more wildcards than the source mask") }
    }

    static func regexFromShell(_ s: String) -> String {
        var out = "\\A", i = s.startIndex, braces = 0
        while i < s.endIndex {
            let c = s[i]; i = s.index(after: i)
            switch c {
            case "*": out += "(.*)"
            case "?": out += "(.)"
            case "[":
                // a class needs its closing bracket; a lone [ is an ordinary character
                if let end = s[i...].dropFirst().firstIndex(of: "]") {
                    var body = String(s[i..<end]).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[")
                    if body.hasPrefix("!") { body = "^" + body.dropFirst() }
                    out += "([\(body)])"; i = s.index(after: end)
                } else { out += "\\[" }
            case "{" where s[i...].contains("}"): out += "("; braces += 1
            case "}" where braces > 0: out += ")"; braces -= 1
            case "," where braces > 0: out += "|"
            case "\\" where i < s.endIndex: out += NSRegularExpression.escapedPattern(for: String(s[i])); i = s.index(after: i)
            default: out += NSRegularExpression.escapedPattern(for: String(c))
            }
        }
        return out + "\\z"
    }

    /// True when a destination name refers to parts of the source name.
    static func hasWildcards(_ s: String, shell: Bool) -> Bool {
        var esc = false
        for c in s {
            if esc { if c.isNumber || "ulUL".contains(c) { return true }; esc = false; continue }
            if c == "\\" { esc = true } else if shell, c == "*" || c == "?" { return true }
        }
        return false
    }

    static func unescape(_ s: String) -> String {
        var out = "", esc = false
        for c in s { if !esc, c == "\\" { esc = true } else { out.append(c); esc = false } }
        return esc ? out + "\\" : out
    }
    static func escape(_ s: String) -> String { s.reduce(into: "") { if "\\*?".contains($1) { $0.append("\\") }; $0.append($1) } }

    /// The new name, or nil when the name doesn't match the source mask.
    func apply(_ name: String) -> String? {
        let ns = name as NSString
        guard let m = regex.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ n: Int) -> String {
            guard n < m.numberOfRanges, m.range(at: n).location != NSNotFound else { return "" }
            return ns.substring(with: m.range(at: n))
        }
        var out = "", next = 0
        enum Case { case none, upper, lower }
        var run = Case.none, one = Case.none
        func add(_ s: String) {
            for ch in s {
                let k = one != .none ? one : run
                one = .none
                out += k == .upper ? String(ch).uppercased() : k == .lower ? String(ch).lowercased() : String(ch)
            }
        }
        var i = destination.startIndex
        while i < destination.endIndex {
            let c = destination[i]; i = destination.index(after: i)
            if c == "\\", i < destination.endIndex {
                let e = destination[i]; i = destination.index(after: i)
                switch e {
                case "u": one = .upper
                case "l": one = .lower
                case "U": run = .upper
                case "L": run = .lower
                case "E": run = .none; one = .none
                default: if let n = e.wholeNumberValue { add(group(n)) } else { add(String(e)) }
                }
            } else if shell, c == "*" || c == "?" { next += 1; add(group(next)) }
            else { add(String(c)) }
        }
        return out
    }
}

/// What "copy/move these to that" comes down to: the exact target path of every source.
struct TransferPlan {
    var items: [(src: String, dst: String)] = []
    var directory = ""
    /// The destination folder doesn't exist yet.
    var createsDirectory = false
    /// Names the source mask doesn't match.
    var unmatched = 0
    /// Moves onto themselves.
    var unchanged = 0

    /// - patterns: nil takes the destination's last component literally (rename)
    static func make(sources: [String], to text: String, mask: String = "*", patterns: Bool? = true, base: URL, move: Bool) throws -> TransferPlan {
        typealias Failure = NameMask.Failure
        guard !text.isEmpty else { throw Failure("Enter a destination") }
        var plan = TransferPlan()
        let expanded = Archives.resolve((text as NSString).expandingTildeInPath + (text.hasSuffix("/") && text.count > 1 ? "/" : ""))
        func absolute(_ p: String) -> String { URL(fileURLWithPath: p, relativeTo: base).standardizedFileURL.path }
        let shell = patterns ?? false
        let whole = absolute(expanded)
        let last = (text as NSString).lastPathComponent
        var name = "\\0"
        // "foo" → "Foo" on a case-insensitive volume finds the source itself; a rename never goes into a folder of that name
        let one = sources.count == 1 && !text.hasSuffix("/")
        if (isDirectory(whole) && !(one && (patterns == nil || sameFile(whole, sources[0])))) || text.hasSuffix("/") || last == "." || last == ".." {
            plan.directory = whole
        } else {
            let wild = patterns != nil && NameMask.hasWildcards(last, shell: shell)
            if sources.count > 1 && !wild {
                plan.directory = whole                    // several files can only go into a folder
            } else {
                let cut = expanded.range(of: "/", options: .backwards)
                plan.directory = absolute(cut.map { String(expanded[..<$0.lowerBound]) + "/" } ?? ".")
                name = patterns == nil ? NameMask.escape(last) : last
            }
        }
        var st = stat()
        if stat(plan.directory, &st) == 0 {
            if st.st_mode & S_IFMT != S_IFDIR { throw Failure("“\(plan.directory)” is not a directory") }
        } else { plan.createsDirectory = true }

        let m = try NameMask(source: mask, destination: name, shell: shell || patterns == nil)
        var seen: [String: String] = [:]
        for s in sources {
            let old = (s as NSString).lastPathComponent
            guard let new = m.apply(old) else { plan.unmatched += 1; continue }
            if new.isEmpty || new == "." || new == ".." || new.contains("/") { throw Failure("“\(old)” would get an invalid name (“\(new)”)") }
            if (new as NSString).utf8String.map({ strlen($0) }) ?? 0 > 255 { throw Failure("The new name of “\(old)” is too long") }
            if let other = seen[new] { throw Failure("“\(other)” and “\(old)” would both be named “\(new)”") }
            seen[new] = old
            var dst = plan.directory == "/" ? "/" + new : plan.directory + "/" + new
            if dst == URL(fileURLWithPath: s).standardizedFileURL.path {
                if move { plan.unchanged += 1; continue }
                dst = uniqueName(dst)                     // copying a file onto itself makes a duplicate
            }
            plan.items.append((s, dst))
        }
        if plan.items.isEmpty {
            throw Failure(plan.unmatched > 0 && plan.unchanged == 0 ? "No file matches the source mask" : "The source and the destination are the same")
        }
        return plan
    }

    static func isDirectory(_ p: String) -> Bool { var st = stat(); return stat(p, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR }

    static func sameFile(_ a: String, _ b: String) -> Bool {
        var x = stat(), y = stat()
        return lstat(a, &x) == 0 && lstat(b, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }

    /// "name copy.ext", "name copy 2.ext"…
    static func uniqueName(_ path: String) -> String {
        let dir = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent as NSString
        let ext = name.pathExtension, stem = ext.isEmpty ? name as String : name.deletingPathExtension
        var i = 1, st = stat()
        while true {
            let n = stem + (i == 1 ? " copy" : " copy \(i)") + (ext.isEmpty ? "" : "." + ext)
            let p = (dir as NSString).appendingPathComponent(n)
            if lstat(p, &st) != 0 { return p }
            i += 1
        }
    }
}
