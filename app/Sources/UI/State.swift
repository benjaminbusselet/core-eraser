// État de l'app : langue, simulation, écrans et leurs listes.
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case home, cleaning, maintenance, apps, startup, permissions, hidden, network
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return t("Accueil")
        case .cleaning: return t("Nettoyage")
        case .maintenance: return t("Maintenance")
        case .apps: return t("Applications")
        case .startup: return t("Démarrage et extensions")
        case .permissions: return t("Autorisations")
        case .hidden: return t("Réglages cachés")
        case .network: return t("Réseau")
        }
    }
    var icon: String {
        switch self {
        case .home: return "house"
        case .cleaning: return "sparkles"
        case .maintenance: return "wrench.adjustable"
        case .apps: return "square.grid.2x2"
        case .startup: return "power"
        case .permissions: return "hand.raised"
        case .hidden: return "eye"
        case .network: return "network"
        }
    }
    var lists: [ListKind] {
        switch self {
        case .home, .permissions, .network: return []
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
        case .uninstall: return t("Désinstaller")
        case .leftovers: return t("Restes")
        case .updates: return t("Mises à jour")
        case .intel: return t("Partie Intel")
        case .services: return t("Services")
        case .plugins: return t("Plug-ins")
        case .receipts: return t("Traces .pkg")
        default: return ""
        }
    }
    var action: String {
        switch self {
        case .cleaning: return t("Nettoyer")
        case .maintenance: return t("Exécuter")
        case .uninstall, .leftovers: return t("Mettre à la Corbeille")
        case .updates: return t("Mettre à jour")
        case .intel: return t("Retirer la partie Intel")
        case .services, .plugins: return t("Retirer")
        case .receipts: return t("Effacer la trace")
        case .hidden: return t("Appliquer")
        }
    }
    var intro: String {
        switch self {
        case .cleaning: return t("Historique et cookies ne sont jamais cochés au départ.")
        case .maintenance: return t("À lancer quand quelque chose fonctionne mal. Aucun fichier personnel n'est touché.")
        case .uninstall: return t("Choisis une app. Elle part à la Corbeille avec les fichiers cochés.")
        case .leftovers: return t("Fichiers d'apps qui ne semblent plus installées. Ouvre Détails avant de cocher.")
        case .updates: return t("Apps et paquets Homebrew réunis. Les autres apps se mettent à jour elles-mêmes.")
        case .intel: return t("Pour gagner de la place sur un Mac à puce Apple. Chaque mise à jour remet la version complète.")
        case .services: return t("Programmes lancés tout seuls à l'ouverture de ta session.")
        case .plugins: return t("Modules ajoutés au système par des apps.")
        case .receipts: return t("macOS garde une trace de chaque installateur. L'effacer ne libère pas de place.")
        case .hidden: return t("Options absentes des Réglages Système. Coché veut dire activé.")
        }
    }
    var empty: String {
        switch self {
        case .updates: return t("Tout est à jour.")
        case .uninstall: return t("Choisis une app dans la liste.")
        default: return t("Rien à signaler ici.")
        }
    }
}

enum SortOrder: String, CaseIterable {
    case size, name, risk
    var label: String {
        switch self {
        case .size: return t("Taille")
        case .name: return t("Nom")
        case .risk: return t("Risque")
        }
    }
}

/// Une liste d'éléments à cocher : analyse, sélection, exécution, résultat.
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
    @Published var step = ""                // cible en cours de traitement
    @Published var outcomes: [Outcome] = []
    @Published var summary = ""
    @Published var warning = ""
    @Published var apps: [AppInfo] = []     // écran Désinstaller
    @Published var app: AppInfo?
    private var original = Set<Op>()        // réglages cachés déjà actifs
    private var scanNumber = 0

    init(kind: ListKind, engine: Engine) { self.kind = kind; self.engine = engine }

    // MARK: analyse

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
        // Une analyse plus récente a pu partir entre-temps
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

    // MARK: sélection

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
        // Les groupes gardent l'ordre de l'analyse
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

    /// Cibles à traiter, dans l'ordre de la liste.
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

    // MARK: exécution

    func run() async {
        let engine = engine, targets = chosen, simulated = engine.dryRun
        guard !targets.isEmpty else { return }
        loading = true; summary = ""; outcomes = []
        if kind == .uninstall, let app, targets.contains(where: { $0.op == .trash(app.path) }), !simulated {
            step = t("Fermeture de %@", app.name)
            guard await Task.detached(operation: { engine.quit(app.path) }).value else {
                step = ""; loading = false
                summary = t("%@ est encore ouverte : rien n'a été fait.", app.name)
                return
            }
        }
        let results = await Task.detached { () -> [Outcome] in
            func work(_ list: [Target]) -> [Outcome] {
                engine.perform(list) { label in Task { @MainActor in self.step = label } }
            }
            // L'app d'abord : si elle ne part pas, ses fichiers et sa fiche Homebrew restent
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
        // La vérification du disque donne sa conclusion, à la suite du résultat des autres actions
        if !simulated, let disk = results.first(where: { $0.target.op == Engine.verifyDisk }) {
            let verdict = String(disk.message.prefix { $0 != "\n" }), others = results.filter { $0.target.op != Engine.verifyDisk }
            return others.isEmpty ? verdict : describe(others, kind: kind, simulated: false) + " " + verdict
        }
        let done = results.filter(\.ok), failed = results.count - done.count
        let kb = done.reduce(0) { $0 + $1.target.kb }
        var text: String
        if simulated { text = kb > 0 ? t("Simulation : %@ seraient libérés. Rien n'a été modifié.", sizeText(kb)) : t("Simulation terminée. Rien n'a été modifié.") }
        else if done.isEmpty { text = t("Rien n'a été fait.") }
        else if kb > 0, [.uninstall, .leftovers, .services, .plugins].contains(kind) { text = t("%@ mis à la Corbeille.", sizeText(kb)) }
        else if kb > 0 { text = t("%@ traités.", sizeText(kb)) }
        else { text = t("Terminé.") }
        if failed > 0 { text += " " + t("Échecs : %@. Ouvre le détail.", String(failed)) }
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
        // Nettoyage au branchement du disque Time Machine : retiré de l'app, son service aussi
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
        models = [:]        // les listes portent des textes traduits : elles sont refaites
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

    /// Lien core-eraser://… envoyé par une alerte : change d'écran, rien d'autre.
    func open(_ url: URL) {
        if url.host == "services" { go(.startup, .services); Task { await model(.services).scan() } } else { go(.home) }
    }
}
