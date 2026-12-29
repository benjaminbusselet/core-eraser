// Autorisations : qui a accès à quoi, avec un lien vers Réglages Système.
import SwiftUI
import AppKit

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
        case .missing: return t("Leur accès reste enregistré, mais Réglages Système ne les montre plus.")
        case .shell: return t("Tout ce qu'ils lancent profite de leurs accès.")
        case .other: return t("Retire celles qui n'en ont pas besoin.")
        case .refused: return t("Aucun accès donné : rien à faire.")
        }
    }
    var color: Color { self == .missing || self == .shell ? .orange : .secondary }
}

struct PermissionsView: View {
    @EnvironmentObject private var state: AppState
    @State private var list: [Permission]?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(t("Clique sur un accès pour ouvrir sa page dans Réglages Système, où tu peux le retirer.")).foregroundStyle(.secondary)
                if let list {
                    ForEach(Permission.Kind.allCases, id: \.self) { kind in
                        let rows = list.filter { $0.kind == kind }
                        if !rows.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(kind.title) (\(rows.count))").font(.headline).accessibilityAddTraits(.isHeader)
                                Text(kind.desc).font(.callout).foregroundStyle(kind.color)
                            }
                            .padding(.top, 22).padding(.bottom, 6)
                            Divider()
                            ForEach(rows) { row($0); Divider() }
                        }
                    }
                    Text(t("Caméra, micro et dossiers ne sont pas affichés ici : regarde-les dans Réglages Système.")).font(.callout).foregroundStyle(.secondary).padding(.top, 16)
                } else if loaded {
                    Label(t("Liste illisible : donne d'abord l'accès complet au disque à Core-Eraser."), systemImage: "exclamationmark.triangle.fill").padding(.top, 20)
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await load() }
        // Relit la liste au retour des Réglages Système
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await load() } }
    }

    private func load() async {
        let engine = state.engine
        list = await Task.detached { engine.permissions() }.value
        loaded = true
    }

    private func row(_ item: Permission) -> some View {
        HStack(spacing: 10) {
            Group {
                if let path = item.path { Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable() } else { Image(systemName: "questionmark.app.dashed").resizable().foregroundStyle(.secondary) }
            }
            .frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.headline)
                if item.path != nil { Text(item.client).font(.callout).foregroundStyle(.secondary) }
            }
            .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength: 12)
            // Un accès refusé à côté d'un accès donné est barré
            ForEach(item.access) { access in
                // App introuvable : sa page ne la montrerait pas
                if item.kind == .missing { Badge(text: access.name, color: .orange) } else {
                    Button { NSWorkspace.shared.open(access.settings) } label: { Text(access.name).strikethrough(!access.allowed) }
                        .fixedSize().accessibilityLabel("\(item.name) : \(access.name)")
                }
            }
        }
        .padding(.vertical, 8)
    }
}
