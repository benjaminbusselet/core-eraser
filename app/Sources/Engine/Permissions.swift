// Autorisations de macOS : qui a accès à quoi, et effacement par tccutil, l'outil d'Apple.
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

/// Catégories que macOS ne laisse lire à aucune app : elles se vident sans pouvoir être listées.
let accessGroups: [(name: String, services: [String])] = [
    ("Fichiers et dossiers", ["SystemPolicyDesktopFolder", "SystemPolicyDocumentsFolder", "SystemPolicyDownloadsFolder",
                              "SystemPolicyNetworkVolumes", "SystemPolicyRemovableVolumes", "FileProviderDomain"]),
    ("Données d'autres apps", ["SystemPolicyAppData"]),
    ("Photos", ["Photos", "PhotosAdd"]),
    ("Contacts", ["AddressBook", "ContactsFull", "ContactsLimited"]),
    ("Calendriers", ["Calendar"]),
    ("Rappels", ["Reminders"]),
    ("Médias et Apple Music", ["MediaLibrary"]),
    ("Maison", ["Willow"]),
    ("Caméra", ["Camera"]),
    ("Micro", ["Microphone"]),
    ("Son du Mac", ["AudioCapture"]),
    ("Reconnaissance vocale", ["SpeechRecognition"]),
    ("Bluetooth", ["BluetoothAlways"]),
    ("Automatisation", ["AppleEvents"]),
    ("Clés d'accès pour les navigateurs", ["WebBrowserPublicKeyCredential"]),
    ("Concentration", ["FocusStatus"]),
]

/// App présente plusieurs fois dans la page « Réseau local ».
struct NetworkDouble: Identifiable, Equatable {
    let client: String
    let entries: Int
    let copies: [String]            // programmes rangés dans un dossier temporaire
    var id: String { client }
}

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
    private static let terminals: Set = ["com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.warp-stable", "net.kovidgoyal.kitty",
                                         "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "com.apple.scripteditor2", "com.apple.automator"]
    private static let interpreter = #"^(ba|z|da|k|tc|c|fi)?sh$|^(python|ruby|perl|node|php|osascript|env)[0-9.]*$"#

    /// Terminal ou interpréteur : tout ce qu'il lance profite de ses accès.
    static func isShell(_ client: String) -> Bool {
        client.hasPrefix("/") ? (client as NSString).lastPathComponent.lowercased().range(of: interpreter, options: .regularExpression) != nil
            : terminals.contains(client.lowercased())
    }

    /// nil si la base n'est pas lisible : il faut l'accès complet au disque.
    func permissions() -> [Permission]? {
        var db: OpaquePointer?, row: OpaquePointer?
        defer { sqlite3_finalize(row); sqlite3_close(db) }
        guard sqlite3_open_v2(accessBase, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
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

    // MARK: effacement

    /// Raison du refus, ou nil. Sans app précise, seules les catégories illisibles peuvent être vidées.
    func refusal(clearing service: String, of client: String) -> String? {
        if client.isEmpty { return accessGroups.contains { $0.services.contains(service) } ? nil : t("Commande refusée") }
        if client == appID { return t("Élément protégé") }
        func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        // Un programme désigné par son chemin n'est pas accepté par tccutil
        return matches(service, "^[A-Za-z0-9]+$") && matches(client, "^[A-Za-z0-9][A-Za-z0-9._-]*$") ? nil : t("Commande refusée")
    }

    /// Efface un accès (« All » : tous ceux de l'app), puis relit la liste. Renvoie le problème, ou nil.
    func clearAccess(_ service: String, of client: String) -> String? {
        func reset(_ service: String) -> ShellResult { accessTool(["/usr/bin/tccutil", "reset", service] + (client.isEmpty ? [] : [client])) }
        func remaining() -> [String] {
            (permissions() ?? []).first { $0.client == client }?.access.map { $0.service.replacingOccurrences(of: "kTCCService", with: "") }
                .filter { service == "All" || $0 == service } ?? []
        }
        var result = reset(service)
        if !result.ok, !client.isEmpty, locate(client) == nil {
            // tccutil refuse une app absente : une app vide de même identifiant prend sa place un instant
            withEmptyApp(client) {
                for _ in 0..<6 where !result.ok { usleep(500_000); result = reset(service) }
            }
        }
        guard result.ok else { return result.problem.isEmpty ? t("Échec") : result.problem }
        // macOS écrit la liste avec un léger retard
        for _ in 0..<10 where !client.isEmpty && !remaining().isEmpty { usleep(200_000) }
        return client.isEmpty || remaining().isEmpty ? nil : t("macOS garde cet accès.")
    }

    private func withEmptyApp(_ client: String, _ work: () -> Void) {
        let parent = "\(home)/Applications", isNew = !exists(parent)
        let folder = "\(parent)/\(appID)-\(UUID().uuidString)", app = "\(folder)/vide.app"
        defer {
            _ = accessTool([Engine.lsregister, "-u", app])
            try? FileManager.default.removeItem(atPath: folder)
            if isNew { rmdir(parent) }      // ne retire qu'un dossier vide
        }
        do {
            try FileManager.default.createDirectory(atPath: "\(app)/Contents/MacOS", withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": client, "CFBundlePackageType": "APPL", "CFBundleExecutable": "vide", "CFBundleName": "vide"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: URL(fileURLWithPath: "\(app)/Contents/Info.plist"))
            FileManager.default.createFile(atPath: "\(app)/Contents/MacOS/vide", contents: Data("#!/bin/sh\nexit 0\n".utf8), attributes: [.posixPermissions: 0o755])
        } catch { return }
        _ = accessTool([Engine.lsregister, "-f", app])
        work()
    }

    // MARK: réseau local

    /// Apps enregistrées plusieurs fois. Les choix du réseau local ne se retirent que dans Réglages Système.
    func networkDoubles(_ file: String = "/Library/Preferences/com.apple.networkextension.plist") -> [NetworkDouble] {
        let objects = plist(file)["$objects"] as? [Any] ?? []
        // Archive d'Apple : chaque valeur est un numéro de case, que seul son texte donne
        func text(_ value: Any?) -> String {
            guard let value, let range = String(describing: value).range(of: #"(?<=\{value = )\d+"#, options: .regularExpression),
                  let index = Int(String(describing: value)[range]), objects.indices.contains(index) else { return "" }
            return objects[index] as? String ?? ""
        }
        var found: [String: Set<String>] = [:]
        for case let rule as [String: Any] in objects where rule["MulticastPreferenceSet"] as? Bool == true {
            found[text(rule["SigningIdentifier"]), default: []].insert(text(rule["Path"]))
        }
        return found.filter { !$0.key.isEmpty && $0.value.count > 1 }.map { client, paths in
            NetworkDouble(client: client, entries: paths.count, copies: paths.filter { $0.hasPrefix("/private/var/folders/") || $0.hasPrefix("/private/tmp/") }.sorted())
        }.sorted { $0.client < $1.client }
    }
}
