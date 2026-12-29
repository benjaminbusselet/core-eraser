// Tests du moteur. Chacun utilise un dossier perso temporaire, avec de fausses apps : rien n'est touché sur le vrai Mac.
import Foundation
import SQLite3

var passed = 0, failed = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passed += 1; print("  ok    \(name)") } else { failed += 1; print("  ÉCHEC \(name)") }
}

let files = FileManager.default
final class Home {
    let path: String
    let engine: Engine
    var memory: [String: Any] = [:]
    init() {
        path = NSTemporaryDirectory().replacingOccurrences(of: "//", with: "/") + "ce-" + UUID().uuidString
        engine = Engine(home: path)
        engine.prefs = PrefStore(get: { [unowned self] in self.memory["\($0) \($1)"] }, set: { [unowned self] in self.memory["\($0) \($1)"] = $2 })
        folder(".Trash"); folder("Library/Preferences"); folder("Applications")
    }
    deinit { try? files.removeItem(atPath: path) }
    @discardableResult func folder(_ name: String) -> String {
        try! files.createDirectory(atPath: "\(path)/\(name)", withIntermediateDirectories: true); return "\(path)/\(name)"
    }
    @discardableResult func file(_ name: String, _ text: String = "x") -> String {
        folder((name as NSString).deletingLastPathComponent)
        try! text.write(toFile: "\(path)/\(name)", atomically: true, encoding: .utf8); return "\(path)/\(name)"
    }
    func app(_ name: String, _ id: String, in place: String = "Applications") -> String {
        let app = folder("\(place)/\(name).app")
        folder("\(place)/\(name).app/Contents")
        (["CFBundleIdentifier": id, "CFBundleExecutable": name] as NSDictionary).write(toFile: "\(app)/Contents/Info.plist", atomically: true)
        return app
    }
    func has(_ name: String) -> Bool { exists("\(path)/\(name)") }
    func ok(_ op: Op) -> Bool { engine.perform([Target(op: op)]).allSatisfy(\.ok) }
}

