// Maintenance, état du Mac, réseau, réglages cachés, surveillance de la Corbeille.
import AppKit

struct Reading: Identifiable {
    let name: String
    let value: String
    let good: Bool?             // nil : non mesuré
    var id: String { name }
}

struct DiskSpace {
    var total = 0, free = 0         // en Ko
    var used: Int { total - free }
}

/// Réglage de macOS absent des Réglages Système.
struct HiddenSetting {
    let id: String                  // « domaine clé », montré dans Détails
    let group: String, name: String, desc: String
    let value: AnyHashable          // valeur quand le réglage est activé
    let relaunch: String            // app à relancer
    var domain: String { id.components(separatedBy: " ")[0] }
    var key: String { id.components(separatedBy: " ")[1] }
}

let hiddenSettings: [HiddenSetting] = [
    .init(id: "com.apple.finder AppleShowAllFiles", group: "Finder", name: "Afficher les fichiers cachés",
          desc: "Montre les fichiers dont le nom commence par un point.", value: true, relaunch: "Finder"),
    .init(id: "com.apple.finder _FXShowPosixPathInTitle", group: "Finder", name: "Chemin complet dans le titre",
          desc: "Affiche l'emplacement du dossier en haut de la fenêtre.", value: true, relaunch: "Finder"),
    .init(id: "com.apple.finder QuitMenuItem", group: "Finder", name: "Pouvoir quitter le Finder",
          desc: "Ajoute « Quitter » au menu du Finder.", value: true, relaunch: "Finder"),
    .init(id: "com.apple.desktopservices DSDontWriteNetworkStores", group: "Finder", name: "Pas de .DS_Store sur le réseau",
          desc: "Évite de laisser ces fichiers sur les disques partagés.", value: true, relaunch: ""),
    .init(id: "com.apple.desktopservices DSDontWriteUSBStores", group: "Finder", name: "Pas de .DS_Store sur les clés USB",
          desc: "Évite de laisser ces fichiers sur les disques externes.", value: true, relaunch: ""),
    .init(id: "com.apple.dock static-only", group: "Dock", name: "Seulement les apps ouvertes",
          desc: "Masque les raccourcis des apps fermées.", value: true, relaunch: "Dock"),
    .init(id: "com.apple.dock showhidden", group: "Dock", name: "Apps masquées en transparence",
          desc: "Rend plus pâle l'icône des apps masquées.", value: true, relaunch: "Dock"),
    .init(id: "com.apple.dock autohide-delay", group: "Dock", name: "Dock masqué sans délai",
          desc: "Il réapparaît tout de suite, s'il est masqué automatiquement.", value: 0, relaunch: "Dock"),
    .init(id: "com.apple.screencapture disable-shadow", group: "Captures d'écran", name: "Sans ombre autour des fenêtres",
          desc: "Donne des images plus nettes à découper.", value: true, relaunch: "SystemUIServer"),
    .init(id: "com.apple.screencapture type", group: "Captures d'écran", name: "Captures en JPEG",
          desc: "Fichiers plus légers que le PNG d'origine.", value: "jpg", relaunch: "SystemUIServer")
]

/// Lecture et écriture des réglages de macOS ; remplaçable dans les tests.
struct PrefStore {
    var get: (String, String) -> Any?
    var set: (String, String, Any?) -> Void
    static let system = PrefStore(
        get: { CFPreferencesCopyAppValue($1 as CFString, $0 as CFString) },
        set: { CFPreferencesSetAppValue($1 as CFString, $2 as CFPropertyList?, $0 as CFString); CFPreferencesAppSynchronize($0 as CFString) })
}

