import AppKit

enum Token: UInt8 { case comment, string, number, keyword, type, function, constant, directive, variable, key, tag, attribute, heading, code, link, strong, inserted, deleted }

/// Where the line before ended: inside a comment, a string that goes on, a <script>…
struct LexState: Equatable {
    enum Mode: UInt8 { case normal, comment, string, markupComment, tag, tagDouble, tagSingle, embedded, fence }
    var mode = Mode.normal
    var arg: UInt8 = 0                // index of the string rule; length of the fence
    var depth: UInt8 = 0              // nested comments; character of the fence
    var language: Int16 = -1          // the language inside <script>, <style> or a fence
    var inner = Mode.normal, innerArg: UInt8 = 0, innerDepth: UInt8 = 0
}

/// A small description of a language, enough to colour it. Everything works line by line.
final class Language {
    struct Quote { var open: [unichar], close: [unichar], escape = true, multiline = false
        init(_ o: String, _ c: String? = nil, escape: Bool = true, multiline: Bool = false) { open = Array(o.utf16); close = Array((c ?? o).utf16); self.escape = escape; self.multiline = multiline }
    }
    enum Kind { case code, markup, markdown, diff }
    let name: String
    var extensions: Set<String>, kind = Kind.code
    var files: Set<String> = [], interpreters: [String] = []
    var lineComments: [[unichar]] = [], blockOpen: [unichar] = [], blockClose: [unichar] = [], nested = false
    var quotes: [Quote] = []
    var keywords: Set<String> = [], types: Set<String> = [], constants: Set<String> = ["true", "false", "null"]
    var ignoreCase = false, upperTypes = false
    var hashDirectives = false, annotations = false, dollar = false
    var regex = false, lifetimes = false
    var keys = Keys.none
    enum Keys { case none, json, yaml, ini, css, make }

    init(_ name: String, _ ext: String) { self.name = name; extensions = Set(ext.split(separator: " ").map(String.init)) }

    fileprivate static func words(_ s: String) -> Set<String> { Set(s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)) }
}

