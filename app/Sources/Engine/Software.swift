// Updates, Intel part, services, plug-ins and installation records.
import Foundation

extension Engine {
    // MARK: Homebrew

    struct Cask { let token: String; let apps: [String]; let receipt: String }

    /// Apps installed by Homebrew, according to the records it keeps.
    func casks(root: String? = nil) -> [Cask] {
        let folders = root.map { [$0] } ?? ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"]
        return folders.flatMap(children).compactMap { folder in
            let receipt = "\(folder)/.metadata/INSTALL_RECEIPT.json"
            guard let data = FileManager.default.contents(atPath: receipt),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            let parts = json["uninstall_artifacts"] as? [[String: Any]] ?? []
            let apps = parts.flatMap { part in (part["app"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["target"] as? String ?? $0 as? String } }
            return Cask(token: (folder as NSString).lastPathComponent, apps: apps.map { ($0 as NSString).lastPathComponent }, receipt: receipt)
        }
    }

    func caskName(_ app: String) -> String? { casks().first { $0.apps.contains((app as NSString).lastPathComponent) }?.token }

    static func isNewer(_ new: String, than old: String) -> Bool { new.compare(old, options: .numeric) == .orderedDescending }

    func updates() -> [Item] {
        var items: [Item] = []
        let brewFate = t("Homebrew command, run as shown.")
        let casks = casks()
        func place(_ app: String) -> String? { ["/Applications/\(app)", "\(home)/Applications/\(app)"].first(where: exists) }
        let missing = casks.filter { !$0.apps.isEmpty && $0.apps.allSatisfy { place($0) == nil } }
        for cask in missing {
            let group = t("Missing apps"), name = shortName(cask.apps[0])
            items.append(Item(id: "forget-\(cask.token)", group: group, name: t("%@: forget", name), desc: t("Homebrew thinks it is installed, but it is gone."),
                              risk: .check, targets: [Target(op: .command(["brew", "uninstall", "--cask", "--force", cask.token]))],
                              fate: brewFate, exclusive: "again-\(cask.token)"))
            items.append(Item(id: "again-\(cask.token)", group: group, name: t("%@: reinstall", name), desc: t("Downloads and puts back the latest version."),
                              risk: .check, targets: [Target(op: .command(["brew", "reinstall", "--cask", cask.token]))],
                              fate: brewFate, exclusive: "forget-\(cask.token)"))
        }
        if Shell.find("brew") != nil,
           let json = (try? JSONSerialization.jsonObject(with: Data(Shell.run(["brew", "outdated", "--json=v2", "--greedy"]).out.utf8))) as? [String: Any] {
            func versions(_ entry: [String: Any]) -> (String, String, String) {
                let old = (entry["installed_versions"] as? [String])?.last ?? entry["installed_versions"] as? String ?? "?"
                return (entry["name"] as? String ?? "", old, entry["current_version"] as? String ?? "?")
            }
            for entry in json["casks"] as? [[String: Any]] ?? [] {
                var (token, old, new) = versions(entry)
                if missing.contains(where: { $0.token == token }) { continue }
                let app = casks.first { $0.token == token }?.apps.compactMap(place).first
                // An app that updated itself: its own version is the one that counts
                if let app, let real = plist("\(app)/Contents/Info.plist")["CFBundleShortVersionString"] as? String {
                    old = real
                    if !Engine.isNewer(new.components(separatedBy: ",")[0], than: real) { continue }
                }
                items.append(Item(id: token, group: t("Apps"), name: app.map(shortName) ?? token, desc: t("%@ to %@, with Homebrew", old, new), risk: .safe,
                                  targets: [Target(op: .command(["brew", "upgrade", "--cask", token]))], on: true, fate: brewFate))
            }
            let chosen = Set(Shell.run(["brew", "leaves", "--installed-on-request"]).lines)
            var others: [(String, String)] = []
            for entry in json["formulae"] as? [[String: Any]] ?? [] where entry["pinned"] as? Bool != true {
                let (name, old, new) = versions(entry)
                guard chosen.contains(name) else { others.append((name, "\(name) \(old) → \(new)")); continue }
                items.append(Item(id: "f-\(name)", group: t("Packages"), name: name, desc: t("%@ to %@, with Homebrew", old, new), risk: .safe,
                                  targets: [Target(op: .command(["brew", "upgrade", name]))], on: true, fate: brewFate))
            }
            if !others.isEmpty {
                items.append(Item(id: "deps", group: t("Packages"), name: t("Dependencies (%@)", String(others.count)), desc: t("Installed to make the other packages work."),
                                  risk: .safe, targets: [Target(op: .command(["brew", "upgrade"] + others.map(\.0)))], on: true, fate: brewFate, info: others.map(\.1)))
            }
        }
        // Apps that publish their versions (Sparkle): the update is done in the app
        let feeds = removableApps().filter { caskName($0) == nil }.compactMap { app -> (String, String, String)? in
            let info = plist("\(app)/Contents/Info.plist")
            guard let feed = info["SUFeedURL"] as? String, let version = info["CFBundleShortVersionString"] as? String else { return nil }
            return (app, version, feed)
        }
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: feeds.count) { index in
            let (app, version, feed) = feeds[index]
            guard let latest = Engine.sparkleLatest(feed), Engine.isNewer(latest, than: version) else { return }
            lock.lock(); defer { lock.unlock() }
            items.append(Item(id: app, group: t("To update inside the app"), name: shortName(app), desc: t("%@ to %@", version, latest), risk: .safe, targets: [],
                              blocked: t("Open the app, then use its “Check for Updates” menu.")))
        }
        return items
    }

