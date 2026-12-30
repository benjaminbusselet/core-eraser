// Installed apps: identifiers, related files, leftovers of deleted apps.
import AppKit
import Security

/// Folders of ~/Library where apps store their files.
let libraryFolders = ["Application Support", "Caches", "Containers", "Group Containers", "Preferences", "Saved Application State",
                      "HTTPStorages", "WebKit", "Logs", "Application Scripts", "LaunchAgents"]

struct AppInfo: Identifiable, Hashable {
    let path: String
    var kb = 0
    var running = false
    var id: String { path }
    var name: String { shortName(path) }
}

/// Key of a ~/Library entry, in lowercase: without extension, vendor prefix or "group.".
func entryKey(_ name: String) -> String {
    var key = name
    for pattern in [#"\.(plist|savedState|binarycookies)$"#, #"^[A-Z0-9]{10}\."#, #"^(systemgroup|groups?)\."#] {
        key = key.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    }
    return key.lowercased()
}

/// True if the key matches one of the identifiers: identical, "identifier.suffix" variant, or start of the name.
func keyMatches<S: Sequence>(_ key: String, _ list: S) -> Bool where S.Element == String {
    !key.isEmpty && list.contains { line in
        !line.isEmpty && (key == line || key.hasPrefix(line + ".") || line.hasPrefix(key + ".") || line.hasPrefix(key + " "))
    }
}

private func signature(_ path: String) -> [String: Any] {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return [:] }
    var info: CFDictionary?
    let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
    guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess else { return [:] }
    return info as? [String: Any] ?? [:]
}

/// Vendor written in the signature, nil if missing.
func teamID(_ path: String) -> String? { signature(path)[kSecCodeInfoTeamIdentifier as String] as? String }

