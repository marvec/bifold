import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

protocol PanelDelegate: AnyObject {
    func panelBecameActive(_ p: PanelController)
    func panel(_ p: PanelController, didChangeDirectory url: URL)
    func panel(_ p: PanelController, handleKey e: NSEvent) -> Bool
    func panel(_ p: PanelController, showInOtherPanel url: URL)
    func panelStateChanged(_ p: PanelController)
    func panel(_ p: PanelController, contextMenuFor items: [FileItem]) -> NSMenu?
    func panelCursorChanged(_ p: PanelController)
    func panelWantsVolumes(_ p: PanelController)
}

/// Content views forward keys and focus to their panel.
protocol PanelContentView: NSView {
    var panel: PanelController? { get set }
}

/// Turns vertical wheel / trackpad scrolling into cursor moves (mc style): one notch or one row of finger travel = one row.
final class WheelCursor {
    private var acc: CGFloat = 0
    /// Returns rows to move (negative = up), or nil when the event should scroll normally (horizontal).
    func rows(for e: NSEvent, rowHeight: CGFloat) -> Int? {
        if abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) { return nil }
        if e.phase == .began { acc = 0 }
        let d: CGFloat = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / max(1, rowHeight) : e.scrollingDeltaY
        acc -= d
        let n = Int(acc.rounded(.towardZero))
        acc -= CGFloat(n)
        return n
    }
}

final class PanelTableView: NSTableView, PanelContentView {
    weak var panel: PanelController?
    private let wheel = WheelCursor()
    override func scrollWheel(with event: NSEvent) {
        guard let p = panel, let n = wheel.rows(for: event, rowHeight: rowHeight + intercellSpacing.height) else { return super.scrollWheel(with: event) }
        if n != 0 { p.moveCursor(n) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Home / End / PgUp / PgDn arrive here before keyDown
        if window?.firstResponder === self, [115, 119, 116, 121].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty, panel?.handleKey(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func drawBackground(inClipRect clipRect: NSRect) {
        super.drawBackground(inClipRect: clipRect)
        drawColumnSeparators(self, in: self, height: clipRect.height, minY: clipRect.minY)
    }
    override func keyDown(with event: NSEvent) {
        if panel?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }
    override func becomeFirstResponder() -> Bool {
        let r = super.becomeFirstResponder(); if r { panel?.didFocus() }; return r
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 && row != selectedRow { selectRowIndexes([row], byExtendingSelection: false) }
        return panel?.contextMenu()
    }
}

final class PanelOutlineView: NSOutlineView, PanelContentView {
    weak var panel: PanelController?
    private let wheel = WheelCursor()
    override func scrollWheel(with event: NSEvent) {
        guard let p = panel, let n = wheel.rows(for: event, rowHeight: rowHeight + intercellSpacing.height) else { return super.scrollWheel(with: event) }
        if n != 0 { p.moveCursor(n) }
    }
    override func keyDown(with event: NSEvent) {
        if panel?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }
    override func becomeFirstResponder() -> Bool {
        let r = super.becomeFirstResponder(); if r { panel?.didFocus() }; return r
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 && row != selectedRow { selectRowIndexes([row], byExtendingSelection: false) }
        return panel?.contextMenu()
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Home / End / PgUp / PgDn arrive here before keyDown
        if window?.firstResponder === self, [115, 119, 116, 121].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty, panel?.handleKey(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func drawBackground(inClipRect clipRect: NSRect) {
        super.drawBackground(inClipRect: clipRect)
        drawColumnSeparators(self, in: self, height: clipRect.height, minY: clipRect.minY)
    }
}

final class PanelCollectionView: NSCollectionView, PanelContentView {
    weak var panel: PanelController?
    private let wheel = WheelCursor()
    override func scrollWheel(with event: NSEvent) {
        guard let p = panel, let l = collectionViewLayout as? NSCollectionViewFlowLayout,
              let n = wheel.rows(for: event, rowHeight: l.itemSize.height + l.minimumLineSpacing) else { return super.scrollWheel(with: event) }
        let perRow = max(1, Int((bounds.width - l.sectionInset.left - l.sectionInset.right + l.minimumInteritemSpacing) / (l.itemSize.width + l.minimumInteritemSpacing)))
        if n != 0 { p.moveCursor(n * perRow) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Home / End / PgUp / PgDn arrive here before keyDown
        if window?.firstResponder === self, [115, 119, 116, 121].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty, panel?.handleKey(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if panel?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }
    override func becomeFirstResponder() -> Bool {
        let r = super.becomeFirstResponder(); if r { panel?.didFocus() }; return r
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: pt) { panel?.setCursor(ip.item) }
        return panel?.contextMenu()
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: pt) {
            if event.modifierFlags.contains(.command) { panel?.toggleMark(row: ip.item, advance: false); return }
            panel?.setCursor(ip.item)
            if event.clickCount == 2 { panel?.activateCursor() }
        }
    }
}

/// Tree mode node
final class TreeNode {
    let item: FileItem
    var children: [TreeNode]?
    weak var parent: TreeNode?
    init(_ item: FileItem, parent: TreeNode?) { self.item = item; self.parent = parent }
}

final class ThemedHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let p = ThemeManager.shared.palette
        p.headerBackground.setFill(); cellFrame.fill()
        p.border.setFill()
        NSRect(x: cellFrame.maxX - 1, y: cellFrame.minY + 3, width: 1, height: cellFrame.height - 6).fill()
        NSRect(x: cellFrame.minX, y: cellFrame.maxY - 1, width: cellFrame.width, height: 1).fill()
        drawInterior(withFrame: cellFrame, in: controlView)
    }
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let p = ThemeManager.shared.palette
        let ps = NSMutableParagraphStyle(); ps.alignment = alignment; ps.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: p.headerText, .paragraphStyle: ps]
        var r = cellFrame.insetBy(dx: 6, dy: 0)
        let s = (stringValue as NSString).size(withAttributes: attrs)
        let ascending = sortDirection(in: controlView)
        let arrow = NSSize(width: 7, height: 5), gap: CGFloat = 4
        if ascending != nil { r.size.width = max(0, r.width - arrow.width - gap) }      // a long title is cut, not the arrow
        (stringValue as NSString).draw(in: NSRect(x: r.minX, y: r.midY - s.height / 2, width: r.width, height: s.height), withAttributes: attrs)
        guard let ascending else { return }
        let x = (alignment == .right ? r.maxX : r.minX + min(ceil(s.width), r.width)) + gap
        let top = (r.midY - arrow.height / 2).rounded(), bottom = top + arrow.height        // the header is flipped
        let (tip, base) = ascending ? (top, bottom) : (bottom, top)
        let t = NSBezierPath()
        t.move(to: NSPoint(x: x, y: base)); t.line(to: NSPoint(x: x + arrow.width, y: base)); t.line(to: NSPoint(x: x + arrow.width / 2, y: tip))
        t.close()
        p.headerText.setFill(); t.fill()
    }
    /// True when the files are sorted by this column upwards, false when downwards, nil when by another column.
    private func sortDirection(in view: NSView) -> Bool? {
        guard let t = (view as? NSTableHeaderView)?.tableView, let d = t.sortDescriptors.first,
              t.tableColumns.first(where: { $0.headerCell === self })?.identifier.rawValue == d.key else { return nil }
        return d.ascending
    }
    // the arrow is part of the title above; AppKit would add its own
    override func drawSortIndicator(withFrame cellFrame: NSRect, in controlView: NSView, ascending: Bool, priority: Int) {}
}

/// Column separators (mc style), drawn with the skin's border colour.
func drawColumnSeparators(_ t: NSTableView, in view: NSView, height: CGFloat, minY: CGFloat) {
    ThemeManager.shared.palette.border.setFill()
    for i in 0..<max(0, t.numberOfColumns - 1) {
        let x = view.convert(NSPoint(x: t.rect(ofColumn: i).maxX, y: 0), from: t).x
        NSRect(x: x - 0.5, y: minY, width: 1, height: height).fill()
    }
}

final class PanelRowView: NSTableRowView {
    weak var panel: PanelController?
    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        if !isSelected, let t = superview as? NSTableView { drawColumnSeparators(t, in: self, height: bounds.height, minY: 0) }
    }
    override func drawSelection(in dirtyRect: NSRect) {
        guard let panel else { return }
        let p = ThemeManager.shared.palette
        (panel.isActive ? p.cursorBackground : p.inactiveCursorBackground).setFill()
        bounds.fill()
    }
    override var isEmphasized: Bool { get { true } set {} }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

final class GridItemView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var title = "" { didSet { needsDisplay = true } }
    var color: NSColor = .labelColor
    var isCursor = false { didSet { needsDisplay = true } }
    var isMarked = false { didSet { needsDisplay = true } }
    var panelActive = true
    var imageScale: CGFloat = 1

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let p = ThemeManager.shared.palette
        let b = bounds.insetBy(dx: 3, dy: 3)
        if isCursor {
            (panelActive ? p.cursorBackground : p.inactiveCursorBackground).withAlphaComponent(panelActive ? 0.85 : 1).setFill()
            NSBezierPath(roundedRect: b, xRadius: 7, yRadius: 7).fill()
        } else if isMarked {
            p.markedText.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: b, xRadius: 7, yRadius: 7).fill()
        }
        if isMarked {
            p.markedText.setStroke()
            let path = NSBezierPath(roundedRect: b.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6); path.lineWidth = 2; path.stroke()
        }
        let labelH: CGFloat = 30
        let imgRect = NSRect(x: b.minX + 6, y: b.minY + 6, width: b.width - 12, height: b.height - labelH - 8)
        let tc: NSColor = isCursor && panelActive ? p.cursorText : (isMarked ? p.markedText : color)
        if var img = image {
            // symbols (the arrow of "..") are drawn black unless given a colour
            let symbol = img.isTemplate
            if symbol { img = img.withSymbolConfiguration(.init(paletteColors: [tc])) ?? img }
            let s = img.size
            let scale = (symbol ? 0.5 : 1) * min(imgRect.width / max(s.width, 1), imgRect.height / max(s.height, 1)) * imageScale
            let w = s.width * scale, h = s.height * scale
            let r = NSRect(x: imgRect.midX - w / 2, y: imgRect.midY - h / 2, width: w, height: h)
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
        }
        let ps = NSMutableParagraphStyle(); ps.alignment = .center; ps.lineBreakMode = .byTruncatingMiddle
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: tc, .paragraphStyle: ps]
        (title as NSString).draw(with: NSRect(x: b.minX + 2, y: b.maxY - labelH, width: b.width - 4, height: labelH - 2),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }
}

