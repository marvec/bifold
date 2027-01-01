import AppKit
import WebKit
import UniformTypeIdentifiers
import cmark_gfm
import cmark_gfm_extensions

enum Markdown {
    /// GitHub's flavour: tables, task lists, strikethrough, footnotes, bare links. Blocks carry their line numbers for scrolling.
    static func html(_ s: String) -> String {
        cmark_gfm_core_extensions_ensure_registered()
        let options = CMARK_OPT_UNSAFE | CMARK_OPT_SOURCEPOS | CMARK_OPT_FOOTNOTES        // "unsafe" lets HTML through; the preview runs no scripts
        guard let parser = cmark_parser_new(options) else { return "" }
        defer { cmark_parser_free(parser) }
        for e in ["table", "strikethrough", "autolink", "tasklist", "tagfilter"] {
            if let x = cmark_find_syntax_extension(e) { cmark_parser_attach_syntax_extension(parser, x) }
        }
        var body = s
        // YAML front matter is no text; blank lines keep the numbering
        if s.hasPrefix("---\n"), let end = s.range(of: "\n---\n", range: s.index(s.startIndex, offsetBy: 3)..<s.endIndex) {
            body = String(repeating: "\n", count: s[..<end.upperBound].filter { $0 == "\n" }.count) + s[end.upperBound...]
        }
        body.withCString { cmark_parser_feed(parser, $0, strlen($0)) }
        guard let doc = cmark_parser_finish(parser) else { return "" }
        defer { cmark_node_free(doc) }
        guard let out = cmark_render_html(doc, options, cmark_parser_get_syntax_extensions(parser)) else { return "" }
        defer { free(out) }
        return String(cString: out)
    }

