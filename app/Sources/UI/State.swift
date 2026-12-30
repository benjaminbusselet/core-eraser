// State of the app: language, dry run, screens and their lists.
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case home, cleaning, maintenance, apps, startup, hidden, network
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return t("Home")
        case .cleaning: return t("Cleanup")
        case .maintenance: return t("Maintenance")
        case .apps: return t("Applications")
        case .startup: return t("Startup and extensions")
        case .hidden: return t("Hidden settings")
        case .network: return t("Network")
        }
    }
    var icon: String {
        switch self {
        case .home: return "house"
        case .cleaning: return "sparkles"
        case .maintenance: return "wrench.adjustable"
        case .apps: return "square.grid.2x2"
        case .startup: return "power"
        case .hidden: return "eye"
        case .network: return "network"
        }
    }
    var lists: [ListKind] {
        switch self {
        case .home, .network: return []
        case .cleaning: return [.cleaning]
        case .maintenance: return [.maintenance]
        case .apps: return [.uninstall, .leftovers, .updates, .intel]
        case .startup: return [.services, .plugins, .receipts]
        case .hidden: return [.hidden]
        }
    }
}

enum ListKind: String {
    case cleaning, maintenance, uninstall, leftovers, updates, intel, services, plugins, receipts, hidden

    var tab: String {
        switch self {
        case .uninstall: return t("Uninstall")
        case .leftovers: return t("Leftovers")
        case .updates: return t("Updates")
        case .intel: return t("Intel part")
        case .services: return t("Services")
        case .plugins: return t("Plug-ins")
        case .receipts: return t(".pkg receipts")
        default: return ""
        }
    }
    var action: String {
        switch self {
        case .cleaning: return t("Clean")
        case .maintenance: return t("Run now")
        case .uninstall: return t("Move to Trash")
        case .updates: return t("Update")
        case .intel: return t("Remove the Intel part")
        case .leftovers, .services, .plugins: return t("Remove")
        case .receipts: return t("Forget the receipt")
        case .hidden: return t("Apply")
        }
    }
    var intro: String {
        switch self {
        case .cleaning: return t("History and cookies are never checked at first.")
        case .maintenance: return t("Run these when something misbehaves. No personal file is touched.")
        case .uninstall: return t("Choose an app. It goes to the Trash with the checked files.")
        case .leftovers: return t("Files and permissions of apps that no longer seem installed. Open Details before checking.")
        case .updates: return t("Homebrew apps and packages together. Other apps update themselves.")
        case .intel: return t("Saves space on a Mac with Apple silicon. Each update brings back the full version.")
        case .services: return t("Programs that start on their own when you log in.")
        case .plugins: return t("Modules added to the system by apps.")
        case .receipts: return t("macOS keeps a receipt for each installer. Erasing it frees no space.")
        case .hidden: return t("Options missing from System Settings. Checked means on.")
        }
    }
    var empty: String {
        switch self {
        case .updates: return t("Everything is up to date.")
        case .uninstall: return t("Choose an app in the list.")
        default: return t("Nothing to report here.")
        }
    }
}

enum SortOrder: String, CaseIterable {
    case size, name, risk
    var label: String {
        switch self {
        case .size: return t("Size")
        case .name: return t("Name")
        case .risk: return t("Risk")
        }
    }
}

/// A list of items to check: scan, selection, execution, result.
@MainActor
final class ListModel: ObservableObject {
    let kind: ListKind
    let engine: Engine
    @Published var items: [Item] = []
    @Published var checked = Set<Op>()
    @Published var open = Set<String>()
    @Published var query = ""
    @Published var sort = SortOrder.size
    @Published var loading = false
    @Published var scanned = false
    @Published var step = ""                // target being processed
    @Published var outcomes: [Outcome] = []
    @Published var summary = ""
    @Published var warning = ""
    @Published var apps: [AppInfo] = []     // Uninstall screen
    @Published var app: AppInfo?
    private var original = Set<Op>()        // hidden settings already enabled
    private var scanNumber = 0

    init(kind: ListKind, engine: Engine) { self.kind = kind; self.engine = engine }

    // MARK: scan

