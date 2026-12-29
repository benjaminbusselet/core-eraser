// Autorisations : qui a accès à quoi, effacement et liens vers Réglages Système.
import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension Permission.Kind {
    var title: String {
        switch self {
        case .missing: return t("Apps introuvables")
        case .shell: return t("Terminaux et scripts")
        case .other: return t("Autres apps")
        case .refused: return t("Accès refusés")
        }
    }
    var desc: String {
        switch self {
        case .missing: return t("Leur accès reste enregistré, mais Réglages Système ne les montre plus. Tu peux tout effacer.")
        case .shell: return t("Tout ce qu'ils lancent profite de leurs accès.")
        case .other: return t("Retire celles qui n'en ont pas besoin.")
        case .refused: return t("Aucun accès donné : rien à faire.")
        }
    }
    var color: Color { self == .missing || self == .shell ? .orange : .secondary }
}

/// Effacement en attente de confirmation.
private struct Clearing: Identifiable {
    let id = UUID()
    let title: String
    let targets: [Target]
    var note = ""
}

struct PermissionsView: View {
    @EnvironmentObject private var state: AppState
    @State private var list: [Permission]?
    @State private var loaded = false
    @State private var doubles: [NetworkDouble] = []
    @State private var groups = Set<String>()
    @State private var clearing: Clearing?
    @State private var busy = false
    @State private var results: [Outcome] = []
    @State private var summary = ""

