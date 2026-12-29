// Autorisations de macOS : qui a accès à quoi. Lecture seule, rien n'est modifié ici.
import AppKit
import SQLite3

/// Un accès donné ou refusé, avec sa page dans Réglages Système.
struct Access: Identifiable, Hashable {
    let service: String
    let allowed: Bool
    var id: String { service }
    var name: String { accessNames[service].map { t($0.name) } ?? service.replacingOccurrences(of: "kTCCService", with: "") }
    var settings: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security" + (accessNames[service].map { "?" + $0.page } ?? ""))!
    }
}

/// Noms en français (traduits à l'affichage) et pages de Réglages Système.
let accessNames: [String: (name: String, page: String)] = [
    "kTCCServiceSystemPolicyAllFiles": ("Tout le disque", "Privacy_AllFiles"),
    "kTCCServiceScreenCapture": ("Voir l'écran", "Privacy_ScreenCapture"),
    "kTCCServiceAccessibility": ("Contrôler le Mac", "Privacy_Accessibility"),
    "kTCCServicePostEvent": ("Contrôler le Mac", "Privacy_Accessibility"),
    "kTCCServiceListenEvent": ("Lire le clavier", "Privacy_ListenEvent"),
    "kTCCServiceRemoteDesktop": ("Prise en main à distance", "Privacy_RemoteDesktop"),
    "kTCCServiceDeveloperTool": ("Outils de développement", "Privacy_DevTools"),
]

struct Permission: Identifiable {
    enum Kind: Int, CaseIterable { case missing, shell, other, refused }
    let client: String              // identifiant d'app, ou chemin d'un programme
    let path: String?               // nil : introuvable sur ce Mac
    let name: String
    let kind: Kind
    let access: [Access]
    var id: String { client }
}

extension Engine {
    static let accessBase = "/Library/Application Support/com.apple.TCC/TCC.db"
    private static let terminals: Set = ["com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.warp-stable", "net.kovidgoyal.kitty",
                                         "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "com.apple.scripteditor2", "com.apple.automator"]
    private static let interpreter = #"^(ba|z|da|k|tc|c|fi)?sh$|^(python|ruby|perl|node|php|osascript|env)[0-9.]*$"#

    /// Terminal ou interpréteur : tout ce qu'il lance profite de ses accès.
    static func isShell(_ client: String) -> Bool {
        client.hasPrefix("/") ? (client as NSString).lastPathComponent.lowercased().range(of: interpreter, options: .regularExpression) != nil
            : terminals.contains(client.lowercased())
    }

    /// nil si la base n'est pas lisible : il faut l'accès complet au disque.
    func permissions(base: String = Engine.accessBase, locate: (String) -> String? = Engine.locate) -> [Permission]? {
        var db: OpaquePointer?, row: OpaquePointer?
        defer { sqlite3_finalize(row); sqlite3_close(db) }
        guard sqlite3_open_v2(base, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT client, service, MAX(auth_value) FROM access GROUP BY client, service ORDER BY service", -1, &row, nil) == SQLITE_OK else { return nil }
        var found: [String: [Access]] = [:]
        while sqlite3_step(row) == SQLITE_ROW {
            guard let client = sqlite3_column_text(row, 0).map({ String(cString: $0) }), let service = sqlite3_column_text(row, 1).map({ String(cString: $0) }) else { continue }
            found[client, default: []].append(Access(service: service, allowed: sqlite3_column_int(row, 2) >= 2))
        }
        return found.map { client, access in
            let path = client.hasPrefix("/") ? (exists(client) ? client : nil) : locate(client)
            let kind: Permission.Kind = !access.contains(where: \.allowed) ? .refused : path == nil ? .missing : Engine.isShell(client) ? .shell : .other
            // Sans l'app, il ne reste que son identifiant
            return Permission(client: client, path: path, name: path.map(shortName) ?? client, kind: kind, access: access)
        }.sorted { ($0.kind.rawValue, $0.name.lowercased()) < ($1.kind.rawValue, $1.name.lowercased()) }
    }

    static func locate(_ id: String) -> String? {
        guard let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path, exists(path), !path.contains("/.Trash/") else { return nil }
        return path
    }
}