    func scan() async {
        scanNumber += 1
        let number = scanNumber, engine = engine, kind = kind, app = app?.path
        loading = true
        if kind == .uninstall, app == nil {
            let list = await Task.detached { () -> [AppInfo] in
                let paths = engine.removableApps(), sizes = diskSizes(paths)
                return paths.map { AppInfo(path: $0, kb: sizes[$0] ?? 0, running: engine.isRunning($0)) }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }.value
            guard number == scanNumber else { return }
            apps = list
        }
        let (found, note) = await Task.detached { () -> ([Item], String) in
            switch kind {
            case .cleaning: return (engine.cleaning(), "")
            case .maintenance: return (engine.maintenance(), "")
            case .uninstall: return app.map { (engine.uninstallItems($0), engine.extensionWarning($0)) } ?? ([], "")
            case .leftovers: return (engine.leftovers(), "")
            case .updates: return (engine.updates(), "")
            case .intel: return (engine.intelApps(), "")
            case .services: return (engine.services(), "")
            case .plugins: return (engine.plugins(), "")
            case .receipts: return (engine.receipts(), "")
            case .hidden: return (engine.settingItems(), "")
            }
        }.value
        // A later scan may have started in the meantime
        guard number == scanNumber else { return }
        items = found
        warning = note
        checked = Set(found.filter { $0.on && $0.blocked.isEmpty }.flatMap(\.targets).map(\.op))
        original = kind == .hidden ? checked : []
        open = open.intersection(found.map(\.id))
        scanned = true
        loading = false
    }

    func choose(_ info: AppInfo) async {
        app = info; items = []; checked = []; outcomes = []; summary = ""; warning = ""
        await scan()
    }

    // MARK: selection