extension Engine {
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    func maintenance() -> [Item] {
        let command = t("Commande lancée. Aucun fichier personnel effacé.")
        func item(_ id: String, _ group: String, _ name: String, _ desc: String, _ risk: Risk, _ ops: [Op], on: Bool = false) -> Item {
            Item(id: id, group: group, name: name, desc: desc, risk: risk, targets: ops.map { Target(op: $0) }, on: on, fate: command)
        }
        return [
            item("disk", t("Vérifier"), t("Structure du disque"), t("Lecture seule. Le Mac peut ralentir un instant."), .safe,
                 [Engine.verifyDisk], on: true),
            item("open", t("Reconstruire"), t("Menu « Ouvrir avec »"), t("Corrige les apps en double ou disparues du menu."), .safe,
                 [.command([Engine.lsregister, "-gc", "-r", "-f", "-apps", "system,local,user"])]),
            item("spotlight", t("Reconstruire"), t("Index Spotlight"), t("Corrige la recherche, incomplète pendant l'opération."), .check,
                 [.admin(["mdutil", "-E", "/System/Volumes/Data"])]),
            item("dns", t("Réseau"), t("Cache DNS"), t("À vider quand un site ne s'ouvre plus."), .safe,
                 [.admin(["dscacheutil", "-flushcache"]), .admin(["killall", "-HUP", "mDNSResponder"])])
        ]
    }

    // MARK: état du Mac

    func diskSpace() -> DiskSpace {
        let values = try? FileManager.default.attributesOfFileSystem(forPath: home)
        return DiskSpace(total: ((values?[.systemSize] as? Int) ?? 0) / 1024, free: ((values?[.systemFreeSize] as? Int) ?? 0) / 1024)
    }

    /// Un refus d'accès sur l'un de ces dossiers suffit ; un dossier absent est ignoré.
    func hasFullDiskAccess() -> Bool {
        !["Library/Safari", "Library/Mail", "Library/Messages", ".Trash"].contains { folder in
            do { _ = try FileManager.default.contentsOfDirectory(atPath: "\(home)/\(folder)"); return false } catch {
                return (error as NSError).code == NSFileReadNoPermissionError
            }
        }
    }

    /// État SMART du disque. Très sollicité, diskutil répond parfois « Not Supported » à tort : jusqu'à trois lectures.
    static func diskReading(pause: TimeInterval = 0.5, _ read: () -> String?) -> Reading {
        for attempt in 1...3 {
            let smart = read() ?? ""
            if !["", "Not Supported"].contains(smart) {
                let good = smart == "Verified"
                return Reading(name: t("Disque"), value: good ? t("Bon état") : t("À surveiller"), good: good)
            }
            if attempt < 3 { Thread.sleep(forTimeInterval: pause) }
        }
        return Reading(name: t("Disque"), value: t("Non mesuré"), good: nil)
    }

    /// Vérification de la structure du disque, en lecture seule.
    static let verifyDisk = Op.command(["diskutil", "verifyVolume", "/"])

    /// Conclusion de cette vérification : sain seulement si macOS l'écrit.
    static func diskVerdict(_ result: ShellResult) -> (ok: Bool, message: String) {
        let text = result.out + result.err
        if text.contains("corrupt") || text.contains("needs to be repaired") { return (false, t("Erreurs trouvées sur le disque. Répare-le avec Utilitaire de disque.")) }
        if result.ok, text.contains("appears to be OK") { return (true, t("Structure du disque : aucune erreur trouvée.")) }
        return (false, t("Vérification du disque non terminée."))
    }

    func diskReading() -> Reading {
        Engine.diskReading { plistOutput(["diskutil", "info", "-plist", "/"])["SMARTStatus"] as? String }
    }