final class GridItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("GridItem")
    var representedURL: URL?
    override func loadView() { view = GridItemView() }
    var gridView: GridItemView { view as! GridItemView }
}

final class PanelController: NSViewController {
    weak var delegate: PanelDelegate?
    let side: String

    private(set) var tabs: [PanelTabState]
    private(set) var selectedTab: Int
    var state: PanelTabState {
        get { tabs[selectedTab] }
        set { tabs[selectedTab] = newValue }
    }

    var isActive = false { didSet { if isActive != oldValue { activeChanged() } } }

    private(set) var items: [FileItem] = []          // list + grid
    private var treeRoots: [TreeNode] = []           // tree
    var marked: Set<URL> = [] { didSet { updateStatus() } }
    private var loadError: String?

    // UI
    private let tabBar = TabBarView()
    private let volumeButton = NSButton()
    private let pathBar = PathBar()
    private let goToButton = NSButton()
    private let modeControl = NSSegmentedControl()
    private let contentHolder = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let statusRight = NSTextField(labelWithString: "")
    private let gridSlider = NSSlider(value: 110, minValue: 48, maxValue: 320, target: nil, action: nil)
    private let topLine = NSView()

    private var scroll: NSScrollView!
    private var table: PanelTableView!
    private var outline: PanelOutlineView!
    private var collection: PanelCollectionView!
    private let previewPane = PreviewPane()
    private var previewWork: DispatchWorkItem?
    private var previewItem: FileItem?

    private var suppressSortCallback = false
    private var lastCursorRow = -1
    private var gridCursor = 0
    private var watcher: DispatchSourceFileSystemObject?
    private var watcherFD: Int32 = -1
    private var reloadWork: DispatchWorkItem?
    private let thumbCache = NSCache<NSString, NSImage>()
    private static var iconCache: [String: NSImage] = [:]

