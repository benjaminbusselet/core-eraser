// Cleaning: caches, logs, browsers, developer tools, terminal history.
import AppKit
import SQLite3

/// Profile folders of the Chrome family of browsers, in Application Support.
private let chromeFolders = ["com.google.chrome": "Google/Chrome", "org.chromium.chromium": "Chromium",
                             "com.brave.browser": "BraveSoftware/Brave-Browser", "com.microsoft.edgemac": "Microsoft Edge",
                             "com.vivaldi.vivaldi": "Vivaldi", "company.thebrowser.browser": "Arc/User Data"]

extension Engine {
    private var gone: String { t("Deleted directly, without going through the Trash.") }
    private var toTrash: String { t("Moved to the Trash: you can put it back until you empty it.") }

    func browsers() -> [String] {
        appFolders.flatMap(children).filter { app in
            guard app.hasSuffix(".app") else { return false }
            let types = plist("\(app)/Contents/Info.plist")["CFBundleURLTypes"] as? [[String: Any]] ?? []
            return types.contains { ($0["CFBundleURLSchemes"] as? [String] ?? []).contains { ["http", "https"].contains($0.lowercased()) } }
        }
    }

    private func cacheTarget(_ path: String) -> Target? {
        if path.hasPrefix("\(library)/Containers/") {
            let caches = "\(path)/Data/Library/Caches"
            return isFolder(caches) && !holdsProtected(caches) && !children(caches).isEmpty ? Target(op: .eraseContents(caches)) : nil
        }
        return holdsProtected(path) ? nil : Target(op: .erase(path))
    }

    func cleaning() -> [Item] {
        var items: [Item] = []
        func add(_ id: String, _ group: String, _ name: String, _ desc: String, _ risk: Risk, _ targets: [Target], fate: String,
                 on: Bool? = nil, blocked: String = "", info: [String] = []) {
            guard !targets.isEmpty else { return }
            items.append(Item(id: id, group: group, name: name, desc: desc, risk: risk, targets: targets,
                              on: blocked.isEmpty && (on ?? (risk == .safe)), fate: fate, blocked: blocked, info: info))
        }
        let running = NSWorkspace.shared.runningApplications
        let openKeys = Set(running.compactMap { $0.bundleIdentifier?.lowercased() })

        // Browsers
        let web = [t("Browser caches"), t("Browser history"), t("Browser cookies")]
        var taken = Set<String>()
        for app in browsers() {
            let name = shortName(app), id = bundleID(app).lowercased()
            let blocked = isRunning(app) ? t("Open: quit %@ first.", name) : ""
            let caches = relatedFiles(appKeys(app), folders: ["Caches", "Containers"]).filter { taken.insert($0).inserted }.compactMap(cacheTarget)
            add("cache-\(id)", web[0], t("%@ caches", name), t("Copies of web pages. Sites will load a little slower at first."), .safe,
                caches, fate: gone, blocked: blocked)
            var history: [Target] = [], cookies: [Target] = []
            if let folder = chromeFolders[id] {
                for profile in children("\(library)/Application Support/\(folder)") where ["Default", "Profile "].contains(where: { (profile as NSString).lastPathComponent.hasPrefix($0) }) {
                    history += ["History", "History-journal"].map { "\(profile)/\($0)" }.filter(exists).map { Target(op: .trash($0)) }
                    cookies += ["Cookies", "Cookies-journal", "Network/Cookies", "Network/Cookies-journal"].map { "\(profile)/\($0)" }.filter(exists).map { Target(op: .trash($0)) }
                }
            } else if id == "org.mozilla.firefox" || id == "org.mozilla.firefoxdeveloperedition" {
                for profile in firefoxProfiles(developer: id != "org.mozilla.firefox") {
                    if Engine.hasFirefoxHistory("\(profile)/places.sqlite") { history.append(Target(op: .firefoxHistory("\(profile)/places.sqlite"))) }
                    cookies += ["", "-wal", "-shm"].map { "\(profile)/cookies.sqlite\($0)" }.filter(exists).map { Target(op: .trash($0)) }
                }
            }
            add("history-\(id)", web[1], t("%@ history", name), t("You will no longer find the pages you visited. Bookmarks stay."), .check,
                history.filter { !isProtected($0.path!) }, fate: t("A copy goes to the Trash: empty it to really erase everything."), blocked: blocked)
            add("cookies-\(id)", web[2], t("%@ cookies", name), t("You will be signed out of all your sites."), .danger,
                cookies.filter { !isProtected($0.path!) }, fate: t("A copy goes to the Trash: empty it to really erase everything."), blocked: blocked)
        }
        items = web.flatMap { group in items.filter { $0.group == group } }

        // Caches and logs of the home folder
        let system = t("Apps and system")
        let tools = ["Homebrew", "pip"]     // emptied below, by their own commands
        var appCaches: [Target] = [], appleCaches: [Target] = [], toolCaches: [Target] = []
        for path in children("\(library)/Caches") + children("\(library)/Containers") where !taken.contains(path) {
            let name = (path as NSString).lastPathComponent, key = entryKey(name)
            if name.hasPrefix(".") || tools.contains(name) || keyMatches(key, openKeys) { continue }
            guard let target = cacheTarget(path) else { continue }
            if key.hasPrefix("com.apple.") { appleCaches.append(target) }
            else if key.filter({ $0 == "." }).count >= 2 { appCaches.append(target) }
            else { toolCaches.append(target) }
        }
        add("apps", system, t("Caches of closed apps"), t("Temporary files. They come back on their own."), .safe, appCaches, fate: gone)
        add("tools", system, t("Caches with no known app"), t("Often tools: they may have to download everything again."), .check, toolCaches, fate: gone)
        add("apple", system, t("Apple app caches"), t("macOS creates them again, a little slowly at first."), .check, appleCaches, fate: gone)
        add("logs", system, t("Logs"), t("Activity traces, only useful when something breaks."), .safe,
            children("\(library)/Logs").filter { !holdsProtected($0) }.map { Target(op: .erase($0)) }, fate: gone)
        let admin = t("Deleted directly, with your password or Touch ID.")
        add("system", system, t("System caches"), t("The next startup may be slower."), .check,
            children("/Library/Caches").filter { !holdsProtected($0) && !isLocked($0) }.map { Target(op: .adminErase($0)) }, fate: admin)
        let old = Shell.run(["find", "/private/var/log", "-type", "f"]).lines.filter { $0.range(of: Engine.archivedLog, options: .regularExpression) != nil }
        add("syslogs", system, t("System logs"), t("Crash reports and archived logs."), .check,
            (children("/Library/Logs") + old).filter { !holdsProtected($0) && !isLocked($0) }.map { Target(op: .adminErase($0)) }, fate: admin)
        add("dsstore", system, t(".DS_Store files"), t("The Finder will forget how windows were arranged."), .check,
            Shell.run(["find", home, "(", "-path", library, "-o", "-path", trash, "-o", "-name", "node_modules", ")", "-prune",
                       "-o", "-name", ".DS_Store", "-type", "f", "-print"]).lines.filter { !isProtected($0) }.map { Target(op: .erase($0)) }, fate: gone)
        add("snapshots", system, t("Disk snapshots"), t("Local Time Machine copies. You will no longer be able to go back to these dates."), .danger,
            Shell.run(["tmutil", "listlocalsnapshots", "/"]).lines.compactMap { line in
                line.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression).map { Target(op: .admin(["tmutil", "deletelocalsnapshots", String(line[$0])])) }
            }, fate: admin)

