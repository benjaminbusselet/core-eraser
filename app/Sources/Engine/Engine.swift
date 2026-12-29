// Règles de sécurité et exécution : tout ce qui modifie le Mac passe par perform().
import Foundation

let appID = "io.github.benjaminbusselet.core-eraser"

final class Engine: @unchecked Sendable {
    let home: String
    let data: String                // réglages de core-eraser
    var dryRun = false
    var prefs: PrefStore
    var accessBase = "/Library/Application Support/com.apple.TCC/TCC.db"
    var accessTool: ([String]) -> ShellResult = { Shell.run($0) }   // remplacé dans les tests
    var locate: (String) -> String? = Engine.locate
    private let lock = NSLock()
    private var protectedCache: [String]?

    init(home: String = NSHomeDirectory(), prefs: PrefStore = .system) {
        self.home = home
        self.prefs = prefs
        data = "\(home)/Library/Application Support/\(appID)"
    }

    var library: String { "\(home)/Library" }
    var trash: String { "\(home)/.Trash" }

    // MARK: éléments protégés

    private var protectedFile: String { "\(data)/exclusions.txt" }
    private var protectedLines: [String] {
        ((try? String(contentsOfFile: protectedFile, encoding: .utf8)) ?? "").components(separatedBy: "\n")
    }

    /// Lignes de la liste, « ~ » remplacé par le dossier perso.
    var protected: [String] {
        lock.lock(); defer { lock.unlock() }
        if let protectedCache { return protectedCache }
        let list = protectedLines.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .map { $0.hasPrefix("~") ? home + $0.dropFirst() : $0 }
        protectedCache = list
        return list
    }

    private func saveProtected(_ lines: [String]) throws {
        try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
        try lines.joined(separator: "\n").write(toFile: protectedFile, atomically: true, encoding: .utf8)
        lock.lock(); protectedCache = nil; lock.unlock()
    }

    private func short(_ path: String) -> String { path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path }

    func protect(_ path: String) throws {
        guard !protected.contains(path) else { return }
        var lines = protectedLines
        while lines.last == "" { lines.removeLast() }
        try saveProtected(lines + [short(path), ""])
    }

    func unprotect(_ path: String) throws {
        try saveProtected(protectedLines.filter { $0 != path && $0 != short(path) })
    }

    /// Vrai si le chemin est protégé, ou s'il appartient à core-eraser. Les jokers * sont acceptés.
    func isProtected(_ path: String) -> Bool {
        if path == data || path.hasPrefix(data + "/") { return true }
        let name = (path as NSString).lastPathComponent
        if name == appID || name.hasPrefix(appID + ".") { return true }
        return protected.contains { fnmatch($0, path, 0) == 0 || fnmatch($0 + "/*", path, 0) == 0 }
    }

    /// Vrai si effacer ce chemin emporterait un élément protégé.
    func holdsProtected(_ path: String) -> Bool {
        isProtected(path) || (protected + [data]).contains { $0.hasPrefix(path + "/") }
    }

    // MARK: contrôles

    static func isClean(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\n") && !path.components(separatedBy: "/").contains("..")
            && !path.contains("//") && !path.hasSuffix("/")
    }

    private static func isDirectChild(_ path: String, of folder: String) -> Bool {
        path.hasPrefix(folder + "/") && !path.dropFirst(folder.count + 1).isEmpty && !path.dropFirst(folder.count + 1).contains("/")
    }

    /// Raison du refus, ou nil si l'effacement direct est permis.
    func refusal(erasing path: String, contentsOnly: Bool) -> String? {
        guard Engine.isClean(path) else { return t("Chemin refusé") }
        if holdsProtected(path) { return t("Élément protégé") }
        if contentsOnly {
            let parts = path.components(separatedBy: "/")
            let isCache = path.hasPrefix("\(library)/Containers/") && path.hasSuffix("/Data/Library/Caches")
                && parts.count == library.components(separatedBy: "/").count + 5
            return isCache ? nil : t("Chemin refusé")
        }
        let roots = ["Caches", "Logs", "Developer/Xcode/DerivedData"].map { "\(library)/\($0)/" }
        if roots.contains(where: { path.hasPrefix($0) }) { return nil }
        if path.hasPrefix(home + "/"), path.hasSuffix("/.DS_Store") { return nil }
        return t("Chemin refusé")
    }