    init(side: String, state: PanelSideState) {
        self.side = side
        tabs = state.tabs.isEmpty ? [PanelTabState(path: NSHomeDirectory())] : state.tabs
        selectedTab = min(max(0, state.selected), tabs.count - 1)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    var sideState: PanelSideState {
        var t = tabs
        t[selectedTab].cursorName = cursorItem?.name
        return PanelSideState(tabs: t, selected: selectedTab)
    }

    var currentURL: URL { state.url }

    // MARK: - View setup

    override func loadView() {
        let v = ThemedBackgroundView()
        v.kind = .panel
        view = v

        tabBar.onSelect = { [weak self] i in self?.selectTab(i) }
        tabBar.onClose = { [weak self] i in self?.closeTab(i) }
        tabBar.onAdd = { [weak self] in self?.newTab() }
        tabBar.onMenu = { [weak self] i, e in self?.tabMenu(i, e) }

        pathBar.onPick = { [weak self] url, child in
            guard let self else { return }
            if self.state.mode == .preview { self.setMode(.list) }
            self.navigate(to: url, select: child)
            self.focus()
        }
        goToButton.isBordered = false
        goToButton.image = NSImage(systemSymbolName: "arrow.turn.down.right", accessibilityDescription: "Go to folder")
        goToButton.target = self
        goToButton.action = #selector(goToFolder)
        goToButton.toolTip = "Go to a folder (⌘L)"
        goToButton.widthAnchor.constraint(equalToConstant: 20).isActive = true
        goToButton.heightAnchor.constraint(equalToConstant: 20).isActive = true

        volumeButton.isBordered = false
        volumeButton.target = self
        volumeButton.action = #selector(showVolumes)
        volumeButton.setContentHuggingPriority(.required, for: .horizontal)

        modeControl.segmentCount = ViewMode.allCases.count
        for (i, m) in ViewMode.allCases.enumerated() {
            if let s = m.symbol { modeControl.setImage(NSImage(systemSymbolName: s, accessibilityDescription: m.title), forSegment: i) }
            else { modeControl.setLabel("☰", forSegment: i) }
            modeControl.setToolTip("\(m.title) view (⌘\(i + 1))", forSegment: i)
            modeControl.setWidth(26, forSegment: i)
        }
        modeControl.segmentStyle = .roundRect
        modeControl.controlSize = .small
        modeControl.target = self
        modeControl.action = #selector(modeClicked)

        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        statusRight.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        statusRight.alignment = .right
        statusRight.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        gridSlider.controlSize = .mini
        gridSlider.target = self
        gridSlider.action = #selector(gridSizeChanged)
        gridSlider.toolTip = "Icon size"

        topLine.wantsLayer = true

        let header = NSStackView(views: [volumeButton, pathBar, goToButton, modeControl])
        header.orientation = .horizontal
        header.edgeInsets = NSEdgeInsets(top: 2, left: 8, bottom: 2, right: 6)
        header.spacing = 6
        header.setCustomSpacing(2, after: pathBar)
        header.setCustomSpacing(4, after: goToButton)
        pathBar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pathBar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let status = NSStackView(views: [statusLabel, gridSlider, statusRight])
        status.orientation = .horizontal
        status.edgeInsets = NSEdgeInsets(top: 3, left: 8, bottom: 4, right: 8)
        status.spacing = 8
        gridSlider.widthAnchor.constraint(equalToConstant: 90).isActive = true

        for sub in [tabBar, header, contentHolder, status, topLine] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: view.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: 27),
            header.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 24),
            contentHolder.topAnchor.constraint(equalTo: header.bottomAnchor),
            contentHolder.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentHolder.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topLine.topAnchor.constraint(equalTo: contentHolder.bottomAnchor),
            topLine.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topLine.heightAnchor.constraint(equalToConstant: 1),
            status.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            status.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            status.heightAnchor.constraint(equalToConstant: 22),
        ])

        buildScroll()
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: .themeChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dirSizeUpdated(_:)), name: .dirSizeUpdated, object: nil)
        applyState(restoreCursor: state.cursorName)
        themeChanged()
    }

    private func buildScroll() {
        scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        contentHolder.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: contentHolder.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: contentHolder.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: contentHolder.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: contentHolder.trailingAnchor),
        ])

        table = PanelTableView()
        table.panel = self
        configureTable(table)

        outline = PanelOutlineView()
        outline.panel = self
        configureTable(outline)
        outline.indentationPerLevel = 14
        outline.autoresizesOutlineColumn = false

        collection = PanelCollectionView()
        collection.panel = self
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        layout.sectionInset = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        collection.collectionViewLayout = layout
        collection.isSelectable = true
        collection.allowsMultipleSelection = false
        collection.dataSource = self
        collection.delegate = self
        collection.register(GridItem.self, forItemWithIdentifier: GridItem.id)
        collection.registerForDraggedTypes([.fileURL])
        collection.setDraggingSourceOperationMask([.copy, .move], forLocal: false)

        previewPane.panel = self
        previewPane.isHidden = true
        previewPane.translatesAutoresizingMaskIntoConstraints = false
        contentHolder.addSubview(previewPane)
        NSLayoutConstraint.activate([
            previewPane.topAnchor.constraint(equalTo: contentHolder.topAnchor),
            previewPane.bottomAnchor.constraint(equalTo: contentHolder.bottomAnchor),
            previewPane.leadingAnchor.constraint(equalTo: contentHolder.leadingAnchor),
            previewPane.trailingAnchor.constraint(equalTo: contentHolder.trailingAnchor),
        ])
    }

    private func configureTable(_ t: NSTableView) {
        t.usesAlternatingRowBackgroundColors = false
        t.allowsMultipleSelection = false
        t.allowsEmptySelection = false
        t.allowsColumnReordering = true
        t.allowsColumnResizing = true
        t.allowsColumnSelection = false
        t.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        t.intercellSpacing = NSSize(width: 6, height: 0)
        t.rowHeight = 19
        t.style = .plain
        t.selectionHighlightStyle = .regular
        t.focusRingType = .none
        t.gridStyleMask = []
        t.dataSource = self
        t.delegate = self
        t.target = self
        t.doubleAction = #selector(doubleClicked)
        t.headerView = NSTableHeaderView()
        t.registerForDraggedTypes([.fileURL])
        t.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
        t.headerView?.menu = columnMenu()
    }

    // MARK: - Columns

    private func columnMenu() -> NSMenu {
        let m = NSMenu()
        m.delegate = self
        return m
    }

    private func rebuildColumns(_ t: NSTableView) {
        // Removing the old columns makes AppKit report the order this table had before, which is not a click
        suppressSortCallback = true
        defer { suppressSortCallback = false }
        // The old columns go last: an outline view refuses to remove the column that holds its disclosure triangles
        let old = t.tableColumns
        var nameColumn: NSTableColumn?
        var cols = state.columns
        if !cols.contains(.name) { cols.insert(.name, at: 0) }
        for c in cols {
            let tc = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.rawValue))
            tc.headerCell = ThemedHeaderCell(textCell: c.title)
            tc.headerCell.alignment = c.rightAligned ? .right : .left
            tc.width = state.widths[c.rawValue] ?? Self.fittingWidth(c)
            tc.minWidth = 30
            tc.maxWidth = 2000
            tc.resizingMask = .userResizingMask
            tc.sortDescriptorPrototype = NSSortDescriptor(key: c.rawValue, ascending: true)
            t.addTableColumn(tc)
            if c == .name { nameColumn = tc }
        }
        (t as? NSOutlineView)?.outlineTableColumn = nameColumn
        for c in old { t.removeTableColumn(c) }
        showSort(in: t)
        t.headerView?.menu = columnMenu()
    }

    /// Tells the header what the files are sorted by, for its arrow and for what the next click does.
    private func showSort(in t: NSTableView) {
        let was = suppressSortCallback
        suppressSortCallback = true
        t.sortDescriptors = [NSSortDescriptor(key: state.sort.column.rawValue, ascending: state.sort.ascending)]
        suppressSortCallback = was
        t.headerView?.needsDisplay = true
    }

    /// Default column width measured with the panel font, so dates and sizes never truncate.
    static func fittingWidth(_ c: Column) -> CGFloat {
        let f = ThemeManager.shared.palette.panelFont
        func w(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) + 14 }
        switch c {
        case .modified, .created, .accessed: return w("2026-12-21 16:32")
        case .size: return w("UP--DIR")
        case .permissions: return w("drwxr-xr-x")
        case .ext: return w("jpeg")
        case .owner, .group: return w("username")
        default: return c.defaultWidth
        }
    }

    @objc private func toggleColumnItem(_ sender: NSMenuItem) {
        guard let c = sender.representedObject as? Column else { return }
        toggleColumn(c)
    }

    func toggleColumn(_ c: Column) {
        guard c != .name else { return }
        if let i = state.columns.firstIndex(of: c) { state.columns.remove(at: i) } else { state.columns.append(c) }
        rebuildColumns(activeTable)
        activeTable.reloadData()
        restoreCursorRow()
        stateChanged()
    }

    @objc private func resetColumns(_ sender: Any?) {
        state.columns = [.name, .size, .modified]
        state.widths = [:]
        rebuildColumns(activeTable); activeTable.reloadData(); restoreCursorRow(); stateChanged()
    }

    /// Shows the header's column menu, as a right click on the header does (used by automation).
    func popUpHeaderMenu() {
        guard let h = activeTable.headerView, let m = h.menu else { return }
        m.popUp(positioning: nil, at: NSPoint(x: 40, y: h.bounds.maxY), in: h)
    }

    /// Same path as a header drag (used by automation).
    func setColumnWidth(_ c: Column, _ w: CGFloat) {
        activeTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(c.rawValue))?.width = w
    }

    private var activeTable: NSTableView { state.mode == .tree ? outline : table }

    // MARK: - State / tabs

    func applyState(restoreCursor: String? = nil) {
        modeControl.selectedSegment = ViewMode.allCases.firstIndex(of: state.mode) ?? 0
        gridSlider.isHidden = state.mode != .grid
        gridSlider.doubleValue = Double(state.gridSize)
        let wasActive = isActive       // hiding the focused table lets AppKit hand focus to the other panel
        let preview = state.mode == .preview
        scroll.isHidden = preview
        previewPane.isHidden = !preview
        if !preview { previewWork?.cancel(); previewItem = nil; previewPane.clear() }
        switch state.mode {
        case .list:
            rebuildColumns(table)
            scroll.documentView = table
            scroll.hasHorizontalScroller = true
        case .tree:
            rebuildColumns(outline)
            scroll.documentView = outline
            scroll.hasHorizontalScroller = true
        case .grid:
            scroll.documentView = collection
            scroll.hasHorizontalScroller = false
            updateGridLayout()
        case .preview:
            break
        }
        loadDirectory(select: restoreCursor)
        updateTabs()
        if wasActive || isActive { focus() }
    }

    func updateTabs() {
        tabBar.tabs = tabs.map { TabBarView.Tab(title: $0.title, symbol: $0.mode.symbol, tooltip: $0.path) }
        tabBar.selectedIndex = selectedTab
        tabBar.isActive = isActive
    }

    func selectTab(_ i: Int) {
        guard i >= 0, i < tabs.count, i != selectedTab else { return }
        tabs[selectedTab].cursorName = cursorItem?.name
        selectedTab = i
        applyState(restoreCursor: state.cursorName)
        delegate?.panel(self, didChangeDirectory: currentURL)
        stateChanged()
        focus()
    }

    func newTab() {
        var s = state
        s.cursorName = nil
        tabs.insert(s, at: selectedTab + 1)
        tabs[selectedTab].cursorName = cursorItem?.name
        selectedTab += 1
        applyState()
        stateChanged()
        focus()
    }

    func closeTab(_ i: Int? = nil) {
        let i = i ?? selectedTab
        guard tabs.count > 1 else { return }
        tabs.remove(at: i)
        if selectedTab >= tabs.count { selectedTab = tabs.count - 1 } else if i < selectedTab { selectedTab -= 1 }
        applyState(restoreCursor: state.cursorName)
        delegate?.panel(self, didChangeDirectory: currentURL)
        stateChanged()
    }

    func nextTab(_ d: Int) {
        guard tabs.count > 1 else { return }
        selectTab((selectedTab + d + tabs.count) % tabs.count)
    }

    private func tabMenu(_ i: Int, _ e: NSEvent) {
        let m = NSMenu()
        let dup = NSMenuItem(title: "Duplicate Tab", action: #selector(menuDuplicateTab(_:)), keyEquivalent: ""); dup.tag = i; dup.target = self
        let close = NSMenuItem(title: "Close Tab", action: #selector(menuCloseTab(_:)), keyEquivalent: ""); close.tag = i; close.target = self
        close.isEnabled = tabs.count > 1
        m.addItem(dup); m.addItem(close)
        NSMenu.popUpContextMenu(m, with: e, for: tabBar)
    }
    @objc private func menuDuplicateTab(_ s: NSMenuItem) { selectTab(s.tag); newTab() }
    @objc private func menuCloseTab(_ s: NSMenuItem) { closeTab(s.tag) }

    func setMode(_ m: ViewMode) {
        guard m != state.mode else { return }
        let cur = cursorItem?.name
        state.mode = m
        applyState(restoreCursor: cur)
        stateChanged()
    }

    @objc private func modeClicked() {
        setMode(ViewMode.allCases[max(0, modeControl.selectedSegment)])
        focus()
    }

    @objc private func gridSizeChanged() {
        state.gridSize = CGFloat(gridSlider.doubleValue)
        updateGridLayout()
        stateChanged()
    }

    func adjustGridSize(_ delta: CGFloat) {
        state.gridSize = max(48, min(320, state.gridSize + delta))
        gridSlider.doubleValue = Double(state.gridSize)
        updateGridLayout()
        stateChanged()
    }

    private func updateGridLayout() {
        guard let l = collection.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let s = state.gridSize
        l.itemSize = NSSize(width: s + 16, height: s + 40)
        l.invalidateLayout()
        collection.reloadData()
        restoreCursorRow()
    }

    private func stateChanged() {
        updateTabs()
        delegate?.panelStateChanged(self)
    }

    func toggleHidden() {
        state.showHidden.toggle()
        loadDirectory(select: cursorItem?.name)
        stateChanged()
    }

    func toggleAutoDirSizes() {
        state.autoDirSizes.toggle()
        if state.autoDirSizes { computeAllDirSizes() }
        stateChanged()
    }

    func setSort(_ c: Column) {
        if state.sort.column == c { state.sort.ascending.toggle() } else { state.sort = SortSpec(column: c, ascending: c == .name || c == .ext) }
        showSort(in: activeTable)
        resort()
        stateChanged()
    }

    // MARK: - Loading

    func navigate(to url: URL, select: String? = nil) {
        var u = url.standardizedFileURL
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) || !isDir.boolValue {
            if FileManager.default.fileExists(atPath: u.path) { // a file: go to its folder, select it
                return navigate(to: u.deletingLastPathComponent(), select: u.lastPathComponent)
            }
            NSSound.beep(); return
        }
        if u.path != "/" && u.path.hasSuffix("/") { u = URL(fileURLWithPath: String(u.path.dropLast()), isDirectory: true) }
        let changed = u.path != state.path
        state.path = u.path
        marked = []
        loadDirectory(select: select)
        if changed {
            delegate?.panel(self, didChangeDirectory: u)
            stateChanged()
        }
    }

    func goUp() {
        let cur = currentURL
        guard cur.path != "/" else { return }
        if let a = Archives.archive(forRoot: cur) { navigate(to: a.deletingLastPathComponent(), select: a.lastPathComponent); return }
        navigate(to: cur.deletingLastPathComponent(), select: cur.lastPathComponent)
    }

    func reload() {
        loadDirectory(select: cursorItem?.name, keepRow: true)
    }

    private func loadDirectory(select: String? = nil, keepRow: Bool = false) {
        let url = currentURL
        let prevRow = cursorRow
        quickSearch = nil
        loadError = nil
        if state.mode == .preview {           // nothing listed: the panel shows the other panel's file
            items = []; treeRoots = []; marked = []
            updateVolumeButton()
            updatePreviewTitle()
            updateStatus()
            return
        }
        var list: [FileItem]
        do { list = try DirectoryLister.list(url, showHidden: state.showHidden) } catch {
            loadError = error.localizedDescription
            list = []
        }
        list = DirectoryLister.sort(list, by: state.sort, dirSizes: DirSizeCache.shared)
        if url.path != "/" { list.insert(FileItem(url: url.deletingLastPathComponent(), parent: true), at: 0) }
        items = list
        let existing = Set(items.map { $0.url })
        marked = marked.filter { existing.contains($0) || state.mode == .tree }
        if state.mode == .tree {
            treeRoots = list.map { TreeNode($0, parent: nil) }
        }
        if state.autoDirSizes { computeAllDirSizes() }
        reloadActiveView()
        if let s = select, let i = rowIndex(named: s) { setCursor(i) }
        else if keepRow { setCursor(min(max(0, prevRow), max(0, rowCount - 1))) }
        else { setCursor(0) }
        pathBar.parts = PathBar.parts(url)
        updateVolumeButton()
        updatePathBarStyle()
        refreshFolderInfo()
        updateStatus()
        watch(url)
    }

    private func reloadActiveView() {
        switch state.mode {
        case .list: table.reloadData()
        case .tree: outline.reloadData()
        case .grid: collection.reloadData()
        case .preview: break
        }
        lastCursorRow = -1
    }

    private func resort() {
        let cur = cursorItem?.name
        let parent = items.first?.isParent == true ? items.first : nil
        var rest = items.filter { !$0.isParent }
        rest = DirectoryLister.sort(rest, by: state.sort, dirSizes: DirSizeCache.shared)
        items = (parent.map { [$0] } ?? []) + rest
        if state.mode == .tree {
            func sortNodes(_ ns: [TreeNode]) -> [TreeNode] {
                let parentNodes = ns.filter { $0.item.isParent }
                let sorted = DirectoryLister.sort(ns.filter { !$0.item.isParent }.map { $0.item }, by: state.sort, dirSizes: DirSizeCache.shared)
                let map = Dictionary(ns.map { ($0.item.url, $0) }, uniquingKeysWith: { a, _ in a })
                for n in ns { if let c = n.children { n.children = sortNodes(c) } }
                return parentNodes + sorted.compactMap { map[$0.url] }
            }
            treeRoots = sortNodes(treeRoots)
        }
        reloadActiveView()
        if let c = cur, let i = rowIndex(named: c) { setCursor(i) }
    }

    private func watch(_ url: URL) {
        watcher?.cancel(); watcher = nil
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in self?.scheduleReload() }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    private func scheduleReload() {
        reloadWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            DirSizeCache.shared.invalidate(self.currentURL)
            self.reload()
        }
        reloadWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    // MARK: - Rows / cursor

    var rowCount: Int {
        switch state.mode {
        case .list, .grid, .preview: return items.count
        case .tree: return outline.numberOfRows
        }
    }

    func item(atRow r: Int) -> FileItem? {
        guard r >= 0 else { return nil }
        switch state.mode {
        case .list, .grid, .preview: return r < items.count ? items[r] : nil
        case .tree: return (outline.item(atRow: r) as? TreeNode)?.item
        }
    }

    var cursorRow: Int {
        switch state.mode {
        case .list: return table?.selectedRow ?? -1
        case .tree: return outline?.selectedRow ?? -1
        case .grid: return items.isEmpty ? -1 : min(gridCursor, items.count - 1)
        case .preview: return -1
        }
    }

    var cursorItem: FileItem? { item(atRow: cursorRow) }

    private func rowIndex(named name: String) -> Int? {
        for r in 0..<rowCount where item(atRow: r)?.name == name { return r }
        return nil
    }

    func setCursor(_ row: Int) {
        guard rowCount > 0 else { updateStatus(); return }
        let r = min(max(0, row), rowCount - 1)
        switch state.mode {
        case .list:
            table.selectRowIndexes([r], byExtendingSelection: false); ensureVisible(table, r)
        case .tree:
            outline.selectRowIndexes([r], byExtendingSelection: false); ensureVisible(outline, r)
        case .grid:
            let ip = IndexPath(item: r, section: 0)
            let old = IndexPath(item: gridCursor, section: 0)
            gridCursor = r
            collection.selectionIndexPaths = [ip]
            collection.reloadItems(at: Set([old, ip]).filter { $0.item < items.count })
            collection.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
        case .preview: break
        }
        // after a reload the row may be selected already, so no notification comes: keep the text colours in step
        if state.mode != .grid, lastCursorRow != cursorRow { cursorMoved() }
        updateStatus()
    }

    /// Scroll just enough that row r is fully inside the visible area (below the header, above any overlay scroller).
    private func ensureVisible(_ t: NSTableView, _ r: Int) {
        guard let clip = t.enclosingScrollView?.contentView else { t.scrollRowToVisible(r); return }
        let row = t.rect(ofRow: r)
        let vis = clip.documentVisibleRect
        let headerH = t.headerView?.frame.height ?? 0
        let top = vis.minY + headerH
        var y = vis.minY
        if row.minY < top { y = row.minY - headerH }
        else if row.maxY > vis.maxY { y = row.maxY - vis.height }
        guard y != vis.minY else { return }
        clip.setBoundsOrigin(NSPoint(x: vis.minX, y: max(-clip.contentInsets.top, y)))
        t.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    private func restoreCursorRow() {
        if let n = state.cursorName, let i = rowIndex(named: n) { setCursor(i) } else { setCursor(max(0, cursorRow)) }
    }

    func moveCursor(_ delta: Int) { setCursor(max(0, cursorRow) + delta) }

    // MARK: - Quick search (⌃S)

    /// The text typed so far, or nil when quick search is off.
    private(set) var quickSearch: String?

    func startQuickSearch() {
        if quickSearch == nil { quickSearch = "" } else { quickSearchNext() }
        updateStatus()
    }

    func endQuickSearch() {
        guard quickSearch != nil else { return }
        quickSearch = nil; updateStatus()
    }

    private func quickSearchFind(_ q: String, from start: Int) -> Int? {
        let n = rowCount
        guard n > 0, !q.isEmpty else { return nil }
        let pattern = q + "*"
        for k in 0..<n {
            let r = (start + k) % n
            if let it = item(atRow: r), !it.isParent, (fnmatch(pattern, it.name, FNM_CASEFOLD) == 0) { return r }
        }
        return nil
    }

    /// Adds text to the search; a character that matches nothing is refused, as in mc.
    func quickSearchType(_ s: String) {
        guard let q = quickSearch else { return }
        if let r = quickSearchFind(q + s, from: max(0, cursorRow)) { quickSearch = q + s; setCursor(r) }
        else { NSSound.beep() }
        updateStatus()
    }

    func quickSearchBackspace() {
        guard var q = quickSearch, !q.isEmpty else { return }
        q.removeLast(); quickSearch = q
        if let r = quickSearchFind(q, from: 0) { setCursor(r) }
        updateStatus()
    }

    func quickSearchNext() {
        guard let q = quickSearch, let r = quickSearchFind(q, from: max(0, cursorRow) + 1) else { return }
        setCursor(r)
    }

    /// Grid selection changed by the collection view itself (arrow keys, clicks).
    func gridSelectionChanged() {
        if let i = collection.selectionIndexPaths.first?.item, i != gridCursor { setCursor(i) } else { updateStatus() }
    }

    /// Items an operation acts on: marked files, else the one under the cursor.
    var targets: [FileItem] {
        if !marked.isEmpty {
            if state.mode == .tree { return marked.sorted { $0.path < $1.path }.map { FileItem(url: $0) } }
            return items.filter { marked.contains($0.url) }
        }
        if let c = cursorItem, !c.isParent { return [c] }
        return []
    }

    // MARK: - Marking (Insert, +, -, *)

    func toggleMark(row: Int? = nil, advance: Bool = true) {
        let r = row ?? cursorRow
        guard let it = item(atRow: r), !it.isParent else { if advance { moveCursor(1) }; return }
        if marked.contains(it.url) { marked.remove(it.url) } else { marked.insert(it.url) }
        reloadRow(r)
        if advance { moveCursor(1) }
    }

    struct Group { var pattern = "*", filesOnly = true, caseSensitive = false, shell = true }

    /// Shell patterns (several separated by ;) or one regular expression. Throws when the expression is invalid.
    func markGroup(_ g: Group, mark: Bool) throws {
        let pats = g.shell ? g.pattern.split(separator: ";").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : []
        let re = g.shell ? nil : try NSRegularExpression(pattern: g.pattern, options: g.caseSensitive ? [] : [.caseInsensitive])
        for r in 0..<rowCount {
            guard let it = item(atRow: r), !it.isParent else { continue }
            if it.isDirectory && g.filesOnly { continue }
            let hit = re.map { $0.firstMatch(in: it.name, range: NSRange(location: 0, length: (it.name as NSString).length)) != nil }
                ?? pats.contains { fnmatch($0, it.name, g.caseSensitive ? 0 : FNM_CASEFOLD) == 0 }
            if hit { if mark { marked.insert(it.url) } else { marked.remove(it.url) } }
        }
        reloadActiveViewKeepingCursor()
    }

    func invertMarks() {
        for r in 0..<rowCount {
            guard let it = item(atRow: r), !it.isParent, !it.isDirectory else { continue }
            if marked.contains(it.url) { marked.remove(it.url) } else { marked.insert(it.url) }
        }
        reloadActiveViewKeepingCursor()
    }

    func clearMarks() { marked = []; reloadActiveViewKeepingCursor() }

    private func reloadActiveViewKeepingCursor() {
        let r = cursorRow
        reloadActiveView()
        setCursor(r)
    }

    /// Cheap cursor repaint: only the text colour of the row's existing cells changes.
    private func recolorRow(_ r: Int) {
        guard state.mode != .grid else { reloadRow(r); return }
        guard state.mode != .preview else { return }
        let t = activeTable
        guard r < t.numberOfRows, let it = item(atRow: r), let rv = t.rowView(atRow: r, makeIfNecessary: false) else { return }
        let color = textColor(for: it, row: r)
        for i in 0..<rv.numberOfColumns {
            if let tf = (rv.view(atColumn: i) as? NSTableCellView)?.textField, tf.textColor != color { tf.textColor = color }
        }
    }

    private func reloadRow(_ r: Int) {
        guard r >= 0 else { return }
        switch state.mode {
        case .list: if r < table.numberOfRows { table.reloadData(forRowIndexes: [r], columnIndexes: IndexSet(0..<table.numberOfColumns)) }
        case .tree: if r < outline.numberOfRows { outline.reloadData(forRowIndexes: [r], columnIndexes: IndexSet(0..<outline.numberOfColumns)) }
        case .grid: if r < items.count { collection.reloadItems(at: [IndexPath(item: r, section: 0)]) }
        case .preview: break
        }
    }

    // MARK: - Activation

    @objc private func doubleClicked() {
        let t = activeTable
        if t.clickedRow >= 0 { activateCursor() }
    }

    /// Enter / double click
    func activateCursor() {
        guard let it = cursorItem else { return }
        if it.isParent { goUp(); return }
        if state.mode == .tree && it.isDirectory && !it.isPackage {
            delegate?.panel(self, showInOtherPanel: it.url)   // tree: show dir in the other panel
            return
        }
        if it.isDirectory && !it.isPackage { navigate(to: it.url); return }
        if Archives.isArchive(it) { openArchive(it.url); return }
        NSWorkspace.shared.open(it.url)
    }

    /// Enter on an archive: unpack it (once) and browse it; `..` at its top returns here.
    func openArchive(_ url: URL) {
        statusLabel.stringValue = "Opening \(url.lastPathComponent)…"
        Archives.open(url) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let root): self.navigate(to: root)
            case .failure(let e): self.statusLabel.stringValue = "⚠︎ " + e.localizedDescription; self.statusLabel.textColor = ThemeManager.shared.palette.markedText
            }
        }
    }

    func expandOrCollapse(_ expand: Bool) {
        guard state.mode == .tree, let node = outline.item(atRow: outline.selectedRow) as? TreeNode else { return }
        if expand {
            if node.item.isDirectory && !node.item.isParent {
                if outline.isItemExpanded(node), outline.selectedRow + 1 < outline.numberOfRows { moveCursor(1) } else { outline.expandItem(node) }
            }
        } else {
            if outline.isItemExpanded(node) { outline.collapseItem(node) }
            else if let p = node.parent { let r = outline.row(forItem: p); if r >= 0 { setCursor(r) } }
        }
    }

    func focus() {
        guard let w = view.window else { return }
        let target: NSView = state.mode == .grid ? collection : state.mode == .preview ? previewPane.focusView : activeTable
        if w.firstResponder !== target { w.makeFirstResponder(target) }
    }

    func didFocus() { delegate?.panelBecameActive(self) }

    func handleKey(_ e: NSEvent) -> Bool { delegate?.panel(self, handleKey: e) ?? false }

    private func activeChanged() {
        if !isActive { endQuickSearch() }
        tabBar.isActive = isActive
        updatePathBarStyle()
        let r = cursorRow
        if r >= 0 {
            reloadRow(r)
            if state.mode == .list || state.mode == .tree { activeTable.rowView(atRow: r, makeIfNecessary: false)?.needsDisplay = true }
        }
        if state.mode == .grid { collection.reloadData(); if r >= 0 { collection.selectionIndexPaths = [IndexPath(item: r, section: 0)] } }
        updateStatus()
        activeTable.needsDisplay = true
    }

    func contextMenu() -> NSMenu? { delegate?.panel(self, contextMenuFor: targets) }

    // MARK: - Dir sizes

    func computeDirSize(forCursor: Bool) {
        if forCursor {
            guard let it = cursorItem else { return }
            let u = it.isParent ? currentURL : it.url
            if it.isDirectory { DirSizeCache.shared.compute(u, force: true); reloadRow(cursorRow); updateStatus() }
        } else {
            computeAllDirSizes(force: true)
        }
    }

    func computeAllDirSizes(force: Bool = false) {
        let dirs = (marked.isEmpty ? items.filter { $0.isDirectory && !$0.isParent } : items.filter { marked.contains($0.url) && $0.isDirectory })
        for d in dirs { DirSizeCache.shared.compute(d.url, force: force) }
        reloadActiveViewKeepingCursor()
    }

    @objc private func dirSizeUpdated(_ n: Notification) {
        guard let u = n.object as? URL else { return }
        for r in 0..<rowCount where item(atRow: r)?.url.standardizedFileURL == u { reloadRow(r) }
        updateStatus()
        if state.sort.column == .size {
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(resortLater), object: nil)
            perform(#selector(resortLater), with: nil, afterDelay: 0.3)
        }
    }
    @objc private func resortLater() { resort() }

    // MARK: - Status

    func updateStatus() {
        guard isViewLoaded else { return }
        let p = ThemeManager.shared.palette
        if let err = loadError {
            statusLabel.stringValue = "⚠︎ " + err
            statusLabel.textColor = p.markedText
            statusRight.stringValue = ""
            return
        }
        statusLabel.textColor = p.chromeText
        if state.mode == .preview {
            if let it = previewItem {
                let size = it.isDirectory ? (DirSizeCache.shared.size(of: it.url).map { Fmt.size($0) } ?? "<DIR>") : Fmt.size(it.size)
                statusLabel.stringValue = "\(it.name)  \(size)  \(it.modified.map { Fmt.date.string(from: $0) } ?? "")"
                let kind = (try? it.url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription ?? ""
                if statusRight.stringValue != kind { statusRight.stringValue = kind }
            } else {
                statusLabel.stringValue = ""
                statusRight.stringValue = ""
            }
            return
        }
        defer { delegate?.panelCursorChanged(self) }
        if let q = quickSearch {
            statusLabel.stringValue = "Search: \(q)▏"
            statusLabel.textColor = p.markedText
        } else if !marked.isEmpty {
            let ms = targets
            var total: Int64 = 0
            for m in ms { total += m.isDirectory ? (DirSizeCache.shared.size(of: m.url) ?? 0) : m.size }
            statusLabel.stringValue = "\(Fmt.bytes(total)) bytes in \(ms.count) marked item\(ms.count == 1 ? "" : "s")"
            statusLabel.textColor = p.markedText
        } else if let it = cursorItem {
            var size: String
            if it.isParent { size = "UP--DIR" }
            else if it.isDirectory {
                if let s = DirSizeCache.shared.size(of: it.url) { size = Fmt.size(s) } else if DirSizeCache.shared.isPending(it.url) { size = "…" } else { size = "<DIR>" }
            } else { size = Fmt.size(it.size) }
            let date = it.modified.map { Fmt.date.string(from: $0) } ?? ""
            statusLabel.stringValue = "\(it.name)  \(size)  \(date)"
        } else {
            statusLabel.stringValue = ""
        }
        let info = "\(fileCount) items\(freeSpace)"
        if statusRight.stringValue != info { statusRight.stringValue = info }
    }

    /// Item count and free space only change with the directory: computed on load, not on every cursor move.
    private var fileCount = 0
    private var freeSpace = ""
    private func refreshFolderInfo() {
        fileCount = items.reduce(0) { $1.isParent ? $0 : $0 + 1 }
        let url = currentURL
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var free = ""
            // the "important usage" figure (with purgeable space) is 0 on volumes that don't keep one
            if let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
                let c = max(v.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v.volumeAvailableCapacity ?? 0))
                free = "  " + Fmt.size(c) + " free"
            }
            DispatchQueue.main.async { guard let self, self.currentURL == url else { return }; self.freeSpace = free; self.updateStatus() }
        }
    }

    private func updatePathBarStyle() {
        let p = ThemeManager.shared.palette
        volumeButton.contentTintColor = isActive ? p.panelText : p.chromeMuted
        goToButton.contentTintColor = volumeButton.contentTintColor
        pathBar.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: isActive ? .semibold : .regular)
        pathBar.color = isActive ? p.panelText : p.chromeMuted
    }

    @objc private func showVolumes() { delegate?.panelWantsVolumes(self) }
    private func updateVolumeButton() {
        let v = Volume.containing(Archives.hostFolder(currentURL).path)
        volumeButton.image = NSImage(systemSymbolName: v?.symbol ?? "internaldrive", accessibilityDescription: "Volume")
        volumeButton.toolTip = "\(v?.name ?? "") \u{2014} click to switch volumes (\(side == "left" ? "⌥F1" : "⌥F2"))"
    }

    @objc func goToFolder() {
        let d = Dialog("Go to folder", width: 600)
        let f = d.field("&Path:", Archives.displayPath(currentURL) ?? currentURL.path, history: "goto", path: currentURL)
        d.text("⌥Tab completes the path · ⌥↑ ⌥↓ or ⌘↓ history", muted: true)
        d.onCancel = { d.close() }
        d.buttons([("&Go", { [weak self] in
            guard let self else { return }
            let path = Archives.resolve((f.stringValue as NSString).expandingTildeInPath)
            let u = URL(fileURLWithPath: path, relativeTo: self.currentURL).standardizedFileURL
            guard FileManager.default.fileExists(atPath: u.path) else { d.showError("“\(f.stringValue)” doesn't exist"); return }
            f.remember()
            d.close { self.navigate(to: u); self.focus() }
        }), ("&Cancel", { d.onCancel?() })])
        d.present(on: view.window)
    }

    // MARK: - Preview mode

    /// Called with the other panel's cursor item (nil = show nothing). Debounced, so holding an arrow key stays fast.
    func showPreview(_ it: FileItem?, emptyMessage: String = "") {
        guard state.mode == .preview else { return }
        previewWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.state.mode == .preview else { return }
            let shown = (it?.isParent ?? true) ? nil : it
            self.previewItem = shown
            self.previewPane.show(shown?.url, emptyMessage: emptyMessage)
            self.updatePreviewTitle()
            self.updateStatus()
        }
        previewWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: w)
    }

    /// What the preview shows, for automation.
    var previewDescription: String { "\(previewPane.kind):\(previewPane.url?.lastPathComponent ?? "-")" }

    private func updatePreviewTitle() {
        pathBar.parts = previewItem.map { PathBar.parts($0.url, isFile: !$0.isDirectory) } ?? [PathBar.Part(name: "Preview", url: nil)]
        updatePathBarStyle()
    }

    // MARK: - Theme

    @objc private func themeChanged() {
        let p = ThemeManager.shared.palette
        view.needsDisplay = true
        tabBar.needsDisplay = true
        topLine.layer?.backgroundColor = p.border.cgColor
        for t in [table, outline] as [NSTableView] {
            t.backgroundColor = p.panelBackground
            t.gridColor = p.border
            t.rowHeight = ceil(p.panelFont.ascender - p.panelFont.descender + p.panelFont.leading) + 4
            t.headerView?.needsDisplay = true
        }
        collection.backgroundColors = [p.panelBackground]
        scroll.backgroundColor = p.panelBackground
        scroll.drawsBackground = true
        statusRight.textColor = p.chromeMuted
        previewPane.applyTheme()
        modeControl.appearance = NSAppearance(named: p.skin.isDark ? .darkAqua : .aqua)
        updatePathBarStyle()
        updateStatus()
        reloadActiveViewKeepingCursor()
    }

    // MARK: - Cell helpers

    func textColor(for it: FileItem, row: Int) -> NSColor {
        let p = ThemeManager.shared.palette
        let isCursor = row == cursorRow && isActive
        if marked.contains(it.url) { return p.markedText }
        if isCursor { return p.cursorText }
        if it.isParent || (it.isDirectory && !it.isPackage) { return p.directoryText }
        if it.isSymlink { return p.symlinkText }
        if it.isExecutable { return p.executableText }
        if it.isHidden { return p.hiddenText }
        return p.panelText
    }

    func icon(for it: FileItem, size: CGFloat) -> NSImage {
        let key: String
        if it.isParent { key = "parent" }
        else if it.isDirectory && !it.isPackage { key = "folder" }
        else if it.isPackage || it.ext.lowercased() == "app" { let i = NSWorkspace.shared.icon(forFile: it.path); i.size = NSSize(width: size, height: size); return i }
        else { key = "ext:" + it.ext.lowercased() }
        if let i = Self.iconCache[key] { return i }
        let img: NSImage
        switch key {
        case "parent": img = NSImage(systemSymbolName: "arrow.turn.left.up", accessibilityDescription: nil) ?? NSWorkspace.shared.icon(for: .folder)
        case "folder": img = NSWorkspace.shared.icon(for: .folder)
        default: img = NSWorkspace.shared.icon(for: UTType(filenameExtension: it.ext) ?? .data)
        }
        Self.iconCache[key] = img
        return img
    }

    func cellText(_ c: Column, _ it: FileItem) -> String {
        switch c {
        case .name: return it.name
        case .ext: return it.ext
        case .size:
            if it.isParent { return "UP--DIR" }
            if it.isDirectory {
                if let s = DirSizeCache.shared.size(of: it.url) { return Fmt.size(s) }
                if DirSizeCache.shared.isPending(it.url) { return "…" }
                return "<DIR>"
            }
            return Fmt.size(it.size)
        case .modified: return it.modified.map { Fmt.date.string(from: $0) } ?? ""
        case .created: return it.created.map { Fmt.date.string(from: $0) } ?? ""
        case .accessed: return it.accessed.map { Fmt.date.string(from: $0) } ?? ""
        case .permissions: return it.isParent ? "" : it.permissionString
        case .owner: return it.isParent ? "" : it.owner
        case .group: return it.isParent ? "" : it.group
        case .kind: return it.isParent ? "" : (it.isDirectory && !it.isPackage ? "Folder" : it.kind)
        }
    }

    fileprivate func makeCell(_ t: NSTableView, column c: Column, item it: FileItem, row: Int) -> NSView {
        let id = NSUserInterfaceItemIdentifier("cell-" + c.rawValue)
        let cell: NSTableCellView
        if let v = t.makeView(withIdentifier: id, owner: nil) as? NSTableCellView { cell = v } else {
            cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = c == .name ? .byTruncatingMiddle : .byTruncatingTail
            tf.alignment = c.rightAligned ? .right : .left
            tf.cell?.truncatesLastVisibleLine = true
            cell.addSubview(tf)
            cell.textField = tf
            if c == .name {
                let iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                iv.imageScaling = .scaleProportionallyUpOrDown
                cell.addSubview(iv)
                cell.imageView = iv
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 1),
                    iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 15), iv.heightAnchor.constraint(equalToConstant: 15),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 5),
                ])
            } else {
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 1).isActive = true
            }
            NSLayoutConstraint.activate([
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -1),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        let p = ThemeManager.shared.palette
        let isMarked = marked.contains(it.url)
        cell.textField?.stringValue = cellText(c, it)
        cell.textField?.font = isMarked ? p.panelBoldFont : p.panelFont
        cell.textField?.textColor = textColor(for: it, row: row)
        if c == .name { cell.imageView?.image = icon(for: it, size: 16) }
        return cell
    }
}