extension Language {
    static let all: [Language] = {
        var out: [Language] = []
        func lang(_ name: String, _ ext: String, _ f: (Language) -> Void) { let l = Language(name, ext); f(l); out.append(l) }
        func cLike(_ l: Language) {
            l.lineComments = [Array("//".utf16)]; l.blockOpen = Array("/*".utf16); l.blockClose = Array("*/".utf16)
            l.quotes = [Quote("\""), Quote("'")]; l.upperTypes = true
        }
        func hash(_ l: Language) { l.lineComments = [Array("#".utf16)] }

        lang("Swift", "swift") { l in
            cLike(l); l.nested = true; l.annotations = true; l.hashDirectives = true
            l.quotes = [Quote("\"\"\"", multiline: true), Quote("\"")]
            l.keywords = words("""
                actor any as associatedtype async await break case catch class continue convenience default defer deinit didSet do dynamic else enum extension
                fallthrough fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let mutating nonisolated nonmutating open operator
                optional override postfix precedencegroup prefix private protocol public repeat required rethrows return self Self set some static struct subscript super
                switch throw throws try typealias unowned var weak where while willSet
                """)
            l.constants = ["true", "false", "nil"]
        }
        let cWords = """
            alignas alignof asm auto break case const continue default do else enum extern for goto if inline register restrict return sizeof static
            static_assert struct switch thread_local typedef typeof union volatile while
            """
        let cTypes = "bool char double float int long short signed unsigned void size_t ssize_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t intptr_t uintptr_t wchar_t FILE"
        lang("C", "c h") { l in cLike(l); l.upperTypes = false; l.hashDirectives = true; l.keywords = words(cWords); l.types = words(cTypes); l.constants = ["true", "false", "NULL", "nullptr"] }
        lang("C++", "cpp cc cxx hpp hh hxx ino metal") { l in
            cLike(l); l.hashDirectives = true; l.types = words(cTypes)
            l.keywords = words(cWords + """
                 and catch class co_await co_return co_yield concept consteval constexpr constinit decltype delete explicit export final friend import module mutable namespace new
                 noexcept not operator or override private protected public requires static_cast dynamic_cast reinterpret_cast const_cast template this throw try typeid typename using virtual
                """)
            l.constants = ["true", "false", "NULL", "nullptr"]
        }
        lang("Objective-C", "m mm") { l in
            cLike(l); l.hashDirectives = true; l.annotations = true; l.types = words(cTypes + " id BOOL instancetype SEL Class IMP")
            l.keywords = words(cWords + " self super in nonatomic strong weak copy assign readonly readwrite"); l.constants = ["YES", "NO", "nil", "NULL", "true", "false"]
        }
        lang("Java", "java") { l in
            cLike(l); l.annotations = true; l.quotes.insert(Quote("\"\"\"", multiline: true), at: 0)
            l.types = words("boolean byte char double float int long short void")
            l.keywords = words("""
                abstract assert break case catch class const continue default do else enum extends final finally for goto if implements import instanceof interface native new
                package permits private protected public record return sealed static strictfp super switch synchronized this throw throws transient try var volatile while yield
                """)
        }
        lang("Kotlin", "kt kts") { l in
            cLike(l); l.nested = true; l.annotations = true; l.quotes.insert(Quote("\"\"\"", escape: false, multiline: true), at: 0)
            l.keywords = words("""
                abstract actual annotation as break by catch class companion const constructor continue crossinline data do else enum expect external final finally for fun get
                if import in infix init inline inner interface internal is lateinit noinline object open operator out override package private protected public reified return sealed
                set super suspend tailrec this throw try typealias val var vararg when where while
                """)
        }
        lang("Groovy", "groovy gradle") { l in
            cLike(l); l.annotations = true; l.quotes = [Quote("\"\"\"", multiline: true), Quote("'''", multiline: true), Quote("\""), Quote("'")]
            l.keywords = words("abstract as assert break case catch class continue def default do else enum extends final finally for if implements import in instanceof interface new package private protected public return static super switch this throw throws trait try var while")
        }
        lang("C#", "cs csx") { l in
            cLike(l); l.hashDirectives = true; l.quotes = [Quote("\"\"\"", escape: false, multiline: true), Quote("@\"", "\"", escape: false, multiline: true), Quote("\""), Quote("'")]
            l.types = words("bool byte char decimal double dynamic float int long object sbyte short string uint ulong ushort void nint nuint")
            l.keywords = words("""
                abstract as async await base break case catch checked class const continue default delegate do else enum event explicit extern finally fixed for foreach get global goto if
                implicit in init interface internal is lock namespace new operator out override params partial private protected public readonly record ref required return sealed set sizeof
                stackalloc static struct switch this throw try typeof unchecked unsafe using value var virtual volatile when where while with yield
                """)
        }
        let js = """
            async await break case catch class const continue debugger default delete do else export extends finally for from function get if import in instanceof let new of
            return set static super switch this throw try typeof var void while with yield
            """
        lang("JavaScript", "js mjs cjs jsx") { l in
            cLike(l); l.regex = true; l.annotations = true; l.quotes.append(Quote("`", multiline: true)); l.keywords = words(js); l.interpreters = ["node", "deno", "bun"]
            l.constants = ["true", "false", "null", "undefined", "NaN", "Infinity"]
        }
        lang("TypeScript", "ts tsx mts cts") { l in
            cLike(l); l.regex = true; l.annotations = true; l.quotes.append(Quote("`", multiline: true))
            l.keywords = words(js + " abstract as asserts declare enum implements infer interface is keyof namespace override private protected public readonly satisfies type")
            l.types = words("any bigint boolean never number object string symbol unknown"); l.constants = ["true", "false", "null", "undefined", "NaN", "Infinity"]
        }
        lang("JSON", "json jsonc json5 geojson ipynb webmanifest resolved") { l in cLike(l); l.upperTypes = false; l.keys = .json; l.files = [".prettierrc", ".eslintrc", ".babelrc"] }
        lang("Python", "py pyw pyi") { l in
            hash(l); l.annotations = true; l.upperTypes = true; l.interpreters = ["python"]
            l.quotes = [Quote("\"\"\"", multiline: true), Quote("'''", multiline: true), Quote("\""), Quote("'")]
            l.keywords = words("and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return self try while with yield")
            l.types = words("bool bytes dict float frozenset int list object set str tuple"); l.constants = ["True", "False", "None"]
        }
        lang("Ruby", "rb rake gemspec ru podspec") { l in
            hash(l); l.upperTypes = true; l.dollar = true; l.annotations = true; l.interpreters = ["ruby"]; l.files = ["gemfile", "rakefile", "podfile", "fastfile", "brewfile"]; l.quotes = [Quote("\""), Quote("'")]
            l.keywords = words("alias and begin break case class def defined do else elsif end ensure extend for if in include module next not or private protected public raise redo require require_relative rescue retry return self super then undef unless until when while yield attr_accessor attr_reader attr_writer")
            l.constants = ["true", "false", "nil"]
        }
        lang("Go", "go") { l in
            cLike(l); l.quotes.append(Quote("`", escape: false, multiline: true))
            l.keywords = words("break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var")
            l.types = words("any bool byte comparable complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr"); l.constants = ["true", "false", "nil", "iota"]
        }
        lang("Rust", "rs") { l in
            cLike(l); l.nested = true; l.lifetimes = true; l.quotes = [Quote("r#\"", "\"#", escape: false, multiline: true), Quote("\"", multiline: true)]
            l.keywords = words("as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type union unsafe use where while yield")
            l.types = words("bool char f32 f64 i8 i16 i32 i64 i128 isize str u8 u16 u32 u64 u128 usize"); l.constants = ["true", "false"]
        }
        lang("PHP", "php phtml") { l in
            cLike(l); l.lineComments.append(Array("#".utf16)); l.dollar = true; l.ignoreCase = true; l.interpreters = ["php"]; l.quotes = [Quote("\"", multiline: true), Quote("'", multiline: true)]
            l.keywords = words("abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enum extends final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new or print private protected public readonly require require_once return static switch this throw trait try unset use var while xor yield")
        }
        lang("Shell", "sh bash zsh ksh fish command env envrc") { l in
            hash(l); l.dollar = true; l.interpreters = ["sh", "bash", "zsh", "ksh", "dash", "fish"]
            l.files = [".bashrc", ".bash_profile", ".zshrc", ".zprofile", ".zshenv", ".profile", ".envrc", ".env", "pkgbuild"]
            l.quotes = [Quote("\"", multiline: true), Quote("'", escape: false, multiline: true), Quote("`", multiline: true)]
            l.keywords = words("alias break case cd continue declare do done echo elif else esac eval exec exit export fi for function if in local read readonly return select set shift source then trap typeset unset until while"); l.constants = ["true", "false"]
        }
        lang("SQL", "sql ddl psql") { l in
            l.lineComments = [Array("--".utf16)]; l.blockOpen = Array("/*".utf16); l.blockClose = Array("*/".utf16); l.ignoreCase = true
            l.quotes = [Quote("'", escape: false, multiline: true), Quote("\"", escape: false)]
            l.keywords = words("""
                add all alter and as asc begin between by cascade case check column commit constraint create cross database default delete desc distinct drop else end except exists explain
                foreign from full function grant group having if in index inner insert intersect into is join key left like limit not null on or order outer over partition primary procedure
                references replace returning returns revoke right rollback schema select set table then to transaction trigger truncate union unique update using values view when where with
                """)
            l.types = words("bigint blob boolean bool bytea char date decimal double float int integer interval json jsonb numeric real serial smallint text time timestamp timestamptz uuid varchar"); l.constants = ["true", "false"]
        }
        lang("YAML", "yml yaml") { l in hash(l); l.keys = .yaml; l.quotes = [Quote("\""), Quote("'", escape: false)]; l.constants = ["true", "false", "null", "yes", "no", "on", "off"]; l.files = [".clang-format"] }
        lang("TOML", "toml") { l in hash(l); l.keys = .ini; l.files = ["cargo.lock", "poetry.lock"]; l.quotes = [Quote("\"\"\"", multiline: true), Quote("'''", escape: false, multiline: true), Quote("\""), Quote("'", escape: false)]; l.constants = ["true", "false"] }
        lang("INI", "ini cfg conf properties editorconfig gitconfig strings desktop service") { l in
            l.lineComments = [Array("#".utf16), Array(";".utf16)]; l.keys = .ini; l.quotes = [Quote("\"")]; l.files = [".gitconfig", ".editorconfig", ".npmrc", ".gitmodules", "config"]; l.constants = ["true", "false", "yes", "no", "on", "off"]
        }
        lang("CSS", "css scss sass less") { l in
            l.lineComments = []; l.blockOpen = Array("/*".utf16); l.blockClose = Array("*/".utf16); l.quotes = [Quote("\""), Quote("'")]; l.keys = .css; l.constants = ["inherit", "initial", "none", "auto", "unset", "important"]
        }
        lang("Makefile", "mk mak") { l in hash(l); l.dollar = true; l.keys = .make; l.files = ["makefile", "gnumakefile"]; l.quotes = [Quote("\""), Quote("'")]; l.keywords = words("define else endef endif export ifdef ifeq ifndef ifneq include override unexport vpath"); l.constants = [] }
        lang("Dockerfile", "dockerfile") { l in
            hash(l); l.dollar = true; l.files = ["dockerfile", "containerfile"]; l.quotes = [Quote("\""), Quote("'")]; l.constants = []
            l.keywords = words("ADD ARG CMD COPY ENTRYPOINT ENV EXPOSE FROM AS HEALTHCHECK LABEL ONBUILD RUN SHELL STOPSIGNAL USER VOLUME WORKDIR")
        }
        lang("Lua", "lua") { l in
            l.lineComments = [Array("--".utf16)]; l.blockOpen = Array("--[[".utf16); l.blockClose = Array("]]".utf16); l.quotes = [Quote("[[", "]]", escape: false, multiline: true), Quote("\""), Quote("'")]; l.interpreters = ["lua"]
            l.keywords = words("and break do else elseif end for function goto if in local not or repeat return then until while"); l.constants = ["true", "false", "nil"]
        }
        lang("Perl", "pl pm t") { l in
            hash(l); l.dollar = true; l.interpreters = ["perl"]; l.quotes = [Quote("\""), Quote("'")]; l.constants = ["undef"]
            l.keywords = words("and cmp die do each else elsif eq for foreach ge gt if keys last le local lt my ne next no not or our package print push qw redo ref require return shift sub unless until use warn while")
        }
        lang("R", "r rmd") { l in hash(l); l.quotes = [Quote("\"", multiline: true), Quote("'", multiline: true)]; l.keywords = words("break else for function if in library next repeat return while"); l.constants = ["TRUE", "FALSE", "NULL", "NA", "NaN", "Inf"] }
        lang("Terraform", "tf tfvars hcl") { l in cLike(l); l.lineComments.append(Array("#".utf16)); l.upperTypes = false; l.quotes = [Quote("\"")]; l.keywords = words("data for if in locals module output provider resource terraform variable"); l.types = words("any bool list map number object set string") }
        lang("Nix", "nix") { l in hash(l); l.blockOpen = Array("/*".utf16); l.blockClose = Array("*/".utf16); l.quotes = [Quote("''", escape: false, multiline: true), Quote("\"", multiline: true)]; l.keywords = words("assert else if in inherit let rec then with") }
        lang("Diff", "diff patch") { $0.kind = .diff }
        lang("HTML", "html htm xhtml vue svelte hbs ejs") { $0.kind = .markup }
        lang("XML", "xml plist svg xsd xsl xslt storyboard xib rss atom csproj props targets entitlements xaml fxml pom kml gpx") { $0.kind = .markup }
        lang("Markdown", "md markdown mdown mkd mdx mdc") { $0.kind = .markdown }
        return out
    }()

