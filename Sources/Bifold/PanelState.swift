import AppKit

enum ViewMode: String, Codable, CaseIterable {
    case list, tree, grid, preview
    var title: String { switch self { case .list: return "List"; case .tree: return "Tree"; case .grid: return "Icons"; case .preview: return "Preview" } }
    /// SF Symbol; nil for the list, which has the character "☰"
    var symbol: String? { switch self { case .list: return nil; case .tree: return "list.bullet.indent"; case .grid: return "square.grid.2x2"; case .preview: return "eye" } }
}

/// Everything a panel tab remembers: directory, view type, columns, sort, grid size.
struct PanelTabState: Codable, Equatable {
    var path: String
    var mode: ViewMode = .list
    var sort = SortSpec()
    var columns: [Column] = [.name, .size, .modified]
    var widths: [String: CGFloat] = [:]
    var gridSize: CGFloat = 110
    var showHidden = true
    var autoDirSizes = false
    var cursorName: String?

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var title: String {
        let u = url
        if u.path == "/" { return "/" }
        if u.path == NSHomeDirectory() { return "~" }
        if let a = Archives.displayPath(u) { return (a as NSString).lastPathComponent }
        return u.lastPathComponent
    }
    func width(_ c: Column) -> CGFloat { widths[c.rawValue] ?? c.defaultWidth }
}

struct PanelSideState: Codable {
    var tabs: [PanelTabState]
    var selected: Int
}

struct AppState: Codable {
    var left: PanelSideState
    var right: PanelSideState
    var activeRight: Bool
    var terminalDirs: [String]
    var terminalSelected: Int
    var largePanels: Bool
    var largeFraction: CGFloat
    var smallFraction: CGFloat

    static func load() -> AppState {
        if let d = UserDefaults.standard.data(forKey: "appState"), let s = try? JSONDecoder().decode(AppState.self, from: d) {
            return s
        }
        let home = NSHomeDirectory()
        return AppState(left: PanelSideState(tabs: [PanelTabState(path: home)], selected: 0),
                        right: PanelSideState(tabs: [PanelTabState(path: home + "/work")], selected: 0),
                        activeRight: false, terminalDirs: [home], terminalSelected: 0,
                        largePanels: true, largeFraction: 0.66, smallFraction: 0.28)
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: "appState") }
    }
}