// MARK: - Table / Outline data source

extension PanelController: NSTableViewDataSource, NSTableViewDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { tableView === table ? items.count : 0 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tc = tableColumn, let c = Column(rawValue: tc.identifier.rawValue), row < items.count else { return nil }
        return makeCell(tableView, column: c, item: items[row], row: row)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rv = PanelRowView(); rv.panel = self; return rv
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rv = PanelRowView(); rv.panel = self; return rv
    }

    func tableViewSelectionDidChange(_ notification: Notification) { cursorMoved() }
    func outlineViewSelectionDidChange(_ notification: Notification) { cursorMoved() }

    private func cursorMoved() {
        let r = cursorRow
        if lastCursorRow != r {
            if lastCursorRow >= 0 && lastCursorRow < rowCount { recolorRow(lastCursorRow) }
            if r >= 0 { recolorRow(r) }
            lastCursorRow = r
        }
        updateStatus()
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !suppressSortCallback, let d = tableView.sortDescriptors.first, let k = d.key, let c = Column(rawValue: k) else { return }
        state.sort = SortSpec(column: c, ascending: d.ascending)
        tableView.headerView?.needsDisplay = true
        resort()
        stateChanged()
    }

    /// The column separators are painted by the rows and the table background, which AppKit only
    /// partly redraws when a column changes width; repaint all of it so no old lines are left behind.
    private func repaintSeparators(_ t: NSTableView) {
        t.needsDisplay = true
        t.headerView?.needsDisplay = true
        t.enumerateAvailableRowViews { rv, _ in rv.needsDisplay = true }
        t.enclosingScrollView?.contentView.needsDisplay = true
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        guard let tc = notification.userInfo?["NSTableColumn"] as? NSTableColumn else { return }
        state.widths[tc.identifier.rawValue] = tc.width
        if let t = notification.object as? NSTableView { repaintSeparators(t) }
        delegate?.panelStateChanged(self)
    }

    func tableViewColumnDidMove(_ notification: Notification) {
        guard let t = notification.object as? NSTableView else { return }
        state.columns = t.tableColumns.compactMap { Column(rawValue: $0.identifier.rawValue) }
        repaintSeparators(t)
        delegate?.panelStateChanged(self)
    }

    // Drag out
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let it = item(atRow: row), !it.isParent else { return nil }
        return it.url as NSURL
    }
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let n = item as? TreeNode, !n.item.isParent else { return nil }
        return n.item.url as NSURL
    }

    // Drop in
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        tableView.setDropRow(-1, dropOperation: .on)   // always the panel's current directory
        return NSEvent.modifierFlags.contains(.command) ? .move : .copy
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        acceptFileDrop(info, to: currentURL)
    }
    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return NSEvent.modifierFlags.contains(.command) ? .move : .copy
    }
    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        acceptFileDrop(info, to: currentURL)
    }

    fileprivate func acceptFileDrop(_ info: NSDraggingInfo, to dest: URL) -> Bool {
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        let move = NSEvent.modifierFlags.contains(.command)
        FileOperations.drop(urls, into: dest, move: move, window: view.window) { [weak self] in self?.reload() }
        return true
    }

    // Outline
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = item as? TreeNode else { return treeRoots.count }
        if n.children == nil { loadChildren(n) }
        return n.children?.count ?? 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let n = item as? TreeNode else { return treeRoots[index] }
        return n.children![index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? TreeNode else { return false }
        return n.item.isDirectory && !n.item.isParent && !n.item.isPackage
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? TreeNode, let tc = tableColumn, let c = Column(rawValue: tc.identifier.rawValue) else { return nil }
        return makeCell(outlineView, column: c, item: n.item, row: outlineView.row(forItem: n))
    }
    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        tableView(outlineView, sortDescriptorsDidChange: oldDescriptors)
    }
    func outlineViewColumnDidResize(_ notification: Notification) { tableViewColumnDidResize(notification) }
    func outlineViewColumnDidMove(_ notification: Notification) { tableViewColumnDidMove(notification) }

    private func loadChildren(_ n: TreeNode) {
        var list = (try? DirectoryLister.list(n.item.url, showHidden: state.showHidden)) ?? []
        list = DirectoryLister.sort(list, by: state.sort, dirSizes: DirSizeCache.shared)
        n.children = list.map { TreeNode($0, parent: n) }
        if state.autoDirSizes { for d in list where d.isDirectory { DirSizeCache.shared.compute(d.url) } }
    }
}