    static func named(_ n: String) -> Int16 {
        let k = n.lowercased()
        if k == "shell-session" || k == "console" { return named("sh") }
        if k == "golang" { return named("go") }
        if k == "objc" { return named("m") }
        return Int16(all.firstIndex { $0.name.lowercased() == k || $0.extensions.contains(k) } ?? -1)
    }

    static func of(_ u: URL, firstLine: String) -> Language? {
        let n = u.lastPathComponent.lowercased(), e = u.pathExtension.lowercased()
        if let l = all.first(where: { $0.files.contains(n) }) { return l }
        if let l = all.first(where: { !e.isEmpty && $0.extensions.contains(e) }) { return l }
        if n.hasPrefix("dockerfile") || n.hasPrefix(".env") || n.hasPrefix("makefile") { return all.first { l in l.files.contains { n.hasPrefix($0) } } }
        if firstLine.hasPrefix("#!") {
            let words = firstLine.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "/" }).map(String.init)
            return all.first { l in l.interpreters.contains { i in words.contains { $0 == i || ($0.hasPrefix(i) && $0.dropFirst(i.count).allSatisfy { $0.isNumber || $0 == "." }) } } }
        }
        if firstLine.hasPrefix("<?xml") { return all.first { $0.name == "XML" } }
        if firstLine.lowercased().hasPrefix("<!doctype html") { return all.first { $0.name == "HTML" } }
        return nil
    }
}