func security() {
    let h = Home(), e = h.engine, trash = "\(h.path)/.Trash"
    check("admin : /Library vers la Corbeille", e.adminAllowed(["mv", "/Library/Foo/x.plugin", "\(trash)/x.plugin"]))
    check("admin : app vers la Corbeille", e.adminAllowed(["mv", "/Applications/A B.app", "\(trash)/A B.app"]))
    check("admin : outil système par nom de chemin", e.adminAllowed(["rm", "-rf", "/Library/Caches/com.x"]) && e.adminAllowed(["rm", "-rf", "/private/var/log/install.log.0.gz"]))
    for (name, args) in [("hors /Library", ["mv", "/etc/hosts", "\(trash)/hosts"]), ("vers un autre dossier", ["mv", "/Library/Foo", "/tmp/Foo"]),
                         ("vers un sous-dossier de la Corbeille", ["mv", "/Applications/A.app", "\(trash)/x/A.app"]),
                         ("chemin avec ..", ["mv", "/Library/../etc/hosts", "\(trash)/hosts"]), ("effacer la racine", ["rm", "-rf", "/"]),
                         ("effacer /Library/Caches entier", ["rm", "-rf", "/Library/Caches"]), ("effacer avec ..", ["rm", "-rf", "/Library/Caches/.."]),
                         ("effacer un journal en cours", ["rm", "-rf", "/private/var/log/system.log"]), ("effacer plus profond", ["rm", "-rf", "/Library/Caches/a/b"]),
                         ("réinitialiser les extensions", ["systemextensionsctl", "reset"]), ("extension piégée", ["systemextensionsctl", "uninstall", "TC3Q7MAJXF", "a;b"]),
                         ("option pkgutil", ["pkgutil", "--forget", "--volume"]), ("autre commande", ["sh", "-c", "id"]),
                         ("date d'instantané piégée", ["tmutil", "deletelocalsnapshots", "/"])] {
        check("admin refusé : \(name)", !e.adminAllowed(args))
    }
    let trap = "/x$(touch \(h.path)/PIEGE)'`touch \(h.path)/PIEGE`\"y"
    let out = Shell.run(["/bin/sh", "-c", Engine.adminScript([["echo", trap], ["false"], ["echo", "b"]])]).lines
    check("un chemin piégé ne s'exécute pas", !h.has("PIEGE") && out.contains(trap))
    check("chaque commande signale sa propre réussite", out.contains("CE_OK_0") && !out.contains("CE_OK_1") && out.contains("CE_OK_2"))
    let mixed = Engine.adminResults(["CE_OK_0", "rm: /a: Operation not permitted", "CE_KO_1", "rm: /b: autre", "CE_KO_2", "CE_KO_3"])
    check("chaque échec garde sa propre erreur", mixed.done == [0] && mixed.errors == [1: t("Verrouillé par macOS."), 2: "rm: /b: autre", 3: ""])
    check("échec réel relu avec son message", Engine.adminResults(Shell.run(["/bin/sh", "-c", Engine.adminScript([["ls", "/absent-ce"], ["true"]])]).lines).errors[0]?.contains("absent-ce") == true)
    check("dossier verrouillé par macOS reconnu, dossier ordinaire non", isLocked("/System") && !isLocked(h.path) && !isLocked("\(h.path)/absent"))
    check("commande ordinaire hors liste refusée", !h.ok(.command(["rm", "-rf", h.path])) && h.has("Library"))
    check("Corbeille refusée hors du dossier perso", !h.ok(.trash("/etc/hosts")))
    check("Library et Documents entiers refusés", !h.ok(.trash("\(h.path)/Library")) && !h.ok(.trash("\(h.path)/Documents")))
    check("effacement refusé hors des caches et journaux", !h.ok(.erase("\(h.path)/Library/Preferences")) && h.has("Library/Preferences"))
    check("effacement refusé avec ..", !h.ok(.erase("\(h.path)/Library/Caches/../Preferences")) && h.has("Library/Preferences"))
    check("effacement refusé du dossier Caches entier", !h.ok(.erase("\(h.path)/Library/Caches")))
    check("npx refusé hors de son dossier", !h.ok(.npx("\(h.path)/Library/Preferences")) && h.has("Library/Preferences"))
}

func protection() {
    let h = Home(), e = h.engine
    let keep = h.file("Library/Preferences/com.test.keep.plist"), inside = h.file("Library/Caches/com.test.x/garde/a")
    try! e.protect(keep); try! e.protect("\(h.path)/Library/Caches/com.test.x/garde")
    check("élément protégé jamais jeté", !h.ok(.trash(keep)) && exists(keep))
    check("dossier contenant un élément protégé : intact", !h.ok(.erase("\(h.path)/Library/Caches/com.test.x")) && exists(inside))
    check("la liste est écrite avec ~", (try! String(contentsOfFile: "\(e.data)/exclusions.txt", encoding: .utf8)).hasPrefix("~/Library/Preferences"))
    try! e.unprotect(keep)
    check("protection retirée : à la Corbeille", h.ok(.trash(keep)) && h.has(".Trash/com.test.keep.plist"))
    try! e.protect("\(h.path)/Library/Logs/*.keep")
    check("joker accepté", e.isProtected("\(h.path)/Library/Logs/a.keep") && !e.isProtected("\(h.path)/Library/Logs/a.log"))
    check("fichiers de core-eraser protégés", e.isProtected("\(h.path)/Library/Preferences/\(appID).plist") && e.isProtected(e.data))
}