        // Development
        let dev = t("Development")
        add("xcode", dev, "Xcode", t("Build files. The next build will take longer."), .safe,
            children("\(library)/Developer/Xcode/DerivedData").filter { !holdsProtected($0) }.map { Target(op: .erase($0)) }, fate: gone)
        let byTool = t("The tool itself chooses which files to delete.")
        for (tool, folder, command) in [("npm", npmCache() + "/_cacache", ["npm", "cache", "clean", "--force"]),
                                        ("pip", pipCache(), ["pip3", "cache", "purge"])] where !folder.isEmpty && isFolder(folder) && !holdsProtected(folder) {
            add(tool, dev, tool, t("Spare copies of packages already installed."), .safe, [Target(op: .command(command), kb: diskSizes([folder])[folder] ?? 0)],
                fate: byTool, info: [t("Folder emptied: %@", tilde(folder))])
        }
        if Shell.find("brew") != nil {
            let plan = Shell.run(["brew", "cleanup", "-s", "--prune=all", "--dry-run"]).lines
            let files = plan.filter { $0.hasPrefix("Would remove: ") }.map { tilde(String($0.dropFirst(14))) }
            let kb = files.compactMap(Engine.homebrewSize).reduce(0, +)
            if !files.isEmpty {
                add("brew", dev, "Homebrew", t("Downloads and old package versions."), .safe,
                    [Target(op: .command(["brew", "cleanup", "-s", "--prune=all"]), kb: kb)], fate: byTool, info: files)
            }
            let unused = Shell.run(["brew", "autoremove", "--dry-run"]).lines.filter { !$0.hasPrefix("==>") }
            if !unused.isEmpty {
                add("autoremove", dev, t("Unused Homebrew dependencies"), t("Installed for a package you no longer have."), .check,
                    [Target(op: .command(["brew", "autoremove"]))], fate: byTool, info: unused)
            }
        }
        for folder in children(npxFolder()) where isFolder(folder) {
            let data = FileManager.default.contents(atPath: "\(folder)/package.json") ?? Data()
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let names = (json?["_npx"] as? [String: Any])?["packages"] as? [String] ?? []
            add(folder, dev, "npx : " + (names.isEmpty ? "?" : names.joined(separator: " ")), t("Tool downloaded by npx. It will be downloaded again if needed."), .check,
                [Target(op: .npx(folder))], fate: gone, blocked: isUsed(folder) ? t("In use") : "")
        }