// MARK: - Lexer

private extension unichar {
    var isSpace: Bool { self == 32 || self == 9 || self == 13 }
    var isDigit: Bool { self >= 48 && self <= 57 }
    var isLetter: Bool { (self >= 65 && self <= 90) || (self >= 97 && self <= 122) || self == 95 || self > 127 }
    var isWord: Bool { isLetter || isDigit }
    var isHex: Bool { isDigit || (self >= 65 && self <= 70) || (self >= 97 && self <= 102) }
}
private func ch(_ s: Unicode.Scalar) -> unichar { unichar(s.value) }

/// Colours one line; `emit` gets the start, the end and the kind of each piece.
struct LineLexer {
    let s: UnsafeBufferPointer<unichar>
    let emit: (Int, Int, Token) -> Void

    private func at(_ i: Int, _ p: [unichar]) -> Bool {
        guard !p.isEmpty, i + p.count <= s.count else { return false }
        for k in 0..<p.count where s[i + k] != p[k] { return false }
        return true
    }
    private func find(_ p: [unichar], from i: Int) -> Int? {
        var k = i
        while k + p.count <= s.count { if at(k, p) { return k }; k += 1 }
        return nil
    }
    private func word(_ a: Int, _ b: Int) -> String { String(decoding: UnsafeBufferPointer(rebasing: s[a..<b]), as: UTF16.self) }
    private func skipSpaces(_ i: Int) -> Int { var k = i; while k < s.count, s[k].isSpace { k += 1 }; return k }

    func run(_ l: Language, _ st: LexState) -> LexState {
        switch l.kind {
        case .code: return code(l, st, 0, s.count)
        case .markup: return markup(st)
        case .markdown: return markdown(st)
        case .diff:
            guard s.count > 0 else { return st }
            if at(0, Array("@@".utf16)) { emit(0, s.count, .directive) }
            else if at(0, Array("+++".utf16)) || at(0, Array("---".utf16)) || s[0] == ch("d") || s[0] == ch("i") { emit(0, s.count, .heading) }
            else if s[0] == ch("+") { emit(0, s.count, .inserted) } else if s[0] == ch("-") { emit(0, s.count, .deleted) }
            return st
        }
    }