/// Identifiers of an app: itself, its extensions, its name and its shared groups.
func appKeys(_ app: String) -> Set<String> {
    let parts = children("\(app)/Contents/PlugIns").filter { $0.hasSuffix(".appex") }
        + children("\(app)/Contents/Library/LoginItems").filter { $0.hasSuffix(".app") }
    var keys = Set(([app] + parts).map(bundleID))
    keys.insert(shortName(app))
    let rights = signature(app)[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
    for group in rights?["com.apple.security.application-groups"] as? [String] ?? [] {
        keys.insert(group.replacingOccurrences(of: #"^[A-Z0-9]{10}\."#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^groups?\."#, with: "", options: .regularExpression))
    }
    keys.remove("")
    return Set(keys.map { $0.lowercased() })
}

/// What is installed, collected once per scan.
struct Installed {
    let keys: Set<String>
    let vendors: Set<String>
    let teams: Set<String>

    /// Known identifier, or plain vendor name ("mozilla" for Firefox).
    func has(_ key: String) -> Bool { keyMatches(key, keys) || vendors.contains(key) }
}

extension Engine {
    var appFolders: [String] {
        ["/Applications", "/Applications/Utilities", "\(home)/Applications", "/System/Applications", "/System/Applications/Utilities"]
    }

    /// Apps that can be moved: links (Safari, protected by macOS) are excluded.
    func removableApps() -> [String] {
        (children("/Applications") + children("\(home)/Applications")).filter {
            $0.hasSuffix(".app") && isFolder($0) && (try? FileManager.default.destinationOfSymbolicLink(atPath: $0)) == nil
                && bundleID($0) != appID    // not itself
        }
    }

    func installed() -> Installed {
        let apps = appFolders.flatMap(children).filter { $0.hasSuffix(".app") }
        var keys = Set<String>(), teams = Set<String>()
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: apps.count) { index in
            let found = appKeys(apps[index]), team = teamID(apps[index])
            lock.lock(); keys.formUnion(found); if let team { teams.insert(team) }; lock.unlock()
        }
        // Helper apps stored in Application Support (e.g. GoogleUpdater from Chrome)
        for root in ["\(library)/Application Support", "/Library/Application Support"] where exists(root) {
            for app in Shell.run(["find", root, "-maxdepth", "6", "-name", "*.app", "-type", "d", "-prune"]).lines {
                keys.insert(bundleID(app).lowercased())
            }
        }
        // Apps stored elsewhere, but open or started at login
        let launched = liveServices().flatMap(\.programs).compactMap { path in path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" } }
        let open = NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path }.filter { $0.hasSuffix(".app") }
        for app in Set(launched + open).subtracting(apps) where !app.hasPrefix("/System/") { keys.formUnion(appKeys(app)) }
        keys.remove("")
        let vendors = keys.compactMap { key -> String? in
            let parts = key.components(separatedBy: ".")
            return parts.count >= 3 && parts[1] != "apple" ? parts[1] : nil
        }
        return Installed(keys: keys, vendors: Set(vendors), teams: teams)
    }

    func isRunning(_ app: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == app }
    }

    /// Asks the app to quit, like Cmd+Q, and waits 15 seconds at most.
    func quit(_ app: String) -> Bool {
        NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == app }.forEach { $0.terminate() }
        for _ in 0..<30 {
            if !isRunning(app) { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    /// Files of ~/Library related to these identifiers.
    func relatedFiles(_ keys: Set<String>, folders: [String] = libraryFolders) -> [String] {
        folders.flatMap { children("\(library)/\($0)") }.filter {
            keyMatches(entryKey(($0 as NSString).lastPathComponent), keys) && !isProtected($0)
        }
    }

    // MARK: uninstalling

    func uninstallItems(_ app: String) -> [Item] {
        let keys = appKeys(app)
        let others = removableApps().filter { $0 != app }.map { ($0, appKeys($0)) }
        let files = relatedFiles(keys)
        let sizes = diskSizes([app] + files)
        let toTrash = t("Moved to the Trash: you can put it back until you empty it.")
        var items = [Item(id: app, group: t("Application"), name: shortName(app) + ".app", desc: t("The app itself."), risk: .safe,
                          targets: [Target(op: .trash(app), kb: sizes[app] ?? 0)], on: true, fate: toTrash)]
        if let cask = caskName(app) {
            items.append(Item(id: "cask", group: t("Application"), name: t("Homebrew record"),
                              desc: t("Homebrew forgets the app. Otherwise it would think it is still installed."), risk: .safe,
                              targets: [Target(op: .command(["brew", "uninstall", "--cask", "--force", cask]))], on: true,
                              fate: t("Homebrew command, run as shown.")))
        }
        // Files also claimed by another app: listed apart, never checked
        var kinds: [String: [String]] = [:], shared: [String: [String]] = [:]
        for file in files {
            let folder = file.dropFirst(library.count + 1).components(separatedBy: "/")[0]
            let key = entryKey((file as NSString).lastPathComponent)
            if let other = others.first(where: { keyMatches(key, $0.1) }) { shared[shortName(other.0), default: []].append(file); continue }
            switch folder {
            case "Caches", "Logs", "HTTPStorages", "WebKit", "Saved Application State": kinds["cache", default: []].append(file)
            case "Preferences", "LaunchAgents", "Application Scripts": kinds["prefs", default: []].append(file)
            default: kinds["data", default: []].append(file)
            }
        }
        func add(_ key: String, _ name: String, _ desc: String, _ risk: Risk, _ paths: [String]?) {
            guard let paths else { return }
            items.append(Item(id: "\(app)-\(key)", group: t("Its files"), name: name, desc: desc, risk: risk,
                              targets: paths.map { Target(op: .trash($0), kb: sizes[$0] ?? 0) }, on: risk == .safe, fate: toTrash))
        }
        add("prefs", t("Settings"), t("Your preferences in this app."), .safe, kinds["prefs"])
        add("cache", t("Caches and temporary files"), t("Worthless once the app is gone."), .safe, kinds["cache"])
        add("data", t("Data"), t("May hold your work or your profile: check first."), .check, kinds["data"])
        for (name, paths) in shared.sorted(by: { $0.key < $1.key }) {
            add("shared-\(name)", t("Shared with %@", name), t("The other app may still use it."), .danger, paths)
        }
        return items
    }

    /// Warns if the app has active system extensions: macOS keeps them after it is deleted.
    func extensionWarning(_ app: String) -> String {
        let own = children("\(app)/Contents/Library/SystemExtensions").filter { $0.hasSuffix(".systemextension") }.map(bundleID)
        guard !own.isEmpty else { return "" }
        let active = Shell.run(["systemextensionsctl", "list"]).lines.filter { $0.contains("[activated") }
        let ids = own.filter { id in !id.isEmpty && active.contains { $0.contains("\t\(id) (") } }
        return ids.isEmpty ? "" : t("Active system extensions: %@. macOS will keep them. Remove them from the app first, then restart.",
                                    ids.joined(separator: ", "))
    }

    // MARK: leftovers of deleted apps

    /// Names of the macOS components: frameworks, programs, services.
    private func systemNames() -> [String] {
        let system = "/System/Library/"
        let folders = [system + "PrivateFrameworks", system + "Frameworks", system + "CoreServices", "/System/Applications",
                       "/usr/libexec", "/usr/sbin", "/usr/bin", system + "LaunchAgents", system + "LaunchDaemons"]
        let names = folders.flatMap(children).map {
            ($0 as NSString).lastPathComponent
                .replacingOccurrences(of: #"\.(framework|app|plist|bundle)$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^com\.apple\."#, with: "", options: .regularExpression).lowercased()
        }
        return Array(Set(names.filter { $0.count >= 5 }))
    }

    func leftovers() -> [Item] {
        let apps = installed(), system = systemNames(), services = liveServices()
        // Service still in use: neither its file nor those bearing its name
        let used = Set(services.map(\.file)), labels = Set(services.map { $0.label.lowercased() })
        var found: [String: (name: String, sure: Bool, paths: [String])] = [:]
        for folder in libraryFolders {
            for path in children("\(library)/\(folder)") {
                let name = (path as NSString).lastPathComponent, key = entryKey(name)
                if key.isEmpty || key.hasPrefix(".") || key.hasPrefix("com.apple.") || name.contains("\n") || isProtected(path) { continue }
                let sure = key.filter { $0 == "." }.count >= 2
                if !sure {
                    // Plain folder name: only in Application Support, and if it does not come from macOS
                    guard folder == "Application Support", isFolder(path),
                          !system.contains(where: { key.hasPrefix($0) || $0.hasPrefix(key) }),
                          getxattr(path, "com.apple.provenance", nil, 0, 0, 0) >= 0 else { continue }
                }
                if apps.has(key) || used.contains(path) || labels.contains(key) { continue }
                found[key, default: (key, sure, [])].paths.append(path)
                if !sure { found[key]?.name = name }
            }
        }
        let sizes = diskSizes(found.values.flatMap(\.paths))
        return found.values.map { entry in
            Item(id: entry.paths[0], group: entry.sure ? t("Recognized by their identifier") : t("Recognized by name only"),
                 name: entry.name, desc: entry.sure ? t("No installed app has this identifier.") : t("Check that you no longer need this folder."),
                 risk: entry.sure ? .safe : .check, targets: entry.paths.map { Target(op: .trash($0), kb: sizes[$0] ?? 0) },
                 fate: t("Moved to the Trash: you can put it back until you empty it."))
        } + accessClients().filter { refusal(clearing: $0) == nil && !apps.has(entryKey($0)) }.map { client in
            Item(id: "access:" + client, group: t("Permissions of deleted apps"), name: client,
                 desc: t("Its permissions are still recorded. System Settings no longer shows them."), risk: .check,
                 targets: [Target(op: .access(client))], fate: t("Cleared directly. If you reinstall the app, it will ask for its permissions again."))
        }
    }
}