        // Terminal
        let sessions = children("\(home)/.zsh_sessions").map { Target(op: .trash($0)) }
        let zsh = "\(home)/.zsh_history"
        let commands = exists(zsh) && (FileManager.default.contents(atPath: zsh)?.isEmpty == false) ? [Target(op: .zshHistory(zsh))] : []
        add("zsh", t("Terminal"), t("Terminal history"), t("Quit Terminal first, or it writes the history back when it closes."), .check,
            (commands + sessions).filter { !isProtected($0.path!) }, fate: toTrash)

        // Sizes, all at once
        let sizes = diskSizes(items.flatMap(\.targets).compactMap(\.path))
        for i in items.indices {
            for j in items[i].targets.indices { if let path = items[i].targets[j].path { items[i].targets[j].kb = sizes[path] ?? 0 } }
        }
        return items
    }

    /// Size printed by Homebrew at the end of a line: "… (12.3MB)" or "… (4 files, 12.3MB)".
    static func homebrewSize(_ line: String) -> Int? {
        guard let range = line.range(of: #"[0-9.]+[KMG]?B\)$"#, options: .regularExpression) else { return nil }
        let text = line[range].dropLast(2)
        let factors: [Character: Double] = ["K": 1, "M": 1024, "G": 1_048_576]
        if let unit = text.last, let factor = factors[unit] { return Double(text.dropLast()).map { Int($0 * factor) } }
        return Double(text).map { Int($0 / 1024) }
    }

    func npmCache() -> String {
        let line = Shell.run(["npm", "config", "ls", "-l"]).lines.first { $0.hasPrefix("cache = \"") }
        return line.map { String($0.dropFirst(9).dropLast()) } ?? "\(home)/.npm"
    }
    func npxFolder() -> String { npmCache() + "/_npx" }
    private func pipCache() -> String {
        // Without Apple's tools, /usr/bin/pip3 would open an installation window
        guard let tool = Shell.find("pip3"), tool != "/usr/bin/pip3" || isFolder("/Library/Developer/CommandLineTools") else { return "" }
        return Shell.run(["pip3", "cache", "dir"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Firefox

    /// Profiles of Firefox or Firefox Developer Edition (recognized by name).
    private func firefoxProfiles(developer: Bool) -> [String] {
        children("\(library)/Application Support/Firefox/Profiles").filter { isFolder($0) && $0.contains("dev-edition") == developer }
    }

    /// Deletes the visits, keeps the bookmarks. A copy of the database goes to the Trash first.
    /// False only if the database no longer holds any visit: the file itself stays, for the bookmarks.
    static func hasFirefoxHistory(_ path: String) -> Bool {
        guard exists(path) else { return false }
        // Changes are waiting in the database journal: it cannot be read on its own
        if let wal = try? FileManager.default.attributesOfItem(atPath: path + "-wal")[.size] as? Int, wal > 0 { return true }
        var db: OpaquePointer?, row: OpaquePointer?
        defer { sqlite3_finalize(row); sqlite3_close(db) }
        // "immutable": reads without creating a file beside the database
        guard sqlite3_open_v2(URL(fileURLWithPath: path).absoluteString + "?immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT EXISTS(SELECT 1 FROM moz_historyvisits) OR EXISTS(SELECT 1 FROM moz_inputhistory)", -1, &row, nil) == SQLITE_OK,
              sqlite3_step(row) == SQLITE_ROW else { return true }
        return sqlite3_column_int(row, 0) != 0
    }

    func clearFirefoxHistory(_ path: String) -> String? {
        guard Engine.isClean(path), path.hasPrefix("\(library)/Application Support/Firefox/Profiles/"), path.hasSuffix("/places.sqlite"),
              !holdsProtected(path) else { return t("Path refused") }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); return t("Unreadable database. Is Firefox closed?") }
        defer { sqlite3_close(db) }
        sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
        do {
            try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: path, toPath: trashPlace(for: path))
        } catch { return error.localizedDescription }
        let orders = """
        PRAGMA foreign_keys=ON; BEGIN EXCLUSIVE;
        DELETE FROM moz_historyvisits; DELETE FROM moz_inputhistory;
        DELETE FROM moz_places WHERE foreign_count = 0 AND id NOT IN (SELECT fk FROM moz_bookmarks WHERE fk IS NOT NULL);
        UPDATE moz_places SET visit_count = 0, last_visit_date = NULL;
        COMMIT; VACUUM;
        """
        var problem: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, orders, nil, nil, &problem) != SQLITE_OK else { return nil }
        let text = problem.map { String(cString: $0) } ?? t("Failed")
        sqlite3_free(problem)
        sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        return text
    }
}