    /// Source code between `from` and `end`.
    private func code(_ l: Language, _ st: LexState, _ from: Int, _ end: Int) -> LexState {
        var i = from, out = LexState()

        /// Returns false when the line ends inside.
        func comment(_ a: Int, _ depth: Int) -> Bool {
            var d = depth
            while i < end {
                if at(i, l.blockClose) { i += l.blockClose.count; d -= 1; if d == 0 { emit(a, min(i, end), .comment); return true } }
                else if l.nested, at(i, l.blockOpen) { i += l.blockOpen.count; d += 1 }
                else { i += 1 }
            }
            emit(a, end, .comment)
            out.mode = .comment; out.depth = UInt8(min(255, d))
            return false
        }
        func string(_ a: Int, _ n: Int, _ t: Token = .string) -> Bool {
            let q = l.quotes[n]
            while i < end {
                if q.escape, s[i] == ch("\\") { i += 2; continue }
                if at(i, q.close) { i += q.close.count; emit(a, min(i, end), t); return true }
                i += 1
            }
            emit(a, end, t)
            if q.multiline { out.mode = .string; out.arg = UInt8(n); return false }
            return true
        }

        if st.mode == .comment { if !comment(i, Int(st.depth)) { return out } }
        else if st.mode == .string, Int(st.arg) < l.quotes.count { if !string(i, Int(st.arg)) { return out } }
        else { i = lineStart(l, i, end) }

        var previous: unichar = 0             // last character that isn't a space
        loop: while i < end {
            let c = s[i]
            if c.isSpace { i += 1; continue }
            if at(i, l.blockOpen) { let a = i; i += l.blockOpen.count; if !comment(a, 1) { return out }; continue }
            for lc in l.lineComments where at(i, lc) && (lc.count > 1 || i == from || s[i - 1].isSpace || l.kind == .code && l.keys == .none && !l.dollar) {
                emit(i, end, .comment); return out
            }
            for (n, q) in l.quotes.enumerated() where at(i, q.open) && !(q.open.count > 1 && q.open[0] == ch("r") && i > from && s[i - 1].isWord) {
                let a = i
                i += q.open.count
                if l.keys == .json {          // a string before a colon is a key
                    var k = i; while k < end, s[k] != q.close[0] { k += s[k] == ch("\\") ? 2 : 1 }
                    let after = skipSpaces(min(k + 1, end))
                    if after < end, s[after] == ch(":") { _ = string(a, n, .key); previous = 34; continue loop }
                }
                if !string(a, n) { return out }
                previous = 34
                continue loop
            }
            if l.lifetimes, c == ch("'") {     // 'a' is a character, 'a a lifetime
                if i + 2 < end, s[i + 1] == ch("\\"), let e = find([ch("'")], from: i + 3) { emit(i, min(e + 1, end), .string); i = e + 1 }
                else if i + 2 < end, s[i + 2] == ch("'") { emit(i, i + 3, .string); i += 3 }
                else { let a = i; i += 1; while i < end, s[i].isWord { i += 1 }; emit(a, i, .variable) }
                previous = c; continue
            }
            if l.regex, c == ch("/"), previous == 0 || "(,=:[!&|?{};+".utf16.contains(previous) {
                var k = i + 1, set = false
                while k < end, set || s[k] != ch("/") {
                    if s[k] == ch("\\") { k += 1 } else if s[k] == ch("[") { set = true } else if s[k] == ch("]") { set = false }
                    k += 1
                }
                if k < end, k > i + 1 {
                    k += 1; while k < end, s[k].isLetter { k += 1 }
                    emit(i, k, .string); i = k; previous = 47; continue
                }
            }
            if c == ch("#"), l.hashDirectives { let a = i; i += 1; while i < end, s[i].isSpace { i += 1 }; while i < end, s[i].isWord { i += 1 }; emit(a, i, .directive); previous = c; continue }
            if c == ch("#"), l.keys == .css {
                var k = i + 1; while k < end, s[k].isHex { k += 1 }
                if [4, 5, 7, 9].contains(k - i), k == end || !(s[k].isWord || s[k] == ch("-")) { emit(i, k, .number); i = k; previous = c; continue }
            }
            if c == ch("@"), l.annotations || l.keys == .css, i + 1 < end, s[i + 1].isLetter || s[i + 1] == ch("-") {
                let a = i; i += 1; while i < end, s[i].isWord || s[i] == ch("-") && l.keys == .css { i += 1 }
                emit(a, i, .directive); previous = c; continue
            }
            if c == ch("$"), l.dollar, i + 1 < end {
                let a = i; i += 1
                if s[i] == ch("{") || (s[i] == ch("(") && l.keys == .make) { let e: unichar = s[i] == ch("{") ? ch("}") : ch(")"); while i < end, s[i] != e { i += 1 }; i = min(end, i + 1) }
                else if s[i].isLetter { while i < end, s[i].isWord { i += 1 } } else if !s[i].isSpace, s[i] != ch("("), s[i] != 34 { i += 1 }
                if i > a + 1 { emit(a, i, .variable) }
                previous = c; continue
            }
            if c.isDigit || (c == ch(".") && i + 1 < end && s[i + 1].isDigit && !previous.isWord) {
                let a = i
                i += 1
                while i < end, s[i].isWord || s[i] == ch(".") && i + 1 < end && s[i + 1].isDigit || (s[i] == ch("%") && l.keys == .css)
                        || ((s[i] == ch("+") || s[i] == ch("-")) && (s[i - 1] | 32) == ch("e") && !(a + 1 < end && (s[a + 1] | 32) == ch("x"))) { i += 1 }
                emit(a, i, .number); previous = 48; continue
            }
            if c.isLetter || (l.keys == .css && c == ch("-")) {
                let a = i
                i += 1
                while i < end, s[i].isWord || (s[i] == ch("-") && l.keys == .css) { i += 1 }
                let w = word(a, i), k = l.ignoreCase ? w.lowercased() : w
                let next = skipSpaces(i)
                let afterDot = previous == ch(".") && l.keys == .none
                if l.keys == .css {
                    if next < end, s[next] == ch(":"), find([ch("{")], from: next) == nil { emit(a, i, .key) }
                    else if l.constants.contains(k) { emit(a, i, .constant) }
                    else if i < end, s[i] == ch("(") { emit(a, i, .function) }
                    else if previous == ch(".") || previous == ch("#") { emit(a, i, .type) }
                }
                else if l.constants.contains(k) && !afterDot { emit(a, i, .constant) }
                else if l.keywords.contains(k) && !afterDot { emit(a, i, .keyword) }
                else if l.types.contains(k) { emit(a, i, .type) }
                else if l.keys == .none, i < end, s[i] == ch("("), !(l.upperTypes && c >= 65 && c <= 90) { emit(a, i, .function) }
                else if l.upperTypes, c >= 65, c <= 90 { emit(a, i, .type) }
                previous = 97; continue
            }
            previous = c
            i += 1
        }
        return out
    }

    /// `key: value`, `key = value`, `[section]` and `target:` at the start of a line.
    private func lineStart(_ l: Language, _ from: Int, _ end: Int) -> Int {
        var i = skipSpaces(from)
        guard i < end else { return i }
        switch l.keys {
        case .yaml:
            while i + 1 < end, s[i] == ch("-"), s[i + 1].isSpace { i = skipSpaces(i + 1) }
            guard i < end, s[i] != ch("#"), s[i] != 34, s[i] != 39, s[i] != ch("{"), s[i] != ch("[") else { return i }
            var k = i
            while k < end {
                if s[k] == ch(":"), k + 1 == end || s[k + 1].isSpace { emit(i, k, .key); return k + 1 }
                if s[k] == ch("#"), s[k - 1].isSpace { break }
                k += 1
            }
        case .ini:
            if s[i] == ch("[") { let e = find([ch("]")], from: i); if e != nil { emit(i, e! + 1, .heading); return end } }
            if l.lineComments.contains(where: { at(i, $0) }) { return i }
            if let e = find([ch("=")], from: i) { emit(i, e, .key); return e + 1 }
            if l.name == "INI", let e = find([ch(":")], from: i) { emit(i, e, .key); return e + 1 }
        case .make:
            if i == from, s[i].isLetter || s[i] == ch(".") || s[i] == ch("$") || s[i] == ch("%") {
                if let e = find([ch("=")], from: i) { var k = e; while k > i, s[k - 1].isSpace || ":?+!".utf16.contains(s[k - 1]) { k -= 1 }; emit(i, k, .key); return e + 1 }
                if let e = find([ch(":")], from: i) { emit(i, e, .function); return e + 1 }
            }
        default: break
        }
        return i
    }