    static func page(_ body: String) -> String {
        let p = ThemeManager.shared.palette
        func c(_ x: NSColor) -> String { x.hexString }
        let soft = c(p.panelBackground.mixed(with: p.panelText, 0.08)), line = c(p.panelBackground.mixed(with: p.panelText, 0.22))
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><style>
        :root { color-scheme: \(p.skin.isDark ? "dark" : "light") }
        body { font: 15px/1.6 -apple-system, sans-serif; color: \(c(p.panelText)); background: \(c(p.panelBackground)); margin: 0; padding: 20px 28px 60px; max-width: 860px; overflow-wrap: break-word }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.4em 0 .6em } h1 { font-size: 1.9em } h2 { font-size: 1.45em } h3 { font-size: 1.2em }
        h1, h2 { border-bottom: 1px solid \(line); padding-bottom: .25em } body > :first-child { margin-top: 0 }
        a { color: \(c(p.syntax[.link] ?? p.accent)) } img { max-width: 100% } hr { border: 0; border-top: 1px solid \(line); margin: 1.6em 0 }
        code { font: 0.88em ui-monospace, Menlo, monospace; background: \(soft); padding: .15em .35em; border-radius: 4px }
        pre { background: \(soft); padding: 12px 14px; border-radius: 6px; overflow-x: auto; line-height: 1.45 } pre code { background: none; padding: 0 }
        blockquote { margin: 0 0 1em; padding: 0 1em; border-left: 4px solid \(line); opacity: .8 }
        table { border-collapse: collapse; display: block; overflow-x: auto; margin: 0 0 1em } th, td { border: 1px solid \(line); padding: 5px 12px } th { background: \(soft) }
        li:has(> input[type=checkbox]) { list-style: none } li > input[type=checkbox] { margin: 0 .5em 0 -1.4em }
        </style></head><body>\(body)</body></html>
        """
    }
}

/// Shows the Markdown or HTML being edited, beside it. Pages run no scripts, so a file from anywhere can be looked at:
/// what it could do is load pictures and styles.
final class SidePreview: NSView, WKNavigationDelegate, WKURLSchemeHandler {
    enum Kind { case markdown, html }
    private static let scheme = "bifold-preview"

    private var web: WKWebView!
    private let file: URL
    let kind: Kind
    private var source = ""
    private var loaded = false, loading = false, again = false
    private var running = Set<ObjectIdentifier>()
    private var line = 0.0, share = 0.0
    private var themeObserver: NSObjectProtocol?
    /// A click on a link to a local file.
    var onOpen: ((URL) -> Void)?

    static func kind(of u: URL, _ l: Language?) -> Kind? {
        if l?.name == "Markdown" { return .markdown }
        return l?.name == "HTML" && !["vue", "svelte", "hbs", "ejs"].contains(u.pathExtension.lowercased()) ? .html : nil
    }

    init(_ u: URL, _ k: Kind) {
        file = u; kind = k
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.websiteDataStore = .nonPersistent()
        c.setURLSchemeHandler(self, forURLScheme: Self.scheme)
        web = WKWebView(frame: bounds, configuration: c)
        web.navigationDelegate = self
        web.autoresizingMask = [.width, .height]
        web.underPageBackgroundColor = k == .markdown ? ThemeManager.shared.palette.panelBackground : .white
        web.setAccessibilityLabel("Preview")
        addSubview(web)
        themeObserver = NotificationCenter.default.addObserver(forName: .themeChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.kind == .markdown else { return }
            self.web.underPageBackgroundColor = ThemeManager.shared.palette.panelBackground
            self.load()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let t = themeObserver { NotificationCenter.default.removeObserver(t) } }

    private var address: URL {
        var c = URLComponents(); c.scheme = Self.scheme; c.host = "file"; c.path = file.path
        return c.url!
    }

    func show(_ s: String) {
        guard s != source || !loaded else { return }
        source = s
        // Markdown changes in place: no flicker, and it stays where it was scrolled
        guard kind == .markdown, loaded, !loading else { load(); return }
        web.callAsyncJavaScript("document.body.innerHTML = html;" + Self.anchors, arguments: ["html": Markdown.html(s)], in: nil, in: .defaultClient) { [weak self] _ in self?.scroll() }
    }

    private func load() {
        if loading { again = true; return }
        loading = true
        web.load(URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    /// Headings get the names GitHub gives them, so links inside the document work.
    private static let anchors = """
        const seen = {};
        document.querySelectorAll('h1,h2,h3,h4,h5,h6').forEach(h => {
          const s = h.textContent.trim().toLowerCase().replace(/[^\\p{L}\\p{N}\\s_-]/gu, '').replace(/\\s/g, '-');
          seen[s] = (seen[s] ?? -1) + 1; if (!h.id) h.id = seen[s] ? s + '-' + seen[s] : s;
        });
        """

    // MARK: Scrolling with the text

    /// The line at the top of the editor (from 0), and how far through the text it is (0…1).
    func follow(line l: Double, share s: Double) { line = l; share = s; scroll() }
    private func scroll() {
        guard loaded, !loading else { return }
        let js = kind == .html ? "scrollTo(0, share * (document.documentElement.scrollHeight - innerHeight));" : """
            if (share <= 0) { scrollTo(0, 0); return; }
            if (share >= 1) { scrollTo(0, document.documentElement.scrollHeight); return; }
            let a = [0, 0], b = null;
            for (const e of document.querySelectorAll('[data-sourcepos]')) {
              const n = parseInt(e.dataset.sourcepos), y = e.getBoundingClientRect().top + scrollY;
              if (n <= line) { if (n >= a[0]) a = [n, y]; } else { b = [n, y]; break; }
            }
            if (!b) b = [line + 1, document.documentElement.scrollHeight];
            scrollTo(0, a[1] + (b[1] - a[1]) * (line - a[0]) / Math.max(1, b[0] - a[0]) - 16);
            """
        web.callAsyncJavaScript(js, arguments: ["line": line + 1, "share": share], in: nil, in: .defaultClient, completionHandler: nil)
    }

    /// For tests: what the page says.
    func evaluate(_ js: String, _ done: @escaping (String) -> Void) {
        web.callAsyncJavaScript(js, arguments: [:], in: nil, in: .defaultClient) { r in
            switch r { case .success(let v): done("\(v)"); case .failure(let e): done("error: \(e)") }
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = a.request.url else { return decisionHandler(.cancel) }
        func sameFile(_ u: URL) -> Bool { u.scheme == Self.scheme && u.path == file.path }
        if a.navigationType == .linkActivated {
            if sameFile(u) { return decisionHandler(u.fragment != nil ? .allow : .cancel) }        // a place in this document
            decisionHandler(.cancel)
            if u.scheme == Self.scheme { onOpen?(URL(fileURLWithPath: u.path)) }
            else if ["http", "https", "mailto"].contains(u.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(u) }
            return
        }
        // nothing but the document itself may take its place (a form, a redirect)
        if a.targetFrame?.isMainFrame != false { return decisionHandler(sameFile(u) && a.navigationType == .other ? .allow : .cancel) }
        decisionHandler(.allow)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        finished()
        loaded = true
        if kind == .markdown { web.callAsyncJavaScript(Self.anchors, arguments: [:], in: nil, in: .defaultClient, completionHandler: nil) }
        scroll()
    }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { finished() }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { finished() }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { loaded = false; loading = false; load() }
    private func finished() {
        loading = false
        if again { again = false; load() }
    }

    // MARK: WKURLSchemeHandler — the document as it is in the editor, and the files it refers to

    func webView(_ w: WKWebView, start t: WKURLSchemeTask) {
        guard let u = t.request.url else { return }
        func answer(_ d: Data, _ type: String) {
            t.didReceive(HTTPURLResponse(url: u, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Content-Length": "\(d.count)", "Cache-Control": "no-store"])!)
            t.didReceive(d)
            t.didFinish()
        }
        if u.path == file.path, t.request.mainDocumentURL?.path == file.path {
            answer(Data((kind == .markdown ? Markdown.page(Markdown.html(source)) : source).utf8), "text/html; charset=utf-8")
            return
        }
        let id = ObjectIdentifier(t)
        running.insert(id)
        DispatchQueue.global(qos: .userInitiated).async {
            let f = URL(fileURLWithPath: u.path)
            let regular = (try? f.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            let d = regular ? try? Data(contentsOf: f, options: .mappedIfSafe) : nil
            DispatchQueue.main.async {
                guard self.running.remove(id) != nil else { return }        // stopped meanwhile: the task must not be touched
                if let d { answer(d, UTType(filenameExtension: f.pathExtension)?.preferredMIMEType ?? "application/octet-stream") }
                else { t.didFailWithError(URLError(.fileDoesNotExist)) }
            }
        }
    }
    func webView(_ w: WKWebView, stop t: WKURLSchemeTask) { running.remove(ObjectIdentifier(t)) }
}