    var body: some View {
        VStack(spacing: 0) {
            if !summary.isEmpty { resultBar }
            content.disabled(busy)
        }
        .task { await load() }
        // Relit la liste au retour des Réglages Système
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await load() } }
        .alert(clearing?.title ?? "", isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }), presenting: clearing) { item in
            Button(t("Effacer"), role: .destructive) { Task { await run(item) } }
            Button(t("Annuler"), role: .cancel) {}
        } message: { item in
            Text([item.note, t("L'app redemandera l'accès à son prochain besoin."), state.dryRun ? t("Simulation active : rien ne sera modifié sur ton Mac.") : ""]
                .filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Text(t("Clique sur un accès pour l'effacer ou ouvrir sa page dans Réglages Système.")).foregroundStyle(.secondary)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button(t("Choisir une autre app…")) { choose() }.help(t("Efface tous les accès d'une app, même absente de cette liste."))
                }
                if let list {
                    ForEach(Permission.Kind.allCases, id: \.self) { kind in
                        let rows = list.filter { $0.kind == kind }
                        if !rows.isEmpty {
                            header("\(kind.title) (\(rows.count))", kind.desc, kind.color)
                            ForEach(rows) { row($0); Divider() }
                        }
                    }
                } else if loaded {
                    Label(t("Liste illisible : donne d'abord l'accès complet au disque à Core-Eraser."), systemImage: "exclamationmark.triangle.fill").padding(.top, 20)
                }
                if loaded { categories; network }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func header(_ title: String, _ desc: String, _ color: Color = .secondary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(desc).font(.callout).foregroundStyle(color)
            Divider().padding(.top, 4)
        }
        .padding(.top, 22)
    }

    /// Catégories que macOS ne laisse pas lire.
    @ViewBuilder private var categories: some View {
        header(t("Autres catégories"), t("macOS ne laisse aucune app lire ces listes. Une catégorie cochée est vidée pour toutes les apps."))
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(accessGroups, id: \.name) { group in
                Toggle(t(group.name), isOn: Binding(get: { groups.contains(group.name) }, set: { if $0 { groups.insert(group.name) } else { groups.remove(group.name) } }))
                    .toggleStyle(.checkbox)
            }
        }
        .padding(.vertical, 10)
        HStack {
            Button(t("Vider les catégories cochées")) {
                let chosen = accessGroups.filter { groups.contains($0.name) }
                clearing = Clearing(title: t("Vider ces catégories pour toutes les apps ?"), targets: chosen.flatMap(\.services).map { Target(op: .access($0, "")) },
                                    note: chosen.map { t($0.name) }.joined(separator: ", ") + ".")
            }
            .disabled(groups.isEmpty)
            Button(t("Ouvrir les réglages")) { openSettings("") }
        }
    }

    @ViewBuilder private var network: some View {
        if !doubles.isEmpty {
            header(t("Doublons du réseau local"), t("Ouvre Réglages Système, puis Réseau local, pour les retirer avec le bouton « − »."))
            ForEach(doubles) { item in
                let path = state.engine.locate(item.client)
                HStack(spacing: 10) {
                    icon(path)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(path.map(shortName) ?? item.client).font(.headline)
                        Text(t("Lignes : %@, dont copies temporaires : %@", String(item.entries), String(item.copies.count))).font(.callout).foregroundStyle(.secondary)
                    }
                    .help(item.copies.joined(separator: "\n"))
                    Spacer(minLength: 12)
                    Button(t("Ouvrir les réglages")) { openSettings("?Privacy_LocalNetwork") }
                }
                .padding(.vertical, 8)
                Divider()
            }
        }
    }

    private var resultBar: some View {
        let failed = results.filter { !$0.ok }
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Label(summary, systemImage: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.headline)
                ForEach(failed) { Text("✗ \($0.target.label)\n    \($0.message)").font(.system(.callout, design: .monospaced)).textSelection(.enabled) }
            }
            Spacer()
            Button(t("Fermer")) { summary = ""; results = [] }
        }
        .padding(.horizontal, 20).padding(.vertical, 10).background((failed.isEmpty ? Color.green : .orange).opacity(0.16))
    }

    private func openSettings(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security" + page) { NSWorkspace.shared.open(url) }
    }

    private func clearAll(_ client: String, _ name: String) {
        clearing = Clearing(title: t("Effacer tous les accès de %@ ?", name), targets: [Target(op: .access("All", client))],
                            note: t("Caméra, micro, photos et dossiers compris."))
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        clearAll(bundleID(path), shortName(path))
    }

    private func run(_ item: Clearing) async {
        let engine = state.engine, simulated = state.dryRun
        busy = true; summary = ""
        let done = await Task.detached { engine.perform(item.targets) }.value
        results = done
        let failed = done.filter { !$0.ok }.count
        summary = failed > 0 ? t("Échecs : %@.", String(failed)) : simulated ? t("Simulation terminée. Rien n'a été modifié.") : t("Accès effacés.")
        if failed == 0, !simulated { groups = [] }
        await load()
        busy = false
    }

    private func load() async {
        let engine = state.engine
        (list, doubles) = await Task.detached { (engine.permissions(), engine.networkDoubles()) }.value
        loaded = true
    }

    private func row(_ item: Permission) -> some View {
        // Core-Eraser garde ses accès ; un programme sans app ne se retire que dans Réglages Système
        let canClear = state.engine.refusal(clearing: "All", of: item.client) == nil
        return HStack(spacing: 10) {
            icon(item.path)
            // Trop d'accès pour une seule ligne : ils passent sous le nom
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { names(item).fixedSize(); Spacer(minLength: 12); accesses(item, item.access, canClear) }
                stacked(item, by: 4, canClear)
                stacked(item, by: 2, canClear)
            }
            Button(t("Tout effacer")) { clearAll(item.client, item.name) }
                .fixedSize().disabled(!canClear).accessibilityLabel(t("Tout effacer") + " : " + item.name)
                .help(canClear ? "" : t("À retirer dans Réglages Système."))
        }
        .padding(.vertical, 8)
    }

    private func names(_ item: Permission) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name).font(.headline)
            if item.path != nil { Text(item.client).font(.callout).foregroundStyle(.secondary) }
        }
        .textSelection(.enabled)
    }

    private func stacked(_ item: Permission, by count: Int, _ canClear: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            names(item).lineLimit(1).truncationMode(.middle)
            ForEach(Array(stride(from: 0, to: item.access.count, by: count)), id: \.self) { start in
                HStack(spacing: 10) { accesses(item, Array(item.access[start..<min(start + count, item.access.count)]), canClear) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func accesses(_ item: Permission, _ list: [Access], _ canClear: Bool) -> some View {
        // Un accès refusé à côté d'un accès donné est barré
        ForEach(list) { access in
            Menu {
                if canClear {
                    Button(t("Effacer")) {
                        clearing = Clearing(title: t("Effacer l'accès « %@ » de %@ ?", access.name, item.name),
                                            targets: [Target(op: .access(access.service.replacingOccurrences(of: "kTCCService", with: ""), item.client))])
                    }
                }
                // App introuvable : sa page ne la montrerait pas
                if item.path != nil { Button(t("Ouvrir les réglages")) { NSWorkspace.shared.open(access.settings) } }
            } label: { Text(access.name).strikethrough(!access.allowed) }
                .fixedSize().accessibilityLabel("\(item.name) : \(access.name)")
        }
    }

    private func icon(_ path: String?) -> some View {
        Group {
            if let path { Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable() } else { Image(systemName: "questionmark.app.dashed").resizable().foregroundStyle(.secondary) }
        }
        .frame(width: 28, height: 28).accessibilityHidden(true)
    }
}