func actions() {
    let h = Home(), e = h.engine
    for _ in 0..<2 { _ = h.ok(.trash(h.file("a.txt"))) }
    check("même nom deux fois : aucun écrasement", h.has(".Trash/a.txt") && h.has(".Trash/a.txt.1"))
    let one = h.folder("Library/Logs/un"), two = h.folder("Library/Logs/deux")
    e.dryRun = true
    check("simulation : rien ne bouge", h.ok(.erase(one)) && h.ok(.trash(two)) && exists(one) && exists(two))
    check("simulation : aucun droit administrateur demandé", h.ok(.admin(["dscacheutil", "-flushcache"])))
    e.dryRun = false
    check("seul l'élément visé est effacé", h.ok(.erase(one)) && !exists(one) && exists(two))
    h.file("Library/Containers/com.x/Data/Library/Caches/a")
    check("cache de conteneur vidé, dossier gardé", h.ok(.eraseContents("\(h.path)/Library/Containers/com.x/Data/Library/Caches"))
          && h.has("Library/Containers/com.x/Data/Library/Caches") && !h.has("Library/Containers/com.x/Data/Library/Caches/a"))
    let zsh = h.file(".zsh_history", "ls")
    check("historique du terminal : copie à la Corbeille, fichier vide", h.ok(.zshHistory(zsh)) && h.has(".Trash/.zsh_history") && files.contents(atPath: zsh) == Data())
    let agent = h.file("Library/LaunchAgents/com.test.x.plist")
    check("service du dossier perso retiré", h.ok(.service(agent, "com.test.ce.absent")) && !exists(agent))
    check("service hors des dossiers prévus refusé", !h.ok(.service(h.file("b.plist"), "x")) && h.has("b.plist"))
}

func apps() {
    check("clé : préfixe d'éditeur et groupe retirés", entryKey("ABCDE12345.group.com.Test.App.plist") == "com.test.app")
    check("clé : variante reconnue, voisine non", keyMatches("com.test.app.helper", ["com.test.app"]) && !keyMatches("com.test.apple", ["com.test.app"]))
    let h = Home(), e = h.engine
    let app = h.app("CoreEraserTest", "com.test.coreeraser.app")
    _ = h.app("CoreEraserTest Pro", "com.test.coreeraser.pro")
    h.file("Library/Preferences/com.test.coreeraser.app.plist"); h.file("Library/Preferences/com.test.other.plist")
    h.file("Library/Caches/com.test.coreeraser.app/a"); h.file("Library/Application Support/com.test.coreeraser.app/a")
    h.file("Library/Application Support/CoreEraserTest/a")
    let items = e.uninstallItems(app)
    func item(_ part: String) -> Item? { items.first { $0.targets.contains { ($0.path ?? "").hasSuffix(part) } } }
    check("désinstallation : app, réglages et caches cochés", item("CoreEraserTest.app")?.on == true && item("Preferences/com.test.coreeraser.app.plist")?.on == true && item("Caches/com.test.coreeraser.app")?.on == true)
    check("désinstallation : données jamais cochées", item("Application Support/com.test.coreeraser.app")?.on == false)
    check("désinstallation : dossier partagé à part, non coché", item("Application Support/CoreEraserTest")?.risk == .danger && item("Application Support/CoreEraserTest")?.on == false)
    check("désinstallation : autre app ignorée", item("com.test.other.plist") == nil)
    check("désinstallation : app à la Corbeille", h.ok(.trash(app)) && h.has(".Trash/CoreEraserTest.app"))
    let left = e.leftovers().flatMap(\.targets).compactMap(\.path)
    check("restes : app supprimée repérée, app présente non", left.contains { $0.hasSuffix("com.test.coreeraser.app.plist") } && !left.contains { $0.contains("coreeraser.pro") })
    let me = h.app("Core-Eraser", appID)
    check("core-eraser ne se propose pas à la désinstallation", !e.removableApps().contains(me) && e.removableApps().contains { $0.hasSuffix("CoreEraserTest Pro.app") })
    func watch(_ program: String) { (["ProgramArguments": [program, "--run", "sentinel-check"]] as NSDictionary).write(toFile: "\(h.folder("Library/LaunchAgents"))/\(appID).sentinel.plist", atomically: true) }
    let none = e.isBroken(.trash); watch(me); let good = e.isBroken(.trash); watch("\(h.path)/ancienne.app"); let moved = e.isBroken(.trash)
    check("surveillance de la Corbeille : app déplacée repérée", !none && !good && moved)
    check("restes : rien n'est coché", e.leftovers().allSatisfy { !$0.on })
    check("Corbeille surveillée : app récente signalée avec ses fichiers", e.recentlyTrashed().first?.files.isEmpty == false)
    h.file("Library/Developer/Xcode/DerivedData/X/a"); h.file("Library/Logs/x.log"); h.file("Documents/.DS_Store")
    let clean = e.cleaning()
    check("nettoyage : Xcode, journaux et .DS_Store trouvés", ["xcode", "logs", "dsstore"].allSatisfy { id in clean.contains { $0.id == id } })
    let op = Target(op: .trash("/x"))
    func row(blocked: String = "", exclusive: String? = nil) -> Item { Item(id: "x", group: "g", name: "x", desc: "", risk: .safe, targets: [op], blocked: blocked, exclusive: exclusive) }
    check("case de catégorie : lignes bloquées et choix exclusifs laissés de côté", row().groupTargets == [op] && row(blocked: "ouvert").groupTargets.isEmpty && row(exclusive: "y").groupTargets.isEmpty)
    check("nettoyage : caches, historiques et cookies séparés", clean.allSatisfy { item in
        ["cache-": "Caches des navigateurs", "history-": "Historiques des navigateurs", "cookies-": "Cookies des navigateurs"].allSatisfy { !item.id.hasPrefix($0.key) || item.group == $0.value }
    })
    check("nettoyage : cookies, historiques et cibles administrateur jamais cochés", clean.allSatisfy { !$0.on || ($0.risk == .safe && !$0.targets.contains(where: \.needsAdmin)) })
}

