// Main window, home, network and settings.
import SwiftUI
import AppKit

@main
enum Main {
    static func main() {
        // Started by launchd for a watch: no window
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
            ContentView().environmentObject(state).frame(minWidth: 1000, minHeight: 540)
                .onOpenURL { state.open($0) }.handlesExternalEvents(preferring: ["*"], allowing: ["*"])   // never a second window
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
                    Label(t("Simulation on: nothing will change on your Mac."), systemImage: "eye.trianglebadge.exclamationmark")
                        .font(.headline).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.orange.opacity(0.18))
                }
                if !state.fullAccess { AccessBanner() }
                switch state.page {
                case .home: HomeView()
                case .network: NetworkView()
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
            Toggle(t("Simulation"), isOn: $state.dryRun).toggleStyle(.checkbox).padding(.horizontal, 8).help(t("Shows what would be done, without changing anything."))
        }
        // Checks again when coming back from System Settings
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.refresh() }
    }
}

struct SettingsButton: View {
    var body: some View {
        let label = Label(t("Settings"), systemImage: "gearshape")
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
            Label(t("Full Disk Access is missing: the Trash and some app data stay hidden."), systemImage: "exclamationmark.triangle.fill")
            Spacer()
            Button(t("Open settings")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
            }
        }
        .padding(10).background(.yellow.opacity(0.18))
    }
}

/// Colored dot, always with a text.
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
                        Text(t("can be freed safely")).font(.title3)
                    } else {
                        Text(t("Scanning…")).font(.system(size: 34, weight: .bold))
                        Text(t("Nothing changes during the scan.")).font(.title3)
                    }
                    DiskBar(disk: state.disk, reclaim: safeKB)
                    HStack {
                        Button(t("Review and clean")) { state.go(.cleaning) }.buttonStyle(.borderedProminent)
                        Button(t("Scan again")) { Task { await scan() } }.disabled(busy)
                        if busy { ProgressView().controlSize(.small) }
                    }
                    .controlSize(.large)
                }
                HStack(alignment: .top, spacing: 36) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(t("Do first")).font(.title3.bold()).padding(.bottom, 6)
                        row(t("Empty the caches"), cleaning, cleaning.items.filter { $0.risk == .safe && $0.blocked.isEmpty }.count, .cleaning, nil)
                        row(t("Review leftovers of deleted apps"), leftovers, leftovers.items.count, .apps, .leftovers)
                        row(t("Install updates"), updates, updates.items.count, .apps, .updates)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(t("Mac status")).font(.title3.bold()).padding(.bottom, 6)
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
                Text(!model.scanned ? t("Scanning…") : count == 0 ? t("Nothing to do") : t("Items: %@", String(count))).foregroundStyle(.secondary)
            }
            Spacer()
            Button(t("Open")) { state.go(page, tab) }.accessibilityLabel(t("Open") + " : " + name)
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
                Text(t("Used: %@", sizeText(disk.used)))
                Label(t("Can be freed"), systemImage: "square.fill").foregroundStyle(Color.accentColor)
                Text(t("Free: %@ of %@", sizeText(disk.free), sizeText(disk.total)))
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
            test(0, t("Diagnostics"), t("DNS servers, proxies and lines added to /etc/hosts.")) { $0.networkReport() }
            Section {
                TextField(t("Site to test"), text: $site)
                row(1, t("DNS test"), t("The site's address and the time to find it.")) { [site] in $0.dnsTest(site) }
            }
            test(2, t("Speed test"), t("About 20 seconds. Uses your connection.")) { $0.speedTest() }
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
            Button(t("Run")) {
                running = id
                let engine = state.engine
                Task { results[id] = await Task.detached { work(engine) }.value; running = nil }
            }
            .disabled(running != nil).accessibilityLabel(t("Run") + " : " + name)
        }
        if let text = results[id] { Text(text).textSelection(.enabled) }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Form {
            Picker(t("Language"), selection: Binding(get: { state.lang }, set: { state.setLang($0) })) {
                Text("Français").tag("fr")
                Text("English").tag("en")
            }
            Toggle(isOn: state.watching(.trash)) {
                Text(t("Watch the Trash"))
                Text(t("Reports files left by an app you throw away.")).foregroundStyle(.secondary)
            }
            Toggle(isOn: state.watching(.startup)) {
                Text(t("Watch startup"))
                Text(t("Alerts when a program is added to start on its own.")).foregroundStyle(.secondary)
            }
            Section(t("Protected items: never reported, never deleted")) {
                ForEach(state.protected, id: \.self) { path in
                    HStack {
                        Text(tilde(path)).lineLimit(1).truncationMode(.middle).help(path)
                        Spacer()
                        Button(t("Remove")) { state.unprotect(path) }.accessibilityLabel(t("Remove") + " : " + tilde(path))
                    }
                }
                Button(t("Add…")) { add() }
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
