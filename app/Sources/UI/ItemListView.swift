// Liste d'éléments à cocher, avec Détails, confirmation et résultat.
import SwiftUI
import AppKit

extension Risk {
    var label: String {
        switch self {
        case .safe: return t("Sans danger")
        case .check: return t("À vérifier")
        case .danger: return t("Délicat")
        }
    }
    var color: Color {
        switch self {
        case .safe: return .green
        case .check: return .orange
        case .danger: return .red
        }
    }
}

struct ItemListView: View {
    @EnvironmentObject private var state: AppState
    let page: Page
    @ObservedObject var model: ListModel
    @State private var asking = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if !model.summary.isEmpty { ResultBar(model: model) }
            if model.kind == .uninstall {
                HSplitView { appList.frame(minWidth: 220, idealWidth: 270, maxWidth: 360); list.frame(minWidth: 420, maxWidth: .infinity) }
            } else { list }
            footer
        }
        .task { if !model.scanned && !model.loading { await model.scan() } }
        .sheet(isPresented: $asking) { ConfirmView(model: model) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.kind.intro).foregroundStyle(.secondary)
            HStack {
                if page.lists.count > 1 {
                    Picker("", selection: Binding(get: { model.kind }, set: { state.go(page, $0) })) {
                        ForEach(page.lists, id: \.self) { Text($0.tab).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Spacer()
                TextField(t("Rechercher"), text: $model.query).textFieldStyle(.roundedBorder).frame(width: 170)
                Picker(t("Tri"), selection: $model.sort) { ForEach(SortOrder.allCases, id: \.self) { Text($0.label).tag($0) } }.fixedSize()
                Button { Task { await model.scan() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(model.loading).help(t("Analyser de nouveau")).accessibilityLabel(t("Analyser de nouveau"))
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private var appList: some View {
        List(model.apps.filter { model.query.isEmpty || $0.name.localizedCaseInsensitiveContains(model.query) || $0 == model.app },
             selection: Binding(get: { model.app }, set: { app in if let app, app != model.app { Task { await model.choose(app) } } })) { app in
            HStack {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 28, height: 28)
                Text(app.name).lineLimit(1)
                if app.running { Circle().fill(.green).frame(width: 7, height: 7).help(t("Ouverte")).accessibilityLabel(t("Ouverte")) }
                Spacer()
                Text(sizeText(app.kb)).monospacedDigit().foregroundStyle(.secondary)
            }
            .tag(app)
        }
        .disabled(!model.step.isEmpty)
    }

    private var list: some View {
        // Pas de List : elle garde parfois l'ancienne hauteur des lignes quand leur contenu change
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !model.warning.isEmpty { Label(model.warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(.vertical, 8) }
                ForEach(model.kind == .uninstall ? appGroups : model.groups, id: \.name) { group in
                    groupHeader(group.name, group.items)
                    Divider()
                    ForEach(group.items) { ItemRow(item: $0, model: model); Divider() }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(!model.step.isEmpty)
        .overlay {
            if model.items.isEmpty {
                if model.loading { ProgressView(t("Analyse en cours…")) } else if model.scanned { Text(model.kind.empty).font(.title3).foregroundStyle(.secondary) }
            }
        }
    }

    /// Titre de catégorie : sa case coche toutes les lignes affichées, avec un tiret si une partie seulement l'est.
    private func groupHeader(_ name: String, _ items: [Item]) -> some View {
        let sources = model.kind == .hidden ? [] : items.flatMap { item in item.groupTargets.map { model.binding($0, of: item) } }
        let kb = items.reduce(0) { $0 + $1.kb }
        let title = Text(name).font(.callout.bold()).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
        return HStack(spacing: 12) {
            if sources.isEmpty { title } else { Toggle(sources: sources, isOn: \.self) { title }.toggleStyle(.checkbox) }
            Spacer()
            // Aligné sur la colonne des tailles, à gauche des boutons Détails
            if kb > 0 { Text(sizeText(kb)).font(.callout.bold()).monospacedDigit().foregroundStyle(.secondary).padding(.trailing, 96) }
        }
        .padding(.top, 18).padding(.bottom, 6)
    }

    /// Dans Désinstaller, la recherche porte sur les apps, pas sur leurs fichiers.
    private var appGroups: [(name: String, items: [Item])] {
        var names: [String] = []
        for item in model.items where !names.contains(item.group) { names.append(item.group) }
        return names.map { name in (name, model.items.filter { $0.group == name }) }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                let count = model.kind == .hidden ? model.chosen.count : model.chosenItems.count
                let text = model.kind == .hidden ? t("Réglages à changer : %@", String(count)) : t("Éléments cochés : %@", String(count))
                Text(model.chosenKB > 0 ? "\(text), \(sizeText(model.chosenKB))" : text).font(.headline).monospacedDigit()
                Text(!model.step.isEmpty ? model.step : hint).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if model.loading && !model.items.isEmpty { ProgressView().controlSize(.small) }
            Spacer()
            if model.kind == .hidden {
                Button(t("Valeurs d'origine")) {
                    let engine = state.engine
                    Task { if !engine.dryRun { await Task.detached { engine.restoreSettings() }.value }; await model.scan() }
                }
                .disabled(state.dryRun).help(t("Annule tous les changements faits ici par Core-Eraser."))
            } else {
                Button(t("Cocher le sans danger")) { model.checkSafe() }.disabled(model.items.isEmpty)
            }
            Button(model.kind.action) { asking = true }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(model.chosen.isEmpty || model.loading)
        }
        .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
    }

    private var hint: String {
        if model.chosen.isEmpty { return t("Rien n'est sélectionné.") }
        switch model.worst {
        case .safe: return t("Sélection sans danger.")
        case .check: return t("La sélection contient un élément à vérifier.")
        case .danger: return t("La sélection contient un élément délicat.")
        }
    }
}

struct ItemRow: View {
    let item: Item
    @ObservedObject var model: ListModel
    /// Colonne étroite : la pastille passe sous le texte, qui garde toute la largeur.
    private var narrow: Bool { model.kind == .uninstall }
    private var isOpen: Bool { model.open.contains(item.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                // Case à trois états : tout, une partie, rien
                if item.targets.isEmpty { title } else {
                    Toggle(sources: item.targets.map { model.binding($0, of: item) }, isOn: \.self) { title }
                        .toggleStyle(.checkbox).disabled(!item.blocked.isEmpty)
                }
                if item.targets.isEmpty, item.id.hasSuffix(".app") {
                    // Mise à jour que seule l'app sait faire
                    Button(t("Ouvrir")) { NSWorkspace.shared.open(URL(fileURLWithPath: item.id)) }.accessibilityLabel(t("Ouvrir") + " : " + item.name)
                } else {
                    if !narrow { badge }
                    Text(item.kb > 0 ? sizeText(item.kb) : "").monospacedDigit().frame(width: 72, alignment: .trailing)
                    Button(isOpen ? t("Masquer") : t("Détails")) { if isOpen { model.open.remove(item.id) } else { model.open.insert(item.id) } }
                        .frame(width: 84, alignment: .trailing).disabled(item.targets.isEmpty && item.info.isEmpty)
                        .accessibilityLabel((isOpen ? t("Masquer") : t("Détails")) + " : " + item.name)
                }
            }
            if isOpen { details }
        }
        .padding(.vertical, 8)
    }

    private var badge: some View { Badge(text: item.risk.label, color: item.risk.color) }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name).font(.headline).lineLimit(2).truncationMode(.middle)
            Text(item.desc).foregroundStyle(.secondary)
            if !item.blocked.isEmpty { Text(item.blocked).foregroundStyle(.orange) }
            if narrow { badge.padding(.top, 2) }
        }
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            ShortScroll(count: item.targets.count + item.info.count, limit: 8, height: 260) {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(item.targets.sorted { $0.kb > $1.kb }) { target in
                        HStack {
                            if item.targets.count > 1 {
                                Toggle(target.label, isOn: model.binding(target, of: item)).labelsHidden().toggleStyle(.checkbox).disabled(!item.blocked.isEmpty)
                            }
                            Text(target.path == nil && !target.label.hasPrefix("com.apple") ? t("Commande : %@", target.label) : target.label)
                                .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            Spacer()
                            if target.kb > 0 { Text(sizeText(target.kb)).monospacedDigit().foregroundStyle(.secondary) }
                            if let path = target.path {
                                Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                                    .controlSize(.small).accessibilityLabel(t("Montrer dans le Finder") + " : " + target.label)
                            }
                        }
                    }
                    ForEach(item.info, id: \.self) { Text($0).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled) }
                }
            }
            Text(item.fate).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10)).padding(.leading, 26)
    }
}

