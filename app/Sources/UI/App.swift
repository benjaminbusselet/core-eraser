// Fenêtre principale, accueil, réseau et réglages.
import SwiftUI
import AppKit

@main
enum Main {
    static func main() {
        // Lancée par launchd pour une surveillance : pas de fenêtre
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--run") {
            let engine = Engine()
            appLang = MainActor.assumeIsolated { AppState.savedLanguage(engine) }
            switch args.dropFirst(index + 1).first {
            case "sentinel-check": engine.trashCheck()
            case "startup-check": engine.startupCheck()
            default: break
            }
            exit(0)
        }
        CoreEraserApp.main()
    }
}

struct CoreEraserApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("Core-Eraser") {
            ContentView().environmentObject(state).frame(minWidth: 860, minHeight: 540)
                .onOpenURL { state.open($0) }.handlesExternalEvents(preferring: ["*"], allowing: ["*"])   // jamais de seconde fenêtre
        }
        .defaultSize(width: 1120, height: 760)
        Settings { SettingsView().environmentObject(state) }
    }
}

struct ContentView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: Binding(get: { state.page }, set: { if let page = $0 { state.go(page) } })) { page in
                Label(page.title, systemImage: page.icon).tag(page)
            }
            .navigationSplitViewColumnWidth(min: 215, ideal: 230)
            .safeAreaInset(edge: .bottom, alignment: .leading) { SettingsButton().padding(14) }
        } detail: {
            VStack(spacing: 0) {
                if state.dryRun {
                    Label(t("Simulation active : rien ne sera modifié sur ton Mac."), systemImage: "eye.trianglebadge.exclamationmark")
                        .font(.headline).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.orange.opacity(0.18))
                }
                if !state.fullAccess { AccessBanner() }
                switch state.page {
                case .home: HomeView()
                case .network: NetworkView()
                case .permissions: PermissionsView()
                default:
                    if let kind = state.tab(state.page) {
                        let model = state.model(kind)
                        ItemListView(page: state.page, model: model).id(ObjectIdentifier(model))
                    }
                }
            }
            .navigationTitle(state.page.title)
        }
        .toolbar {
            Toggle(t("Simulation"), isOn: $state.dryRun).toggleStyle(.checkbox).padding(.horizontal, 8).help(t("Montre ce qui serait fait, sans rien modifier."))
        }
        // Revérifie au retour des Réglages Système
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.refresh() }
    }
}

struct SettingsButton: View {
    var body: some View {
        let label = Label(t("Réglages"), systemImage: "gearshape")
        if #available(macOS 14, *) {
            SettingsLink { label }.buttonStyle(.plain)
        } else {
            Button { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) } label: { label }.buttonStyle(.plain)
        }
    }
}

struct AccessBanner: View {
    var body: some View {
        HStack {
            Label(t("L'accès complet au disque manque : la Corbeille et certaines données d'apps restent invisibles."), systemImage: "exclamationmark.triangle.fill")
            Spacer()
            Button(t("Ouvrir les réglages")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
            }
        }
        .padding(10).background(.yellow.opacity(0.18))
    }
}

/// Pastille de couleur, toujours avec un texte.
struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption).padding(.horizontal, 9).padding(.vertical, 3).background(color.opacity(0.18), in: Capsule()).fixedSize()
    }
}

struct HomeView: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        HomeContent(cleaning: state.model(.cleaning), leftovers: state.model(.leftovers), updates: state.model(.updates))
            .id(state.lang)
    }
}

struct HomeContent: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject var cleaning: ListModel
    @ObservedObject var leftovers: ListModel
    @ObservedObject var updates: ListModel

    private var safeKB: Int { cleaning.items.filter { $0.risk == .safe && $0.blocked.isEmpty }.reduce(0) { $0 + $1.kb } }
    private var busy: Bool { cleaning.loading || leftovers.loading || updates.loading }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 12) {
                    if cleaning.scanned {
                        Text(sizeText(safeKB)).font(.system(size: 46, weight: .bold)).monospacedDigit()
                        Text(t("peuvent être libérés sans danger")).font(.title3)
                    } else {
                        Text(t("Analyse en cours…")).font(.system(size: 34, weight: .bold))
                        Text(t("Rien n'est modifié pendant l'analyse.")).font(.title3)
                    }
                    DiskBar(disk: state.disk, reclaim: safeKB)
                    HStack {
                        Button(t("Voir et nettoyer")) { state.go(.cleaning) }.buttonStyle(.borderedProminent)
                        Button(t("Analyser de nouveau")) { Task { await scan() } }.disabled(busy)
                        if busy { ProgressView().controlSize(.small) }
                    }
                    .controlSize(.large)
                }
                HStack(alignment: .top, spacing: 36) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(t("À faire en premier")).font(.title3.bold()).padding(.bottom, 6)
                        row(t("Vider les caches"), cleaning, cleaning.items.filter { $0.risk == .safe && $0.blocked.isEmpty }.count, .cleaning, nil)
                        row(t("Regarder les restes d'apps supprimées"), leftovers, leftovers.items.count, .apps, .leftovers)
                        row(t("Installer les mises à jour"), updates, updates.items.count, .apps, .updates)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(t("État du Mac")).font(.title3.bold()).padding(.bottom, 6)
                        if state.health.isEmpty { ProgressView().controlSize(.small).padding(.vertical, 10) }
                        ForEach(state.health) { reading in
                            HStack {
                                Text(reading.name)
                                Spacer()
                                Badge(text: reading.value, color: reading.good.map { $0 ? .green : .orange } ?? .gray)
                            }
                            .padding(.vertical, 8)
                            Divider()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(28)
        }
        .task {
            if state.health.isEmpty { await state.loadHealth() }
            await scan(onlyMissing: true)
        }
    }

    private func scan(onlyMissing: Bool = false) async {
        await withTaskGroup(of: Void.self) { group in
            for model in [cleaning, leftovers, updates] where !model.loading && !(onlyMissing && model.scanned) {
                group.addTask { await model.scan() }
            }
        }
        state.refresh()
    }

    @ViewBuilder private func row(_ name: String, _ model: ListModel, _ count: Int, _ page: Page, _ tab: ListKind?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text(!model.scanned ? t("Analyse en cours…") : count == 0 ? t("Rien à faire") : t("Éléments : %@", String(count))).foregroundStyle(.secondary)
            }
            Spacer()
            Button(t("Ouvrir")) { state.go(page, tab) }.accessibilityLabel(t("Ouvrir") + " : " + name)
        }
        .padding(.vertical, 9)
        Divider()
    }
}