    // HTML and XML
    private func markup(_ st: LexState) -> LexState {
        var i = 0, st = st
        while i < s.count || st.mode == .embedded {
            switch st.mode {
            case .markupComment:
                let e = find(Array("-->".utf16), from: i)
                emit(i, e.map { $0 + 3 } ?? s.count, .comment)
                guard let e else { return st }
                i = e + 3; st = LexState()
            case .tagDouble, .tagSingle:
                let q: unichar = st.mode == .tagDouble ? 34 : 39
                let e = find([q], from: i)
                if i < s.count { emit(i, e.map { $0 + 1 } ?? s.count, .string) }
                guard let e else { return st }
                i = e + 1; st.mode = .tag
            case .tag:
                let c = s[i]
                if c == ch(">") { emit(i, i + 1, .tag); i += 1; st.mode = st.language >= 0 ? .embedded : .normal }
                else if c == ch("/") || c == ch("?") { if i + 1 < s.count, s[i + 1] == ch(">") { st.language = -1 }; emit(i, i + 1, .tag); i += 1 }
                else if c == 34 || c == 39 {
                    if let e = find([c], from: i + 1) { emit(i, e + 1, .string); i = e + 1 } else { emit(i, s.count, .string); st.mode = c == 34 ? .tagDouble : .tagSingle; return st }
                }
                else if c.isLetter || c == ch("@") || c == ch(":") || c == ch("#") {
                    let a = i; i += 1
                    while i < s.count, s[i].isWord || s[i] == ch("-") || s[i] == ch(":") || s[i] == ch(".") || s[i] == ch("@") { i += 1 }
                    emit(a, i, .attribute)
                } else { i += 1 }
            case .embedded:
                // up to the closing tag
                var e = i, found = false
                while e + 2 < s.count { if s[e] == ch("<"), s[e + 1] == ch("/"), isClosing(e + 2) { found = true; break }; e += 1 }
                let stop = found ? e : s.count
                let inner = code(Language.all[Int(st.language)], LexState(mode: st.inner, arg: st.innerArg, depth: st.innerDepth), i, stop)
                if !found { st.inner = inner.mode; st.innerArg = inner.arg; st.innerDepth = inner.depth; return st }
                i = stop; st = LexState()
            default:
                guard let lt = (i..<s.count).first(where: { s[$0] == ch("<") || s[$0] == ch("&") }) else { return st }
                i = lt
                if s[i] == ch("&") {
                    var k = i + 1; while k < s.count, k - i < 12, s[k].isWord || s[k] == ch("#") { k += 1 }
                    if k < s.count, s[k] == ch(";") { emit(i, k + 1, .constant); i = k + 1 } else { i += 1 }
                    continue
                }
                if at(i, Array("<!--".utf16)) { st.mode = .markupComment; let a = i; if let e = find(Array("-->".utf16), from: i + 4) { emit(a, e + 3, .comment); i = e + 3; st = LexState() } else { emit(a, s.count, .comment); return st }; continue }
                var k = i + 1
                if k < s.count, s[k] == ch("/") || s[k] == ch("!") || s[k] == ch("?") { k += 1 }
                guard k < s.count, s[k].isLetter else { i += 1; continue }
                let n = k
                while k < s.count, s[k].isWord || s[k] == ch("-") || s[k] == ch(":") || s[k] == ch(".") { k += 1 }
                emit(i, k, .tag)
                st.mode = .tag; st.language = -1
                if s[i + 1].isLetter { let w = word(n, k).lowercased(); if w == "script" { st.language = Language.named("js") } else if w == "style" { st.language = Language.named("css") } }
                i = k
            }
        }
        return st
    }
    private func isClosing(_ i: Int) -> Bool {
        for w in ["script", "style"] where i + w.utf16.count <= s.count && word(i, i + w.utf16.count).lowercased() == w { return true }
        return false
    }