/// Liste courte : affichée en entier. Liste longue : défile dans un cadre fermé par un trait.
struct ShortScroll<Content: View>: View {
    let count: Int
    let limit: Int
    let height: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        if count > limit {
            ScrollView { content }.frame(height: height)
            Divider()
        } else { content.fixedSize(horizontal: false, vertical: true) }
    }
}

/// Liste exacte de ce qui va être traité, avant d'agir.
struct ConfirmView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: ListModel

    var body: some View {
        let targets = model.chosen
        VStack(alignment: .leading, spacing: 12) {
            Text(model.kind.action + (appLang == "fr" ? " ?" : "?")).font(.title2.bold())
            Text(model.chosenKB > 0 ? t("Total : %@", sizeText(model.chosenKB)) : t("Éléments : %@", String(targets.count))).foregroundStyle(.secondary)
            if state.dryRun { Text(t("Simulation active : rien ne sera modifié sur ton Mac.")).bold() }
            if model.kind == .uninstall, model.app?.running == true { Label(t("L'app est ouverte : elle sera fermée avant."), systemImage: "exclamationmark.triangle.fill") }
            if targets.contains(where: \.needsAdmin) { Label(t("macOS demandera ton mot de passe ou Touch ID."), systemImage: "lock") }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(targets) { target in
                        HStack(alignment: .top) {
                            Text(line(target)).textSelection(.enabled)
                            Spacer()
                            if target.kb > 0 { Text(sizeText(target.kb)).foregroundStyle(.secondary) }
                        }
                    }
                }
                .font(.system(.callout, design: .monospaced)).padding(10)
            }
            .frame(height: 260).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Spacer()
                Button(t("Annuler"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.kind.action) { dismiss(); Task { await model.run(); state.refresh() } }.buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(24).frame(width: 640)
    }

    private func line(_ target: Target) -> String {
        if case .setting(let id, let on) = target.op {
            let name = hiddenSettings.first { $0.id == id }.map { t($0.name) } ?? id
            return "\(name) : \(on ? t("activé") : t("désactivé"))"
        }
        return target.path == nil ? t("Commande : %@", target.label) : target.label
    }
}

struct ResultBar: View {
    @ObservedObject var model: ListModel
    @State private var open = false
    private var failed: Bool { model.outcomes.isEmpty || model.outcomes.contains { !$0.ok } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(model.summary, systemImage: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").font(.headline)
                Spacer()
                if !model.outcomes.isEmpty { Button(open ? t("Masquer le détail") : t("Voir le détail")) { open.toggle() } }
                Button(t("Fermer")) { model.summary = ""; model.outcomes = [] }
            }
            if open {
                ShortScroll(count: model.outcomes.count, limit: 5, height: 200) {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(model.outcomes.sorted { !$0.ok && $1.ok }) { outcome in
                            Text((outcome.ok ? "✓ " : "✗ ") + outcome.target.label + (outcome.message.isEmpty ? "" : "\n    " + outcome.message))
                                .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10).background((failed ? Color.orange : .green).opacity(0.16))
    }
}