    func refusal(trashing path: String) -> String? {
        guard Engine.isClean(path) else { return t("Chemin refusé") }
        guard path.hasPrefix(home + "/") || path.hasPrefix("/Applications/") || path.hasPrefix("/Library/") else { return t("Chemin refusé") }
        if ["\(home)/Library", "\(home)/Documents", "\(home)/Desktop", trash].contains(path) { return t("Chemin refusé") }
        if holdsProtected(path) { return t("Élément protégé") }
        return exists(path) ? nil : t("Introuvable")
    }

    static let archivedLog = #"^/private/var/log/.+\.(gz|bz2|[0-9])$"#

    /// Seules ces commandes, avec ces arguments, peuvent recevoir les droits administrateur.
    func adminAllowed(_ args: [String]) -> Bool {
        guard let tool = args.first, !args.contains(where: { $0.contains("\n") || $0.contains("\0") }) else { return false }
        let rest = Array(args.dropFirst())
        func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        switch tool {
        case "mv":
            guard rest.count == 2, Engine.isClean(rest[0]), Engine.isClean(rest[1]), !holdsProtected(rest[0]) else { return false }
            return (rest[0].hasPrefix("/Library/") || rest[0].hasPrefix("/Applications/")) && Engine.isDirectChild(rest[1], of: trash)
        case "rm":
            guard rest.count == 2, rest[0] == "-rf", Engine.isClean(rest[1]), !holdsProtected(rest[1]) else { return false }
            return Engine.isDirectChild(rest[1], of: "/Library/Caches") || Engine.isDirectChild(rest[1], of: "/Library/Logs")
                || matches(rest[1], Engine.archivedLog)
        case "launchctl": return rest.count == 2 && rest[0] == "bootout" && matches(rest[1], #"^(system|gui/[0-9]+)/[^/]+$"#)
        case "pkgutil": return rest.count == 2 && rest[0] == "--forget" && matches(rest[1], #"^[A-Za-z0-9][A-Za-z0-9._ -]*$"#)
        case "systemextensionsctl":
            return rest.count == 3 && rest[0] == "uninstall" && matches(rest[1], "^([A-Z0-9]{10}|-)$") && matches(rest[2], "^[A-Za-z0-9.-]+$")
        case "dscacheutil": return rest == ["-flushcache"]
        case "killall": return rest == ["-HUP", "mDNSResponder"]
        case "mdutil": return rest.count == 2 && rest[0] == "-E" && rest[1] == "/System/Volumes/Data"
        case "tmutil": return rest.count == 2 && rest[0] == "deletelocalsnapshots" && matches(rest[1], #"^\d{4}-\d{2}-\d{2}-\d{6}$"#)
        default: return false
        }
    }

    /// Commandes ordinaires que l'app peut lancer.
    func commandAllowed(_ args: [String]) -> Bool {
        let known: [[String]] = [["brew", "upgrade"], ["brew", "uninstall", "--cask"], ["brew", "reinstall", "--cask"], ["brew", "autoremove"],
                                 ["brew", "cleanup"], ["npm", "cache", "clean"], ["pip3", "cache", "purge"],
                                 ["diskutil", "verifyVolume", "/"], [Engine.lsregister]]
        return known.contains { args.starts(with: $0) }
    }

    static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Texte exécuté par la fenêtre du système : chaque commande signale sa réussite ou son échec, après ses messages.
    static func adminScript(_ commands: [[String]]) -> String {
        commands.enumerated().map { index, args in
            // Un service déjà arrêté ne doit pas empêcher son retrait
            let soft = args.starts(with: ["launchctl", "bootout"]) ? " || true" : ""
            return "{ " + args.map(quote).joined(separator: " ") + soft + "; } 2>&1 && echo CE_OK_\(index) || echo CE_KO_\(index)"
        }.joined(separator: "; ") + "; true"
    }

    /// Relit la sortie d'adminScript : commandes réussies, et message propre à chaque échec.
    static func adminResults(_ lines: [String]) -> (done: Set<Int>, errors: [Int: String]) {
        var done = Set<Int>(), errors: [Int: String] = [:], text: [String] = []
        for line in lines {
            if line.hasPrefix("CE_OK_"), let index = Int(line.dropFirst(6)) { done.insert(index); text = [] }
            else if line.hasPrefix("CE_KO_"), let index = Int(line.dropFirst(6)) {
                errors[index] = text.contains { $0.hasSuffix("Operation not permitted") } ? t("Verrouillé par macOS.") : text.joined(separator: "\n")
                text = []
            } else { text.append(line) }
        }
        return (done, errors)
    }

    /// Une seule demande de mot de passe pour toutes les commandes. « message » : échec de la demande elle-même.
    private func runAdmin(_ commands: [[String]]) -> (done: Set<Int>, errors: [Int: String], message: String) {
        let script = Engine.adminScript(commands).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let result = Shell.run(["osascript", "-e", "do shell script \"\(script)\" with administrator privileges without altering line endings"])
        guard result.ok else {
            return ([], [:], result.err.contains("-128") ? t("Droits administrateur refusés") : result.problem)
        }
        let (done, errors) = Engine.adminResults(result.lines)
        return (done, errors, "")
    }

    /// Place libre dans la Corbeille : jamais d'écrasement.
    func trashPlace(for path: String, taken: Set<String> = []) -> String {
        let name = (path as NSString).lastPathComponent
        var place = "\(trash)/\(name)", n = 1
        while exists(place) || taken.contains(place) { place = "\(trash)/\(name).\(n)"; n += 1 }
        return place
    }

    // MARK: exécution

    func perform(_ targets: [Target], progress: (String) -> Void = { _ in }) -> [Outcome] {
        var results: [Outcome] = []
        var pending: [(target: Target, commands: [[String]], check: String?)] = []
        var taken = Set<String>()
        var relaunch = Set<String>()

        func finish(_ target: Target, _ problem: String?, _ note: String = "") {
            results.append(Outcome(target: target, ok: problem == nil, message: problem ?? note))
        }
        func later(_ target: Target, _ commands: [[String]], gone path: String? = nil) {
            if commands.allSatisfy(adminAllowed) { pending.append((target, commands, path)) } else { finish(target, t("Commande refusée")) }
        }
        func toTrash(_ target: Target, _ path: String, before: [[String]] = []) {
            if let no = refusal(trashing: path) { return finish(target, no) }
            let place = trashPlace(for: path, taken: taken)
            if path.hasPrefix("/Library/") {
                taken.insert(place)
                return later(target, before + [["mv", path, place]], gone: path)
            }
            if dryRun { return finish(target, nil) }
            do {
                try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
                try FileManager.default.moveItem(atPath: path, toPath: place)
                finish(target, nil)
            } catch {
                var info = stat()
                // App installée par un .pkg : elle appartient au système, seul un administrateur peut la déplacer
                if path.hasPrefix("/Applications/"), lstat(path, &info) == 0, info.st_uid == 0 {
                    taken.insert(place)
                    later(target, [["mv", path, place]], gone: path)
                } else {
                    finish(target, t("Refusé par macOS. Vérifie l'accès complet au disque."))
                }
            }
        }

        for target in targets {
            progress(target.label)
            switch target.op {
            case .trash(let path): toTrash(target, path)
            case .zshHistory(let path):
                guard path == "\(home)/.zsh_history" else { finish(target, t("Chemin refusé")); continue }
                toTrash(target, path)
                if !dryRun, !exists(path) {
                    FileManager.default.createFile(atPath: path, contents: Data(), attributes: [.posixPermissions: 0o600])
                }
            case .erase(let path), .eraseContents(let path):
                var contents = false
                if case .eraseContents = target.op { contents = true }
                if let no = refusal(erasing: path, contentsOnly: contents) { finish(target, no); continue }
                if dryRun { finish(target, nil); continue }
                var problem: String?
                for item in contents ? children(path) : [path] where exists(item) {
                    do { try FileManager.default.removeItem(atPath: item) } catch { problem = error.localizedDescription }
                }
                finish(target, problem)
            case .npx(let path):
                guard Engine.isClean(path), Engine.isDirectChild(path, of: npxFolder()), !holdsProtected(path) else { finish(target, t("Chemin refusé")); continue }
                if isUsed(path) { finish(target, t("En cours d'utilisation")); continue }
                if dryRun { finish(target, nil); continue }
                do { try FileManager.default.removeItem(atPath: path); finish(target, nil) } catch { finish(target, error.localizedDescription) }
            case .adminErase(let path): later(target, [["rm", "-rf", path]], gone: path)
            case .service(let path, let label):
                let mine = path.hasPrefix(library + "/LaunchAgents/")
                guard mine || path.hasPrefix("/Library/LaunchAgents/") || path.hasPrefix("/Library/LaunchDaemons/") else { finish(target, t("Chemin refusé")); continue }
                if let no = refusal(trashing: path) { finish(target, no); continue }
                let stop = label.isEmpty ? [] : [["launchctl", "bootout", "\(serviceDomain(path))/\(label)"]]
                if mine {
                    if !dryRun { stop.forEach { Shell.run($0) } }
                    toTrash(target, path)
                } else { toTrash(target, path, before: stop) }
            case .systemExtension(let path):
                if Shell.run(["csrutil", "status"]).out.contains("enabled") {
                    finish(target, t("Protégé par macOS (SIP). Retire-la depuis son app.")); continue
                }
                later(target, [["systemextensionsctl", "uninstall", teamID(path) ?? "-", bundleID(path)]])
            case .firefoxHistory(let path): finish(target, dryRun ? nil : clearFirefoxHistory(path))
            case .thin(let path):
                if dryRun { finish(target, nil) } else { let r = thin(path); finish(target, r.problem, r.note) }
            case .setting(let id, let on):
                guard let setting = hiddenSettings.first(where: { $0.id == id }) else { finish(target, t("Introuvable")); continue }
                if !dryRun { apply(setting, on: on); relaunch.insert(setting.relaunch) }
                finish(target, nil)
            case .access(let service, let client):
                if let no = refusal(clearing: service, of: client) { finish(target, no); continue }
                finish(target, dryRun ? nil : clearAccess(service, of: client))
            case .command(let args):
                guard commandAllowed(args) else { finish(target, t("Commande refusée")); continue }
                if dryRun { finish(target, nil); continue }
                let result = Shell.run(args)
                if target.op == Engine.verifyDisk {
                    let verdict = Engine.diskVerdict(result)
                    // En échec, le message de macOS suit la conclusion
                    finish(target, verdict.ok ? nil : [verdict.message, result.problem].filter { !$0.isEmpty }.joined(separator: "\n"), verdict.message)
                } else { finish(target, result.ok ? nil : result.problem) }
            case .admin(let args): later(target, [args])
            }
        }

        if !pending.isEmpty {
            if dryRun { pending.forEach { finish($0.target, nil, t("Avec droits administrateur")) } } else {
                progress(t("Attente du mot de passe ou de Touch ID"))
                let commands = pending.flatMap(\.commands)
                let answer = runAdmin(commands)
                var index = 0
                for item in pending {
                    let range = index..<(index + item.commands.count)
                    index = range.upperBound
                    let ok = range.allSatisfy(answer.done.contains) && !(item.check.map(exists) ?? false)
                    let problem = ([answer.message] + range.compactMap { answer.errors[$0] }).first { !$0.isEmpty }
                    finish(item.target, ok ? nil : problem ?? t("Échec"))
                }
            }
        }
        relaunch.filter { !$0.isEmpty }.forEach { Shell.run(["killall", $0]) }
        return results
    }

    // MARK: service de surveillance

    func serviceDomain(_ path: String) -> String { path.hasPrefix("/Library/LaunchDaemons/") ? "system" : "gui/\(getuid())" }

    /// Vrai si un programme lancé utilise ce dossier.
    func isUsed(_ folder: String) -> Bool {
        let pattern = folder.map { "[]\\.*^$+?(){}|".contains($0) ? "\\\($0)" : "\($0)" }.joined()
        return Shell.run(["pgrep", "-f", "--", pattern + "/"]).ok
    }
}