    private func markdown(_ st: LexState) -> LexState {
        var i = skipSpaces(0), st = st
        if st.mode == .fence {
            let c = unichar(st.depth)
            var k = i; while k < s.count, s[k] == c { k += 1 }
            if k - i >= Int(st.arg), skipSpaces(k) == s.count { emit(0, s.count, .directive); return LexState() }
            if st.language >= 0 {
                let l = Language.all[Int(st.language)]
                if l.kind == .code {
                    let inner = code(l, LexState(mode: st.inner, arg: st.innerArg, depth: st.innerDepth), 0, s.count)
                    st.inner = inner.mode; st.innerArg = inner.arg; st.innerDepth = inner.depth
                } else if l.kind == .markup { _ = markup(LexState()) } else if l.kind == .diff { _ = run(l, LexState()) }
            } else { emit(0, s.count, .code) }
            return st
        }
        if st.mode == .markupComment { return markup(st) }
        guard i < s.count else { return st }
        if at(i, Array("<!--".utf16)) { return markup(st) }
        while i < s.count, s[i] == ch(">") { emit(i, i + 1, .directive); i = skipSpaces(i + 1) }
        guard i < s.count else { return st }
        let c = s[i]
        if c == ch("`") || c == ch("~") {
            var k = i; while k < s.count, s[k] == c { k += 1 }
            if k - i >= 3, c == ch("~") || find([c], from: k) == nil {
                emit(i, s.count, .directive)
                let a = skipSpaces(k); var b = a
                while b < s.count, !s[b].isSpace, s[b] != ch("{"), s[b] != ch(",") { b += 1 }
                var out = LexState(mode: .fence, arg: UInt8(min(255, k - i)), depth: UInt8(c))
                out.language = b > a ? Language.named(word(a, b)) : -1
                return out
            }
        }
        if c == ch("#") {
            var k = i; while k < s.count, s[k] == c { k += 1 }
            if k - i <= 6, k == s.count || s[k].isSpace { emit(i, s.count, .heading); return st }
        }
        if "-*_=".utf16.contains(c), s.count - i >= 3, (i..<s.count).allSatisfy({ s[$0] == c || s[$0].isSpace }) { emit(i, s.count, .directive); return st }
        if "-*+".utf16.contains(c), i + 1 < s.count, s[i + 1].isSpace {
            emit(i, i + 1, .keyword); i = skipSpaces(i + 1)
            if i + 2 < s.count, s[i] == ch("["), s[i + 2] == ch("]") { emit(i, i + 3, .keyword); i += 3 }
        } else if c.isDigit {
            var k = i; while k < s.count, s[k].isDigit { k += 1 }
            if k + 1 < s.count, s[k] == ch(".") || s[k] == ch(")"), s[k + 1].isSpace { emit(i, k + 1, .keyword); i = k + 1 }
        }
        while i < s.count {
            let c = s[i]
            if c == ch("\\") { i += 2; continue }
            if c == ch("`") {
                var k = i; while k < s.count, s[k] == c { k += 1 }
                let n = k - i
                if let e = find(Array(repeating: c, count: n), from: k) { emit(i, e + n, .code); i = e + n } else { i = k }
                continue
            }
            if c == ch("*") || c == ch("_") || (c == ch("~") && i + 1 < s.count && s[i + 1] == c) {
                var k = i; while k < s.count, s[k] == c, k - i < 3 { k += 1 }
                let n = k - i
                if k < s.count, !s[k].isSpace, c != ch("_") || i == 0 || !s[i - 1].isWord, let e = find(Array(repeating: c, count: n), from: k + 1), !s[e - 1].isSpace { emit(i, e + n, .strong); i = e + n } else { i = k }
                continue
            }
            if c == ch("["), let e = find([ch("]")], from: i) {
                if e + 1 < s.count, s[e + 1] == ch("(") || s[e + 1] == ch("["), let f = find([s[e + 1] == ch("(") ? ch(")") : ch("]")], from: e + 2) {
                    emit(i, e + 1, .link); emit(e + 1, f + 1, .string); i = f + 1; continue
                }
                if e + 1 < s.count, s[e + 1] == ch(":") { emit(i, e + 1, .link); emit(e + 2, s.count, .string); return st }
            }
            if c == ch("<"), i + 1 < s.count, s[i + 1].isLetter || s[i + 1] == ch("/"), let e = find([ch(">")], from: i) { emit(i, e + 1, .tag); i = e + 1; continue }
            if c == ch("h"), at(i, Array("http://".utf16)) || at(i, Array("https://".utf16)) { let a = i; while i < s.count, !s[i].isSpace, s[i] != ch(")"), s[i] != ch(">") { i += 1 }; emit(a, i, .link); continue }
            i += 1
        }
        return st
    }
}

// MARK: - Lines and colours of a text view

/// Keeps the starts of the lines and the lexer's state at each of them, and colours the lines that are on screen.
final class Highlighter: NSObject, NSTextStorageDelegate {
    private(set) var starts = [0]
    private var states: [LexState] = [LexState()]
    private var valid = 1                 // states[..<valid] are right
    private var known = 1, editedTo = 0   // after an edit: the old states up to `known` come true again once one past `editedTo` agrees
    var language: Language? { didSet { valid = 1; known = 1; editedTo = 0 } }
    private let layout: NSLayoutManager, storage: NSTextStorage
    /// Longer lines (minified code) stay plain: colouring them at every key would be slow.
    static let longestLine = 20000

    init(_ storage: NSTextStorage, _ layout: NSLayoutManager) {
        self.storage = storage; self.layout = layout
        super.init()
        storage.delegate = self
    }

    func line(at location: Int) -> Int {
        var lo = 0, hi = starts.count
        while hi - lo > 1 { let m = (lo + hi) / 2; if starts[m] <= location { lo = m } else { hi = m } }
        return lo
    }
    /// Without the line end.
    func range(_ line: Int) -> NSRange {
        let a = starts[line], b = line + 1 < starts.count ? starts[line + 1] - 1 : storage.length
        return NSRange(location: a, length: max(0, b - a))
    }