    /// Latest version announced by the vendor, over https only.
    static func sparkleLatest(_ feed: String) -> String? {
        guard feed.hasPrefix("https://") else { return nil }
        let xml = Shell.run(["curl", "-fsSL", "--proto", "=https", "--proto-redir", "=https", "--max-time", "15", feed]).out
        return sparkleVersions(xml).max { isNewer($1, than: $0) }
    }

    static func sparkleVersions(_ xml: String) -> [String] {
        let pattern = #"sparkle:shortVersionString(?:="|>)\s*([0-9A-Za-z.+-]{1,40})\s*["<]"#
        guard let search = try? NSRegularExpression(pattern: pattern) else { return [] }
        return search.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap { Range($0.range(at: 1), in: xml).map { String(xml[$0]) } }
    }

    // MARK: Intel part

    struct Slice { let offset: Int, size: Int, isArm: Bool, isIntel: Bool }

    /// Parts of a universal program, read in its header; empty for any other file.
    static func slices(_ path: String) -> [Slice] {
        guard let file = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 208), head.count >= 28 else { return [] }
        func number(_ at: Int) -> Int { head[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        let count = number(4)
        guard number(0) == 0xcafebabe, (1...10).contains(count), head.count >= 8 + count * 20 else { return [] }
        return (0..<count).map { index in
            let at = 8 + index * 20, kind = number(at)
            return Slice(offset: number(at + 8), size: number(at + 12), isArm: kind == 0x0100000c && number(at + 4) & 0xff == 0, isIntel: kind == 0x01000007)
        }
    }

    private func universalFiles(_ app: String) -> [(path: String, arm: Slice, intel: Slice)] {
        guard let list = FileManager.default.enumerator(at: URL(fileURLWithPath: app), includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        return list.compactMap { entry in
            guard let url = entry as? URL, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
            let slices = Engine.slices(url.path)
            guard let arm = slices.first(where: \.isArm), let intel = slices.first(where: \.isIntel) else { return nil }
            return (url.path, arm, intel)
        }
    }

    /// Rights that macOS grants only with the vendor's signature: with a local one, it refuses to start the app.
    static func needsVendorSignature(_ app: String) -> Bool {
        let names = FileManager.default.enumerator(atPath: app)?.lazy.compactMap { $0 as? String }
        if names?.contains(where: { $0.hasSuffix("embedded.provisionprofile") }) == true { return true }
        let rights = Shell.run(["codesign", "-d", "--entitlements", "-", "--xml", app]).out
        return ["com.apple.application-identifier", "com.apple.developer."].contains { rights.contains($0) }
    }

    func intelApps() -> [Item] {
        var arm: Int32 = 0, size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0) == 0, arm == 1 else { return [] }
        return removableApps().compactMap(intelItem)
    }

    /// Row of one app, or nil if its Intel part cannot be removed.
    func intelItem(_ app: String) -> Item? {
        var info = stat()
        // Those from the App Store belong to the system
        guard lstat(app, &info) == 0, info.st_uid == getuid(), !holdsProtected(app) else { return nil }
        let files = universalFiles(app)
        let kb = files.reduce(0) { $0 + $1.intel.size } / 1024
        guard kb >= 1024, !Engine.needsVendorSignature(app) else { return nil }
        return Item(id: app, group: t("Apps concerned"), name: shortName(app), desc: t("Its signature changes: its updates may fail."), risk: .danger,
                    targets: [Target(op: .thin(app), kb: kb)], fate: t("App changed in place. A full copy goes to the Trash first."),
                    blocked: isRunning(app) ? t("Open: quit %@ first.", shortName(app)) : "", info: files.map { tilde($0.path) })
    }

    func thin(_ app: String) -> (problem: String?, note: String) {
        guard Engine.isClean(app), removableApps().contains(app), !holdsProtected(app), !isRunning(app) else { return (t("Path refused"), "") }
        guard !Engine.needsVendorSignature(app) else { return (t("Refused: this app only starts with its vendor's signature."), "") }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX"); stamp.dateFormat = "yyyyMMdd-HHmmss"
        let backup = "\(trash)/\(shortName(app)) (\(t("copy")) \(stamp.string(from: Date()))).app"
        guard Shell.run(["ditto", app, backup]).ok else { return (t("Copy failed: nothing changed."), "") }
        do {
            for file in universalFiles(app) {
                let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]
                let source = try FileHandle(forReadingFrom: URL(fileURLWithPath: file.path))
                try source.seek(toOffset: UInt64(file.arm.offset))
                let part = try source.read(upToCount: file.arm.size) ?? Data()
                try source.close()
                guard part.count == file.arm.size else { throw CocoaError(.fileReadCorruptFile) }
                try part.write(to: URL(fileURLWithPath: file.path), options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: mode ?? 0o755], ofItemAtPath: file.path)
            }
            // A local signature cannot meet the requirements tied to the vendor: they are not kept
            if Shell.run(["codesign", "--force", "--deep", "--preserve-metadata=entitlements,flags,runtime", "--sign", "-", app]).ok,
               Shell.run(["codesign", "--verify", "--deep", "--strict", app]).ok { return (nil, t("Copy in the Trash: %@", shortName(backup))) }
        } catch {}
        // Failure: the original app is put back
        try? FileManager.default.removeItem(atPath: app)
        return Shell.run(["ditto", backup, app]).ok ? (t("Failed: the original app was put back."), "")
            : (t("Failed: the original app is in the Trash (%@).", shortName(backup)), "")
    }

    // MARK: startup and extensions

    private enum Owner { case present, sameTeam, missing, unknown }

    private func owner(_ id: String, _ signed: String, _ apps: Installed) -> Owner {
        if id.isEmpty { return .unknown }
        if apps.has(id.lowercased()) { return .present }
        if exists(signed), let team = teamID(signed), apps.teams.contains(team) { return .sameTeam }
        return .missing
    }

    private func describe(_ owner: Owner) -> (group: String, risk: Risk) {
        switch owner {
        case .present, .sameTeam: return (t("App present"), .danger)
        case .missing: return (t("App missing"), .check)
        case .unknown: return (t("Unknown origin"), .danger)
        }
    }

    private func movedFate(_ path: String) -> String {
        path.hasPrefix("/Library/") ? t("Moved to the Trash, with your password or Touch ID.") : t("Moved to the Trash: you can put it back until you empty it.")
    }

    func services() -> [Item] {
        let apps = installed()
        return startupFolders.flatMap(children).compactMap { path in
            guard path.hasSuffix(".plist"), !isProtected(path) else { return nil }
            let info = plist(path), label = info["Label"] as? String ?? ""
            if label.hasPrefix("com.apple.") { return nil }
            let program = Engine.program(info)
            let state = label.isEmpty ? "" : Shell.run(["launchctl", "print", "\(serviceDomain(path))/\(label)"]).lines
                .first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("state = ") } ?? ""
            let status = state.isEmpty ? t("Not loaded") : state.hasSuffix("= running") ? t("Running") : t("Waiting")
            let lost = !program.hasPrefix("/") ? false : !exists(program)
            // Program stored outside the folders of app tools (e.g. a user's script): nothing says that its app is missing
            let own = Engine.livePrograms(info).contains { !$0.hasPrefix("/Library/") && !$0.hasPrefix(library + "/") }
            let found = owner(label, program, apps)
            let (group, risk) = describe(found == .missing && own ? .unknown : found)
            return Item(id: path, group: group, name: label.isEmpty ? shortName(path) : label,
                        desc: lost ? t("%@. Its program no longer exists: it does nothing.", status) : t("%@. Removing it may stop a feature of its app.", status),
                        risk: lost ? .safe : risk, targets: [Target(op: .service(path, label))], fate: movedFate(path),
                        info: program.isEmpty ? [] : [t("Program started: %@", tilde(program))])
        }
    }

    static let pluginKinds = ["systemextension": "System extension", "kext": "Kernel extension", "bundle": "Module", "plugin": "Module",
                              "workflow": "Automator workflow", "prefPane": "Settings pane", "qlgenerator": "Quick Look preview",
                              "mdimporter": "Spotlight importer", "saver": "Screen saver", "component": "Audio component",
                              "appex": "App extension", "driver": "Driver", "xpc": "XPC service"]

    func plugins() -> [Item] {
        let apps = installed()
        let skipped = (libraryFolders + ["Developer", "Frameworks"]).map { "/\($0)/" } + [".app/", ".framework/"]
        let states = Shell.run(["systemextensionsctl", "list"]).lines
        let sip = Shell.run(["csrutil", "status"]).out.contains("enabled")
        let bundles = [library, "/Library"].flatMap {
            Shell.run(["find", $0, "-maxdepth", "5", "-path", "*/Contents/Info.plist", "-type", "f"]).lines
        }.filter { path in !skipped.contains { path.contains($0) } }.map { String($0.dropLast("/Contents/Info.plist".count)) }
        var items: [Item] = []
        for path in bundles where !isProtected(path) {
            let id = bundleID(path), kind = (path as NSString).pathExtension
            if id.lowercased().hasPrefix("com.apple.") { continue }
            let isSystem = kind == "systemextension"
            let (group, risk) = describe(owner(id, path, apps))
            var desc = Engine.pluginKinds[kind].map { t($0) } ?? kind
            if isSystem, let line = states.first(where: { $0.contains("\t\(id) (") }) {
                desc += line.contains("[activated enabled]") ? ", " + t("active") : ", " + t("inactive")
            }
            items.append(Item(id: path, group: group, name: shortName(path), desc: desc, risk: risk,
                              targets: [Target(op: isSystem ? .systemExtension(path) : .trash(path))],
                              fate: isSystem ? t("Removed by macOS, then restart.") : movedFate(path),
                              blocked: isSystem && sip ? t("Protected by macOS (SIP). Remove it from its app.") : ""))
        }
        let sizes = diskSizes(items.map(\.id))
        for i in items.indices { items[i].targets[0].kb = sizes[items[i].id] ?? 0 }
        return items
    }

    func receipts() -> [Item] {
        Shell.run(["pkgutil", "--pkgs"]).lines.filter { !$0.hasPrefix("com.apple.") }.map { id in
            let info = Shell.run(["pkgutil", "--pkg-info", id]).lines
            func value(_ key: String) -> String { info.first { $0.hasPrefix(key + ": ") }.map { String($0.dropFirst(key.count + 2)) } ?? "" }
            let root = "/" + value("location")
            let files = Shell.run(["pkgutil", "--only-files", "--files", id]).lines
            let left = files.filter { exists("\(root)/\($0)") || exists("/\($0)") }.count
            return Item(id: id, group: left == 0 ? t("Files gone") : t("Files present"), name: id,
                        desc: t("Version %@. %@ files out of %@ still in place.", value("version"), String(left), String(files.count)),
                        risk: left == 0 ? .safe : .check, targets: [Target(op: .admin(["pkgutil", "--forget", id]))],
                        fate: t("Only the receipt is erased. Installed files stay."), info: [t("Installed in: %@", root)])
        }
    }
}