// MARK: - Grid

extension PanelController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let ci = collectionView.makeItem(withIdentifier: GridItem.id, for: indexPath) as! GridItem
        let it = items[indexPath.item]
        let v = ci.gridView
        v.title = it.name
        v.panelActive = isActive
        v.isCursor = indexPath.item == cursorRow
        v.isMarked = marked.contains(it.url)
        v.color = textColor(for: it, row: -1)
        ci.representedURL = it.url
        let size = state.gridSize
        v.image = icon(for: it, size: size)
        v.imageScale = it.isParent ? 0.45 : 1
        if !it.isDirectory || it.isPackage {
            let key = "\(it.path)|\(Int(size))" as NSString
            if let img = thumbCache.object(forKey: key) { v.image = img } else {
                let scale = view.window?.backingScaleFactor ?? 2
                let req = QLThumbnailGenerator.Request(fileAt: it.url, size: CGSize(width: size, height: size), scale: scale, representationTypes: .thumbnail)
                QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self, weak ci] rep, _ in
                    guard let rep else { return }
                    DispatchQueue.main.async {
                        self?.thumbCache.setObject(rep.nsImage, forKey: key)
                        if ci?.representedURL == it.url { ci?.gridView.image = rep.nsImage }
                    }
                }
            }
        }
        return ci
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { gridSelectionChanged() }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        let it = items[indexPath.item]
        return it.isParent ? nil : it.url as NSURL
    }
    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        NSEvent.modifierFlags.contains(.command) ? .move : .copy
    }
    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        acceptFileDrop(draggingInfo, to: currentURL)
    }
}

// MARK: - Column header menu

extension PanelController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let title = NSMenuItem(title: "Columns", action: nil, keyEquivalent: ""); title.isEnabled = false
        menu.addItem(title)
        for c in Column.allCases {
            let mi = NSMenuItem(title: c.title, action: #selector(toggleColumnItem(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = c
            mi.state = (c == .name || state.columns.contains(c)) ? .on : .off
            mi.isEnabled = c != .name
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        let r = NSMenuItem(title: "Reset Columns", action: #selector(resetColumns(_:)), keyEquivalent: ""); r.target = self
        menu.addItem(r)
    }
}

/// Background view that paints with the skin.
final class ThemedBackgroundView: NSView {
    enum Kind { case panel, chrome, terminal }
    var kind: Kind = .panel
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let p = ThemeManager.shared.palette
        switch kind {
        case .panel: p.chromeBackground.setFill()
        case .chrome: p.chromeBackground.setFill()
        case .terminal: p.termBackground.setFill()
        }
        dirtyRect.fill()
    }
}