    func health() -> [Reading] {
        func says(_ args: [String], _ text: String) -> Bool { Shell.run(args).out.contains(text) }
        let pressure = Shell.run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        func onOff(_ on: Bool) -> String { on ? t("Actif") : t("Désactivé") }
        let vault = says(["fdesetup", "status"], "FileVault is On"), sip = says(["csrutil", "status"], "enabled")
        let gate = says(["spctl", "--status"], "enabled")
        let wall = !says(["/usr/libexec/ApplicationFirewall/socketfilterfw", "--getglobalstate"], "State = 0")
        let access = hasFullDiskAccess()
        return [
            diskReading(),
            Reading(name: t("Mémoire"), value: pressure == "1" ? t("Normale") : t("Chargée"), good: pressure == "1"),
            Reading(name: t("Chiffrement FileVault"), value: onOff(vault), good: vault),
            Reading(name: t("Protection du système"), value: onOff(sip), good: sip),
            Reading(name: t("Contrôle des apps"), value: onOff(gate), good: gate),
            Reading(name: t("Coupe-feu"), value: onOff(wall), good: wall),
            Reading(name: t("Accès complet au disque"), value: access ? t("Accordé") : t("Manquant"), good: access)
        ]
    }

    private func plistOutput(_ args: [String]) -> [String: Any] {
        (try? PropertyListSerialization.propertyList(from: Data(Shell.run(args).out.utf8), format: nil)) as? [String: Any] ?? [:]
    }

    // MARK: réseau

    func networkReport() -> String {
        var dns: [String] = [], first = false
        for line in Shell.run(["scutil", "--dns"]).lines {
            if line.hasPrefix("resolver #") { first = line == "resolver #1" }
            if first, line.contains("nameserver["), let value = line.components(separatedBy: " : ").last, !dns.contains(value) { dns.append(value) }
        }
        let proxies = Shell.run(["scutil", "--proxy"]).lines.filter { $0.contains("Enable : 1") }
            .map { $0.components(separatedBy: "Enable")[0].trimmingCharacters(in: .whitespaces) }
        let hosts = ((try? String(contentsOfFile: "/etc/hosts", encoding: .utf8)) ?? "").components(separatedBy: "\n")
            .filter { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.contains("localhost") && !$0.contains("broadcasthost") }
        func part(_ title: String, _ list: [String]) -> String { "\(title) " + (list.isEmpty ? t("aucun") : list.joined(separator: ", ")) }
        return [part(t("Serveurs DNS :"), dns), part(t("Proxys actifs :"), proxies), part(t("Ajouts dans /etc/hosts :"), hosts)].joined(separator: "\n")
    }

    func dnsTest(_ site: String) -> String {
        guard site.range(of: "^[A-Za-z0-9][A-Za-z0-9.-]*$", options: .regularExpression) != nil else { return t("Nom de site invalide") }
        let lines = Shell.run(["dig", "+noall", "+answer", "+stats", site]).lines
        let time = lines.first { $0.contains("Query time:") }?.components(separatedBy: "time: ").last ?? "?"
        let address = lines.last { !$0.hasPrefix(";") }?.split(whereSeparator: \.isWhitespace).last.map(String.init)
        return address.map { "\(site) : \($0), \(time.replacingOccurrences(of: "msec", with: "ms"))" } ?? t("Aucune réponse")
    }

    func speedTest() -> String {
        let result = Shell.run(["networkQuality", "-c"])
        guard let json = (try? JSONSerialization.jsonObject(with: Data(result.out.utf8))) as? [String: Any],
              let down = json["dl_throughput"] as? Double, let up = json["ul_throughput"] as? Double else { return t("Échec") }
        return t("%@ Mbit/s reçus, %@ envoyés", String(Int(down / 1_000_000)), String(Int(up / 1_000_000)))
    }

    // MARK: réglages cachés

    private var originalsFile: String { "\(data)/reglages-origine.plist" }

    func isOn(_ setting: HiddenSetting) -> Bool {
        let now = prefs.get(setting.domain, setting.key)
        switch setting.value.base {
        case is Bool:
            // Selon qui l'a écrit, « oui » est un booléen, un nombre ou un texte
            return (now as? NSNumber)?.boolValue ?? ["1", "yes", "true"].contains((now as? String ?? "").lowercased())
        case let number as Int: return (now as? NSNumber)?.doubleValue == Double(number)
        default: return now as? String == setting.value.base as? String
        }
    }