func npx() {
    let h = Home(), folder = h.engine.npxFolder()
    // Le vrai npm donne le vrai dossier : seul le repérage d'un outil utilisé est testé ici
    check("dossier npx lu", folder.hasSuffix("/_npx"))
    let used = h.folder("npx [a]+(b)")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash"); process.arguments = ["-c", "sleep 20; :", "\(used)/x"]
    try! process.run()
    Thread.sleep(forTimeInterval: 0.3)
    check("outil en cours d'utilisation repéré", h.engine.isUsed(used) && !h.engine.isUsed(h.folder("autre")))
    process.terminate()
}

func firefox() {
    let h = Home(), profile = "Library/Application Support/Firefox/Profiles/a.default"
    h.folder(profile)
    let path = "\(h.path)/\(profile)/places.sqlite"
    var db: OpaquePointer?
    sqlite3_open(path, &db)
    sqlite3_exec(db, """
    CREATE TABLE moz_places(id INTEGER PRIMARY KEY, url TEXT, visit_count INT, last_visit_date INT, foreign_count INT);
    CREATE TABLE moz_historyvisits(id INTEGER, place_id INT); CREATE TABLE moz_inputhistory(place_id INT, input TEXT);
    CREATE TABLE moz_bookmarks(id INTEGER, fk INT);
    INSERT INTO moz_places VALUES(1,'favori',3,9,1),(2,'visite',5,9,0); INSERT INTO moz_historyvisits VALUES(1,1),(2,2); INSERT INTO moz_bookmarks VALUES(1,1);
    """, nil, nil, nil)
    func text(_ sql: String) -> String {
        var row: OpaquePointer?; sqlite3_prepare_v2(db, sql, -1, &row, nil); sqlite3_step(row); defer { sqlite3_finalize(row) }
        return sqlite3_column_text(row, 0).map { String(cString: $0) } ?? ""
    }
    sqlite3_close(db)
    let before = Engine.hasFirefoxHistory(path), ok = h.ok(.firefoxHistory(path))
    check("Firefox : historique proposé seulement s'il reste des visites", before && !Engine.hasFirefoxHistory(path) && Engine.hasFirefoxHistory(h.file("illisible.sqlite")))
    sqlite3_open(path, &db)
    check("Firefox : visites effacées, favori gardé", ok && text("SELECT count(*) FROM moz_historyvisits") == "0" && text("SELECT group_concat(url) FROM moz_places") == "favori")
    check("Firefox : copie à la Corbeille", h.has(".Trash/places.sqlite"))
    sqlite3_close(db)
    check("Firefox : autre fichier refusé", !h.ok(.firefoxHistory(h.file("places.sqlite"))))
}