struct DiskBar: View {
    let disk: DiskSpace
    let reclaim: Int

    var body: some View {
        let total = Double(max(disk.total, 1)), part = Double(min(reclaim, disk.used))
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { box in
                HStack(spacing: 0) {
                    Rectangle().fill(.secondary).frame(width: box.size.width * (Double(disk.used) - part) / total)
                    Rectangle().fill(Color.accentColor).frame(width: box.size.width * part / total)
                    Rectangle().fill(.quaternary)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .frame(height: 30)
            HStack(spacing: 22) {
                Text(t("Utilisé : %@", sizeText(disk.used)))
                Label(t("À libérer"), systemImage: "square.fill").foregroundStyle(Color.accentColor)
                Text(t("Libre : %@ sur %@", sizeText(disk.free), sizeText(disk.total)))
            }
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct NetworkView: View {
    @EnvironmentObject private var state: AppState
    @State private var results: [Int: String] = [:]
    @State private var running: Int?
    @State private var site = "apple.com"

    var body: some View {
        Form {
            test(0, t("Diagnostic"), t("Serveurs DNS, proxys et ajouts dans /etc/hosts.")) { $0.networkReport() }
            Section {
                TextField(t("Site à tester"), text: $site)
                row(1, t("Test DNS"), t("Adresse du site et temps pour la trouver.")) { [site] in $0.dnsTest(site) }
            }
            test(2, t("Test de débit"), t("Environ 20 secondes. Utilise ta connexion.")) { $0.speedTest() }
        }
        .formStyle(.grouped)
    }

    private func test(_ id: Int, _ name: String, _ desc: String, _ work: @escaping @Sendable (Engine) -> String) -> some View {
        Section { row(id, name, desc, work) }
    }

    @ViewBuilder private func row(_ id: Int, _ name: String, _ desc: String, _ work: @escaping @Sendable (Engine) -> String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) { Text(name).font(.headline); Text(desc).foregroundStyle(.secondary) }
            Spacer()
            if running == id { ProgressView().controlSize(.small) }
            Button(t("Lancer")) {
                running = id
                let engine = state.engine
                Task { results[id] = await Task.detached { work(engine) }.value; running = nil }
            }
            .disabled(running != nil).accessibilityLabel(t("Lancer") + " : " + name)
        }
        if let text = results[id] { Text(text).textSelection(.enabled) }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Form {
            Picker(t("Langue"), selection: Binding(get: { state.lang }, set: { state.setLang($0) })) {
                Text("Français").tag("fr")
                Text("English").tag("en")
            }
            Toggle(isOn: state.watching(.trash)) {
                Text(t("Surveiller la Corbeille"))
                Text(t("Signale les fichiers laissés par une app que tu jettes.")).foregroundStyle(.secondary)
            }
            Toggle(isOn: state.watching(.startup)) {
                Text(t("Surveiller le démarrage"))
                Text(t("Alerte quand un programme s'ajoute pour se lancer tout seul.")).foregroundStyle(.secondary)
            }
            Section(t("Éléments protégés : jamais signalés, jamais supprimés")) {
                ForEach(state.protected, id: \.self) { path in
                    HStack {
                        Text(tilde(path)).lineLimit(1).truncationMode(.middle).help(path)
                        Spacer()
                        Button(t("Retirer")) { state.unprotect(path) }.accessibilityLabel(t("Retirer") + " : " + tilde(path))
                    }
                }
                Button(t("Ajouter…")) { add() }
            }
        }
        .formStyle(.grouped).frame(width: 560, height: 480)
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        if panel.runModal() == .OK { state.protect(panel.urls.map(\.path)) }
    }
}