    func settingItems() -> [Item] {
        hiddenSettings.map { s in
            Item(id: s.id, group: t(s.group), name: t(s.name), desc: t(s.desc), risk: .safe, targets: [Target(op: .setting(s.id, true))],
                 on: isOn(s), fate: t("Réglage de macOS modifié. Aucun fichier effacé."))
        }
    }

    /// La valeur d'origine est notée avant le premier changement.
    func apply(_ setting: HiddenSetting, on: Bool) {
        guard on != isOn(setting) else { return }
        var originals = plist(originalsFile)
        if originals[setting.id] == nil {
            originals[setting.id] = prefs.get(setting.domain, setting.key).map { ["value": $0] } ?? [String: Any]()
            try? FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
            (originals as NSDictionary).write(toFile: originalsFile, atomically: true)
        }
        prefs.set(setting.domain, setting.key, on ? setting.value.base : nil)
    }

    /// Remet chaque réglage changé par core-eraser à sa valeur d'origine.
    func restoreSettings() {
        let originals = plist(originalsFile)
        var relaunch = Set<String>()
        for setting in hiddenSettings {
            guard let saved = originals[setting.id] as? [String: Any] else { continue }
            prefs.set(setting.domain, setting.key, saved["value"])
            relaunch.insert(setting.relaunch)
        }
        try? FileManager.default.removeItem(atPath: originalsFile)
        relaunch.filter { !$0.isEmpty }.forEach { Shell.run(["killall", $0]) }
    }

    // MARK: surveillances

    /// launchd relance l'app elle-même quand un de ces dossiers change : elle a l'accès complet au disque.
    enum Watch: String, CaseIterable { case trash = "sentinel", startup }

    private func agent(_ name: String) -> String { "\(library)/LaunchAgents/\(appID).\(name).plist" }
    private var startupFile: String { "\(data)/demarrage.plist" }
    var startupFolders: [String] { ["\(library)/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"] }

    func watches(_ watch: Watch) -> Bool { exists(agent(watch.rawValue)) }

    func setWatch(_ watch: Watch, _ on: Bool) throws {
        guard on else {
            removeAgent(watch.rawValue)
            if watch == .startup { try? FileManager.default.removeItem(atPath: startupFile) }
            return
        }
        // Ce qui est déjà là ne sera pas signalé
        if watch == .startup { try noteStartup() }
        try installAgent(watch)
    }

    func installAgent(_ watch: Watch) throws {
        removeAgent(watch.rawValue)
        let path = agent(watch.rawValue)
        let content: [String: Any] = ["Label": "\(appID).\(watch.rawValue)", "WatchPaths": watch == .trash ? [trash] : startupFolders,
                                      "ProgramArguments": [Bundle.main.executablePath ?? "", "--run", "\(watch.rawValue)-check"]]
        try FileManager.default.createDirectory(atPath: "\(library)/LaunchAgents", withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0).write(to: URL(fileURLWithPath: path))
        Shell.run(["launchctl", "bootstrap", "gui/\(getuid())", path])
    }

    /// Vrai si la surveillance lance une app qui n'est plus à sa place (déplacée ou renommée).
    func isBroken(_ watch: Watch) -> Bool {
        guard let program = (plist(agent(watch.rawValue))["ProgramArguments"] as? [String])?.first else { return false }
        return !exists(program)
    }

    static func program(_ info: [String: Any]) -> String { info["Program"] as? String ?? (info["ProgramArguments"] as? [String])?.first ?? "" }

    /// Ce que lance vraiment un service : le script plutôt que l'interpréteur (/bin/bash). Vide si ce programme n'existe plus.
    static func livePrograms(_ info: [String: Any]) -> [String] {
        let all = ([program(info)] + (info["ProgramArguments"] as? [String] ?? [])).filter { $0.hasPrefix("/") }
        let own = all.filter { path in !["/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/"].contains { path.hasPrefix($0) } }
        return (own.isEmpty ? all : own).filter(exists)
    }