func settings() {
    let h = Home(), e = h.engine, id = "com.apple.dock static-only", delay = "com.apple.dock autohide-delay"
    h.memory[delay] = 0.5
    // Appel direct : perform() relancerait le vrai Dock
    for s in hiddenSettings where [id, delay].contains(s.id) { e.apply(s, on: true); e.apply(s, on: false); e.apply(s, on: true) }
    check("réglages cachés : activés", e.settingItems().filter(\.on).count == 2)
    check("réglages cachés : 1 et « YES » valent oui", { h.memory["com.apple.finder QuitMenuItem"] = "YES"; return e.settingItems().filter(\.on).count == 3 }())
    for s in hiddenSettings { if let saved = plist("\(e.data)/reglages-origine.plist")[s.id] as? [String: Any] { e.prefs.set(s.domain, s.key, saved["value"]) } }
    check("réglages cachés : valeurs d'origine notées", h.memory[id] == nil && h.memory[delay] as? Double == 0.5)
}

func software() {
    check("versions comparées par nombre", Engine.isNewer("1.10", than: "1.9") && !Engine.isNewer("1.9", than: "1.10") && !Engine.isNewer("2.0", than: "2.0"))
    check("Sparkle : deux écritures lues, texte piégé ignoré", Engine.sparkleVersions("<sparkle:shortVersionString>1.2</x> sparkle:shortVersionString=\"1.10\" <sparkle:shortVersionString>$(id)</x>") == ["1.2", "1.10"])
    check("Sparkle : http refusé", Engine.sparkleLatest("http://example.com/feed.xml") == nil)
    check("Homebrew : tailles lues", Engine.homebrewSize("/x (12.5MB)") == 12800 && Engine.homebrewSize("/x (4 files, 2GB)") == 2_097_152 && Engine.homebrewSize("/x") == nil)
    let h = Home()
    h.file("Caskroom/demo/.metadata/INSTALL_RECEIPT.json", #"{"uninstall_artifacts":[{"app":["Demo.app"]},{"zap":[]}]}"#)
    check("Homebrew : fiche lue", h.engine.casks(root: "\(h.path)/Caskroom").first.map { $0.token == "demo" && $0.apps == ["Demo.app"] } == true)
    check("nom de site piégé refusé", h.engine.dnsTest("-f/etc/hosts") == t("Nom de site invalide"))
}

func disk() {
    /// Lit l'état avec des réponses préparées ; rend aussi le nombre de lectures.
    func read(_ answers: [String?]) -> (Reading, Int) {
        var count = 0
        let reading = Engine.diskReading(pause: 0) { count += 1; return answers[count - 1] }
        return (reading, count)
    }
    let retry = read(["Not Supported", nil, "Verified"]), none = read(["Not Supported", "", nil]), bad = read(["Failing"])
    check("disque : une réponse ratée est relue", retry.0.good == true && retry.1 == 3)
    check("disque : trois réponses ratées, non mesuré", none.0.good == nil && none.0.value == t("Non mesuré") && none.1 == 3)
    check("disque : panne signalée dès la première lecture", bad.0.good == false && bad.1 == 1)
}

func diskCheck() {
    func verdict(_ status: Int32, _ out: String, _ err: String = "") -> (ok: Bool, message: String) { Engine.diskVerdict(ShellResult(status: status, out: out, err: err)) }
    let ok = "The volume /dev/rdisk3s1 with UUID X appears to be OK\nFile system check exit code is 0"
    check("vérification du disque : sain", verdict(0, ok).ok && verdict(0, ok).message == t("Structure du disque : aucune erreur trouvée."))
    let bad = verdict(1, "The volume /dev/rdisk3s1 with UUID X was found to be corrupt and needs to be repaired")
    check("vérification du disque : erreurs trouvées", !bad.ok && bad.message == t("Erreurs trouvées sur le disque. Répare-le avec Utilitaire de disque."))
    let unclear = t("Vérification du disque non terminée.")
    check("vérification du disque : réponse pas claire, jamais sain", [verdict(0, ""), verdict(1, ok), verdict(1, "", "Error")].allSatisfy { !$0.ok && $0.message == unclear })
}

func startup() {
    let h = Home(), e = h.engine, folder = h.folder("Library/LaunchAgents")
    func service(_ name: String, _ program: String) { (["Label": name, "ProgramArguments": [program]] as NSDictionary).write(toFile: "\(folder)/\(name).plist", atomically: true) }
    func added() -> [String] { e.newStartup().map { shortName($0.file) }.filter { $0.hasPrefix("com.test.") || $0.hasPrefix(appID) } }
    service("com.test.ancien", "/bin/a")
    check("démarrage : rien n'est signalé sans liste de départ", added().isEmpty)
    try! e.noteStartup()
    check("démarrage : services déjà là ignorés", added().isEmpty)
    service("com.test.nouveau", "/bin/b"); service("\(appID).startup", "/bin/c")
    check("démarrage : ajout signalé, Core-Eraser non", added().count == 1 && e.newStartup().contains { $0.program == "/bin/b" })
    try! e.noteStartup(); service("com.test.ancien", "/bin/autre")
    check("démarrage : programme remplacé signalé", e.newStartup().contains { $0.program == "/bin/autre" })
    try! e.noteStartup(); try! files.removeItem(atPath: "\(folder)/com.test.ancien.plist")
    check("démarrage : retrait non signalé", added().isEmpty)
}

/// Même forme que les règles d'Apple dans le fichier du réseau local.
final class NetworkRule: NSObject, NSCoding {
    let client: String, path: String, chosen: Bool
    init(_ client: String, _ path: String, chosen: Bool = true) { self.client = client; self.path = path; self.chosen = chosen }
    required init?(coder: NSCoder) { nil }
    func encode(with coder: NSCoder) {
        coder.encode(client, forKey: "SigningIdentifier"); coder.encode(path, forKey: "Path"); coder.encode(chosen, forKey: "MulticastPreferenceSet")
    }
}

func permissions() {
    let h = Home(), base = "\(h.path)/TCC.db"
    var db: OpaquePointer?
    sqlite3_open(base, &db)
    sqlite3_exec(db, """
    CREATE TABLE access(service TEXT, client TEXT, client_type INT, auth_value INT);
    INSERT INTO access VALUES('kTCCServiceSystemPolicyAllFiles','/bin/bash',1,2),('kTCCServiceScreenCapture','com.test.partie',0,2),('kTCCServiceAccessibility','com.test.partie',0,0),
    ('kTCCServiceAccessibility','com.test.refus',0,0),('kTCCServiceInconnu','com.test.la',0,2),('kTCCServiceScreenCapture','com.apple.Terminal',0,2);
    """, nil, nil, nil)
    sqlite3_close(db)
    h.engine.accessBase = base
    h.engine.locate = { ["com.test.la", "com.apple.Terminal"].contains($0) ? "/Applications/X.app" : nil }
    let list = h.engine.permissions() ?? []
    func kind(_ client: String) -> Permission.Kind? { list.first { $0.client == client }?.kind }
    check("autorisations : app absente, terminal, autre et refus classés", kind("com.test.partie") == .missing && kind("/bin/bash") == .shell && kind("com.apple.Terminal") == .shell && kind("com.test.la") == .other && kind("com.test.refus") == .refused)
    check("autorisations : absentes en premier, tous leurs accès gardés", list.first?.client == "com.test.partie" && list.first?.access.count == 2)
    check("autorisations : accès inconnu gardé avec son nom", list.first { $0.client == "com.test.la" }?.access.first?.name == "Inconnu")

    // Faux tccutil : il refuse une app absente, sauf si une app vide porte son identifiant
    var calls: [[String]] = [], empty = "", deaf = false
    h.engine.accessTool = { args in
        calls.append(args)
        if args[0] == Engine.lsregister { empty = args[1] == "-f" ? bundleID(args[2]) : ""; return ShellResult(status: 0, out: "", err: "") }
        let service = args[2], client = args.count > 3 ? args[3] : ""
        guard client.isEmpty || h.engine.locate(client) != nil || empty == client else { return ShellResult(status: 70, out: "", err: "No such bundle identifier") }
        if !deaf {
            sqlite3_open(base, &db)
            sqlite3_exec(db, "DELETE FROM access WHERE client='\(client)'" + (service == "All" ? "" : " AND service='kTCCService\(service)'"), nil, nil, nil)
            sqlite3_close(db)
        }
        return ShellResult(status: 0, out: "", err: "")
    }
    func left(_ client: String) -> Int { h.engine.permissions()?.first { $0.client == client }?.access.count ?? 0 }
    for (name, service, client) in [("Core-Eraser", "All", appID), ("programme sans app", "All", "/bin/bash"), ("option", "All", "-x"), ("service piégé", "All;id", "com.test.la"),
                                    ("tout, pour toutes les apps", "All", ""), ("contrôle du Mac pour toutes les apps", "Accessibility", "")] {
        check("effacement refusé : \(name)", !h.ok(.access(service, client)))
    }
    h.engine.dryRun = true
    check("effacement simulé : rien n'est lancé", h.ok(.access("All", "com.test.la")) && calls.isEmpty && left("com.test.la") == 1)
    h.engine.dryRun = false
    check("effacement : un seul accès d'une app absente", h.ok(.access("Accessibility", "com.test.partie")) && left("com.test.partie") == 1)
    check("effacement : app vide retirée ensuite", empty.isEmpty && calls.contains { $0.first == Engine.lsregister && $0[1] == "-u" } && !h.has("Applications/vide.app") && children("\(h.path)/Applications").isEmpty)
    check("effacement : tous les accès, les autres apps gardées", h.ok(.access("All", "com.test.partie")) && left("com.test.partie") == 0 && left("com.test.la") == 1 && left("/bin/bash") == 1)
    deaf = true
    check("effacement : accès gardé par macOS signalé", !h.ok(.access("All", "com.test.la")))
    calls = []
    check("catégorie vidée pour toutes les apps", h.ok(.access("Camera", "")) && calls == [["/usr/bin/tccutil", "reset", "Camera"]])
    h.engine.accessBase = "\(h.path)/absent.db"
    check("autorisations : base illisible signalée", h.engine.permissions() == nil)

    let archive = NSMutableDictionary(), network = "\(h.path)/reseau.plist"
    archive["rules"] = [NetworkRule("com.test.a", "/Applications/A.app/A"), NetworkRule("com.test.a", "/private/var/folders/x/A.app/A"),
                        NetworkRule("com.test.b", "/Applications/B.app/B"), NetworkRule("com.test.c", "/1", chosen: false), NetworkRule("com.test.c", "/2", chosen: false)]
    try! NSKeyedArchiver.archivedData(withRootObject: archive, requiringSecureCoding: false).write(to: URL(fileURLWithPath: network))
    check("réseau local : seuls les vrais doublons", h.engine.networkDoubles(network) == [NetworkDouble(client: "com.test.a", entries: 2, copies: ["/private/var/folders/x/A.app/A"])])
    check("réseau local : fichier absent accepté", h.engine.networkDoubles("\(h.path)/absent").isEmpty)
    check("interpréteurs reconnus", ["/bin/zsh", "/usr/bin/python3.12", "/opt/homebrew/bin/node"].allSatisfy(Engine.isShell) && !Engine.isShell("/usr/bin/ssh") && !Engine.isShell("com.test.app"))
}

func intel() {
    let h = Home(), app = h.app("Double", "com.test.double"), program = "\(app)/Contents/MacOS/Double"
    h.folder("Applications/Double.app/Contents/MacOS")
    let source = h.file("a.c", "char gros[3000000] = {1}; int main(void) { return 42 - gros[0] * 42; }")
    guard Shell.run(["clang", "-arch", "arm64", "-arch", "x86_64", source, "-o", program]).ok else { return check("compilation d'une app universelle", false) }
    Shell.run(["codesign", "--force", "--sign", "-", app])
    check("programme universel reconnu, texte ignoré", Engine.slices(program).count == 2 && Engine.slices(source).isEmpty)
    let result = h.engine.thin(app)
    check("partie Intel retirée, app toujours valide et exécutable", result.problem == nil && Shell.run(["lipo", "-archs", program]).out.trimmingCharacters(in: .whitespacesAndNewlines) == "arm64"
          && Shell.run(["codesign", "--verify", "--deep", "--strict", app]).ok && Shell.run([program]).ok)
    check("copie complète dans la Corbeille", children("\(h.path)/.Trash").contains { Engine.slices("\($0)/Contents/MacOS/Double").count == 2 })
    check("app hors des dossiers prévus refusée", h.engine.thin("\(h.path)/.Trash").problem != nil)
}

func texts(_ root: String) {
    var missing: [String] = []
    let list = files.enumerator(atPath: "\(root)/app/Sources")!.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
    let search = try! NSRegularExpression(pattern: #"\bt\("((?:[^"\\]|\\.)*)""#)
    var keys = hiddenSettings.flatMap { [$0.group, $0.name, $0.desc] } + Engine.pluginKinds.values + accessNames.values.map(\.name) + accessGroups.map(\.name)
    for name in list {
        let code = try! String(contentsOfFile: "\(root)/app/Sources/\(name)", encoding: .utf8)
        keys += search.matches(in: code, range: NSRange(code.startIndex..., in: code)).map { String(code[Range($0.range(at: 1), in: code)!]) }
    }
    for key in Set(keys) where english[key] == nil { missing.append(key) }
    check("chaque texte a sa traduction \(missing)", missing.isEmpty)
    let unused = Set(english.keys).subtracting(keys)
    check("aucune traduction inutile \(unused)", unused.isEmpty)
    func count(_ text: String) -> Int { text.components(separatedBy: "%@").count }
    check("même nombre de valeurs dans chaque langue", english.allSatisfy { count($0.key) == count($0.value) })
    appLang = "en"
    check("anglais : texte et tailles", t("%@ vers %@", "1", "100%@") == "1 to 100%@" && sizeText(1_572_864) == "1.5\u{a0}GB")
    appLang = "fr"
    check("français : tailles", sizeText(1_572_864) == "1,5\u{a0}Go" && sizeText(2048) == "2\u{a0}Mo" && sizeText(1012) == "1\u{a0}Mo" && sizeText(999) == "999\u{a0}Ko")
}

security(); protection(); actions(); apps(); npx(); firefox(); settings(); software(); disk(); diskCheck(); startup(); permissions(); intel(); texts(CommandLine.arguments[1])
print("\nRésultat : \(passed) réussi(s), \(failed) échec(s)")
exit(failed == 0 ? 0 : 1)