    var groups: [(name: String, items: [Item])] {
        let words = query.lowercased()
        let seen = items.filter { item in
            words.isEmpty || ([item.name, item.desc] + item.targets.map(\.label)).contains { $0.lowercased().contains(words) }
        }.sorted { a, b in
            switch sort {
            case .size where a.kb != b.kb: return a.kb > b.kb
            case .risk where a.risk != b.risk: return a.risk < b.risk
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
        // Groups keep the order of the scan
        var names: [String] = []
        for item in items where !names.contains(item.group) { names.append(item.group) }
        return names.compactMap { name in
            let part = seen.filter { $0.group == name }
            return part.isEmpty ? nil : (name, part)
        }
    }

    func binding(_ target: Target, of item: Item) -> Binding<Bool> {
        Binding(get: { self.checked.contains(target.op) }, set: { on in
            if on { self.checked.insert(target.op) } else { self.checked.remove(target.op) }
            if on, let other = self.items.first(where: { $0.id == item.exclusive }) { other.targets.forEach { self.checked.remove($0.op) } }
        })
    }

    func checkSafe() {
        checked = Set(items.filter { $0.risk == .safe && $0.blocked.isEmpty }.flatMap(\.targets).map(\.op))
    }

    /// Targets to process, in the order of the list.
    var chosen: [Target] {
        let all = items.flatMap(\.targets)
        guard kind == .hidden else { return all.filter { checked.contains($0.op) } }
        return all.filter { checked.contains($0.op) != original.contains($0.op) }.map { target in
            guard case .setting(let id, _) = target.op else { return target }
            return Target(op: .setting(id, checked.contains(target.op)))
        }
    }
    var chosenItems: [Item] { items.filter { item in item.targets.contains { checked.contains($0.op) } } }
    var chosenKB: Int { chosen.reduce(0) { $0 + $1.kb } }
    var worst: Risk { chosenItems.map(\.risk).max() ?? .safe }

    // MARK: execution

    func run() async {
        let engine = engine, targets = chosen, simulated = engine.dryRun
        guard !targets.isEmpty else { return }
        loading = true; summary = ""; outcomes = []
        if kind == .uninstall, let app, targets.contains(where: { $0.op == .trash(app.path) }), !simulated {
            step = t("Quitting %@", app.name)
            guard await Task.detached(operation: { engine.quit(app.path) }).value else {
                step = ""; loading = false
                summary = t("%@ is still open: nothing was done.", app.name)
                return
            }
        }
        let results = await Task.detached { () -> [Outcome] in
            func work(_ list: [Target]) -> [Outcome] {
                engine.perform(list) { label in Task { @MainActor in self.step = label } }
            }
            // The app first: if it does not go, its files and Homebrew record stay
            guard self.kind == .uninstall, let first = targets.first, case .trash(let path) = first.op, path.hasSuffix(".app") else { return work(targets) }
            let head = work([first])
            return head.allSatisfy(\.ok) ? head + work(Array(targets.dropFirst())) : head
        }.value
        outcomes = results
        step = ""
        summary = Self.describe(results, kind: kind, simulated: simulated)
        if simulated { loading = false; return }
        if kind == .uninstall, let app, !exists(app.path) { self.app = nil }
        await scan()
    }

    static func describe(_ results: [Outcome], kind: ListKind, simulated: Bool) -> String {
        // The disk check gives its conclusion, after the result of the other actions
        if !simulated, let disk = results.first(where: { $0.target.op == Engine.verifyDisk }) {
            let verdict = String(disk.message.prefix { $0 != "\n" }), others = results.filter { $0.target.op != Engine.verifyDisk }
            return others.isEmpty ? verdict : describe(others, kind: kind, simulated: false) + " " + verdict
        }
        let done = results.filter(\.ok), failed = results.count - done.count
        let kb = done.reduce(0) { $0 + $1.target.kb }
        var text: String
        if simulated { text = kb > 0 ? t("Simulation: %@ would be freed. Nothing was changed.", sizeText(kb)) : t("Simulation finished. Nothing was changed.") }
        else if done.isEmpty { text = t("Nothing was done.") }
        else if kb > 0, [.uninstall, .leftovers, .services, .plugins].contains(kind) { text = t("%@ moved to the Trash.", sizeText(kb)) }
        else if kb > 0 { text = t("%@ processed.", sizeText(kb)) }
        else { text = t("Done.") }
        if failed > 0 { text += " " + t("Failures: %@. Open the details.", String(failed)) }
        return text
    }
}

@MainActor
final class AppState: ObservableObject {
    let engine = Engine()
    @Published var lang = appLang
    @Published var page: Page = .home
    @Published var tabs: [Page: ListKind] = [:]
    @Published var dryRun = false { didSet { engine.dryRun = dryRun } }
    @Published var fullAccess = true
    @Published var health: [Reading] = []
    @Published var disk = DiskSpace()
    @Published var protected: [String] = []
    @Published var watching = Set<Engine.Watch>()
    private var models: [ListKind: ListModel] = [:]

    init() {
        appLang = Self.savedLanguage(engine)
        lang = appLang
        // Cleaning when the Time Machine disk is connected: removed from the app, and its service too
        engine.removeAgent("tm-clean")
        if Bundle.main.bundlePath.hasSuffix(".app") {
            for watch in Engine.Watch.allCases where engine.isBroken(watch) { try? engine.installAgent(watch) }
        }
        refresh()
    }

    static func savedLanguage(_ engine: Engine) -> String {
        let saved = (try? String(contentsOfFile: "\(engine.data)/lang", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if ["fr", "en"].contains(saved) { return saved }
        return Locale.preferredLanguages.first?.hasPrefix("fr") == true ? "fr" : "en"
    }

    func model(_ kind: ListKind) -> ListModel {
        if let known = models[kind] { return known }
        let new = ListModel(kind: kind, engine: engine)
        models[kind] = new
        return new
    }

    func tab(_ page: Page) -> ListKind? { tabs[page] ?? page.lists.first }

    func go(_ page: Page, _ tab: ListKind? = nil) {
        if let tab { tabs[page] = tab }
        self.page = page
    }

    func refresh() {
        fullAccess = engine.hasFullDiskAccess()
        protected = engine.protected
        watching = Set(Engine.Watch.allCases.filter(engine.watches))
        disk = engine.diskSpace()
    }

    func loadHealth() async {
        let engine = engine
        health = await Task.detached { engine.health() }.value
        refresh()
    }

    func setLang(_ value: String) {
        try? FileManager.default.createDirectory(atPath: engine.data, withIntermediateDirectories: true)
        try? value.write(toFile: "\(engine.data)/lang", atomically: true, encoding: .utf8)
        appLang = value
        models = [:]        // the lists hold translated texts: they are built again
        health = []
        lang = value
        Task { await loadHealth() }
    }

    func protect(_ paths: [String]) { paths.forEach { try? engine.protect($0) }; changedProtection() }
    func unprotect(_ path: String) { try? engine.unprotect(path); changedProtection() }
    private func changedProtection() {
        protected = engine.protected
        models = models.filter { $0.key == .hidden || $0.key == .maintenance }
        objectWillChange.send()
    }

    func watching(_ watch: Engine.Watch) -> Binding<Bool> {
        Binding(get: { self.watching.contains(watch) }, set: { on in
            try? self.engine.setWatch(watch, on)
            self.refresh()
        })
    }

    /// core-eraser://… link sent by an alert: changes screen, nothing else.
    func open(_ url: URL) {
        if url.host == "services" { go(.startup, .services); Task { await model(.services).scan() } } else { go(.home) }
    }
}