    /// Services dont le programme existe encore : fichier, nom et programmes.
    func liveServices() -> [(file: String, label: String, programs: [String])] {
        startupFolders.flatMap(children).filter { $0.hasSuffix(".plist") }.compactMap { file in
            let info = plist(file), programs = Engine.livePrograms(info)
            return programs.isEmpty ? nil : (file, info["Label"] as? String ?? "", programs)
        }
    }

    /// Fichiers des dossiers de démarrage et programme lancé par chacun, sans ceux de Core-Eraser.
    private func startupEntries() -> [String: String] {
        let mine = Set(Watch.allCases.map { agent($0.rawValue) })
        let files = startupFolders.flatMap(children).filter { $0.hasSuffix(".plist") && !mine.contains($0) }
        return Dictionary(files.map { ($0, Engine.program(plist($0))) }, uniquingKeysWith: { first, _ in first })
    }

    func noteStartup() throws {
        try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: startupEntries(), format: .xml, options: 0).write(to: URL(fileURLWithPath: startupFile))
    }

    /// Services ajoutés, ou dont le programme a changé, depuis le dernier passage.
    func newStartup() -> [(file: String, program: String)] {
        guard exists(startupFile) else { return [] }
        let known = plist(startupFile)
        return startupEntries().filter { known[$0.key] as? String != $0.value }.map { (file: $0.key, program: $0.value) }.sorted { $0.file < $1.file }
    }

    func startupCheck() {
        Thread.sleep(forTimeInterval: 1)    // laisse le fichier finir de s'écrire
        let added = newStartup()
        // Noté avant l'alerte : un service n'est signalé qu'une fois
        try? noteStartup()
        for (file, program) in added {
            let name = plist(file)["Label"] as? String ?? shortName(file)
            alert(t("%@ pourra se lancer tout seul. Programme : %@. Fichier : %@.", name, program.isEmpty ? "?" : tilde(program), tilde(file)), t("Voir les services"), link: "services")
        }
    }

    /// Alerte de macOS, affichée même quand l'app est fermée. « link » : écran à ouvrir.
    private func alert(_ text: String, _ button: String, link: String) {
        var answer: CFOptionFlags = 0
        CFUserNotificationDisplayAlert(0, kCFUserNotificationNoteAlertLevel, nil, nil, nil, "Core-Eraser" as CFString, text as CFString,
                                       button as CFString, t("Plus tard") as CFString, nil, &answer)
        if answer & 3 == kCFUserNotificationDefaultResponse { Shell.run(["open", "-a", Bundle.main.bundlePath, "core-eraser://\(link)"]) }
    }

    func removeAgent(_ name: String) {
        let path = agent(name)
        guard exists(path) else { return }
        Shell.run(["launchctl", "bootout", "gui/\(getuid())/\(appID).\(name)"])
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Apps arrivées dans la Corbeille depuis moins de 2 minutes, avec leurs fichiers restés en place.
    func recentlyTrashed() -> [(app: String, files: [String])] {
        let fresh = children(trash).filter { path in
            var info = stat()
            return path.hasSuffix(".app") && lstat(path, &info) == 0 && Date().timeIntervalSince1970 - Double(info.st_ctimespec.tv_sec) < 120
        }
        guard !fresh.isEmpty else { return [] }
        let apps = installed()
        return fresh.compactMap { app in
            // App encore installée ailleurs (ex : copie faite avant de retirer la partie Intel) : rien à signaler
            if apps.has(bundleID(app).lowercased()) { return nil }
            let files = relatedFiles(appKeys(app)).filter { !apps.has(entryKey(($0 as NSString).lastPathComponent)) }
            return files.isEmpty ? nil : (app, files)
        }
    }

    func trashCheck() {
        for (app, files) in recentlyTrashed() {
            let size = sizeText(diskSizes(files).values.reduce(0, +))
            let text = t("%@ est dans la Corbeille. %@ fichiers liés restent sur le disque (%@).", shortName(app), String(files.count), size)
            alert(text, t("Ouvrir Core-Eraser"), link: "home")
        }
    }
}