    func textStorage(_ ts: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        let first = line(at: range.location), last = line(at: max(range.location, NSMaxRange(range) - delta))
        var new: [Int] = []
        let text = ts.mutableString
        var buf = [unichar](repeating: 0, count: 16384), p = range.location
        while p < NSMaxRange(range) {
            let n = min(buf.count, NSMaxRange(range) - p)
            text.getCharacters(&buf, range: NSRange(location: p, length: n))
            for i in 0..<n where buf[i] == 10 { new.append(p + i + 1) }
            p += n
        }
        if delta != 0, last + 1 < starts.count { for i in (last + 1)..<starts.count { starts[i] += delta } }
        starts.replaceSubrange((first + 1)..<(last + 1), with: new)
        states.replaceSubrange((first + 1)..<(last + 1), with: [LexState](repeating: LexState(), count: new.count))
        let shift = new.count - (last - first)
        known = max(valid, known) + shift
        editedTo = max(first + new.count, editedTo > last ? editedTo + shift : 0)
        valid = min(valid, first + 1)
        known = max(valid, min(known, starts.count))
    }

    private func lex(_ n: Int, _ l: Language, emit: (Int, Int, Token) -> Void) -> LexState {
        let r = range(n)
        guard r.length <= Self.longestLine else { return states[n] }
        var buf = [unichar](repeating: 0, count: r.length)
        storage.mutableString.getCharacters(&buf, range: r)
        return buf.withUnsafeBufferPointer { b in withoutActuallyEscaping(emit) { LineLexer(s: b, emit: $0).run(l, states[n]) } }
    }

    private func settle(upTo n: Int) {
        guard let l = language else { return }
        while valid <= min(n, starts.count - 1) {
            let s = lex(valid - 1, l) { _, _, _ in }
            if valid > editedTo, valid < known, states[valid] == s { valid = known; editedTo = 0 } else { states[valid] = s; valid += 1 }
        }
        known = max(known, valid)
    }

    func colour(_ chars: NSRange, with colors: [Token: NSColor]) {
        guard let l = language, storage.length > 0 else { return }
        let a = max(0, line(at: chars.location) - 5), b = min(starts.count - 1, line(at: NSMaxRange(chars)) + 5)
        settle(upTo: b)
        let all = NSRange(location: starts[a], length: NSMaxRange(range(b)) - starts[a])
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        for n in a...b {
            let r = range(n)
            _ = lex(n, l) { x, y, t in
                let y = min(y, r.length)
                if x < y, let c = colors[t] { layout.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: NSRange(location: r.location + x, length: y - x)) }
            }
        }
    }

    /// The pieces of a line, for tests.
    func describe(_ n: Int) -> String {
        guard let l = language else { return "" }
        settle(upTo: n)
        let r = range(n), text = storage.mutableString
        var out: [String] = []
        _ = lex(n, l) { x, y, t in out.append("\(t):\(text.substring(with: NSRange(location: r.location + x, length: min(y, r.length) - x)))") }
        return out.joined(separator: " | ")
    }
}

extension Palette {
    /// The panels' font when it is monospaced, which a skin doesn't have to respect. Without ligatures: every character shows as it is.
    func editorFont(_ size: CGFloat) -> NSFont {
        let f = monospaced(size)
        let off = [[NSFontDescriptor.FeatureKey.typeIdentifier: kContextualAlternatesType, .selectorIdentifier: kContextualAlternatesOffSelector],
                   [NSFontDescriptor.FeatureKey.typeIdentifier: kLigaturesType, .selectorIdentifier: kCommonLigaturesOffSelector]]
        return NSFont(descriptor: f.fontDescriptor.addingAttributes([.featureSettings: off]), size: size) ?? f
    }
    private func monospaced(_ size: CGFloat) -> NSFont {
        let f = NSFont(descriptor: panelFont.fontDescriptor, size: size) ?? panelFont
        return f.isFixedPitch || f.maximumAdvancement.width == f.advancement(forGlyph: f.glyph(withName: "i")).width ? f : Fonts.preferredMono(size: size)
    }

    /// Syntax colours from the skin's 16 terminal colours, moved away from the panel's background until they read well on it.
    var syntax: [Token: NSColor] {
        let dark = panelBackground.luminance < 0.4
        func a(_ i: Int) -> NSColor { readable(ansi[dark ? i + 8 : i], 4.5) }
        let red = a(1), green = a(2), yellow = a(3), blue = a(4), magenta = a(5), cyan = a(6)
        return [.comment: readable(hiddenText, 3.4), .string: green, .number: yellow, .constant: yellow, .keyword: magenta, .type: cyan, .function: blue,
                .directive: red, .variable: cyan, .key: blue, .tag: blue, .attribute: yellow, .heading: readable(directoryText.isClose(panelText) ? markedText : directoryText, 4.5),
                .code: green, .link: blue, .strong: yellow, .inserted: green, .deleted: red]
    }

    private func readable(_ c: NSColor, _ want: CGFloat) -> NSColor {
        func linear(_ c: NSColor) -> CGFloat {
            let s = c.usingColorSpace(.sRGB) ?? c
            func f(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(s.redComponent) + 0.7152 * f(s.greenComponent) + 0.0722 * f(s.blueComponent)
        }
        let bg = linear(panelBackground), towards: NSColor = bg < 0.18 ? .white : .black
        // against a mid-tone background even white is not far enough: ask for less there, or every colour would end up white
        let want = min(want, 0.68 * (bg < 0.18 ? 1.05 / (bg + 0.05) : (bg + 0.05) / 0.05))
        for i in 0...20 {
            let m = c.mixed(with: towards, CGFloat(i) / 20), l = linear(m)
            if (max(l, bg) + 0.05) / (min(l, bg) + 0.05) >= want { return m }
        }
        return panelText
    }
}

private extension NSColor {
    func isClose(_ o: NSColor) -> Bool {
        let a = usingColorSpace(.sRGB) ?? self, b = o.usingColorSpace(.sRGB) ?? o
        return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) < 0.3
    }
}
