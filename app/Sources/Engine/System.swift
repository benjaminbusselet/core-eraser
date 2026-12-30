// Maintenance, state of the Mac, network, hidden settings, Trash watching.
import AppKit

struct Reading: Identifiable {
    let name: String
    let value: String
    let good: Bool?             // nil: not measured
    var id: String { name }
}

struct DiskSpace {
    var total = 0, free = 0         // in KB
    var used: Int { total - free }
}

/// macOS setting missing from System Settings.
struct HiddenSetting {
    let id: String                  // "domain key", shown in Details
    let group: String, name: String, desc: String
    let value: AnyHashable          // value when the setting is enabled
    let relaunch: String            // app to restart
    var domain: String { id.components(separatedBy: " ")[0] }
    var key: String { id.components(separatedBy: " ")[1] }
}

let hiddenSettings: [HiddenSetting] = [
    .init(id: "com.apple.finder AppleShowAllFiles", group: "Finder", name: "Show hidden files",
          desc: "Shows files whose name starts with a dot.", value: true, relaunch: "Finder"),
    .init(id: "com.apple.finder _FXShowPosixPathInTitle", group: "Finder", name: "Full path in the title",
          desc: "Shows the folder's location at the top of the window.", value: true, relaunch: "Finder"),
    .init(id: "com.apple.finder QuitMenuItem", group: "Finder", name: "Allow quitting the Finder",
          desc: "Adds “Quit” to the Finder menu.", value: true, relaunch: "Finder"),
    .init(id: "com.apple.desktopservices DSDontWriteNetworkStores", group: "Finder", name: "No .DS_Store on network disks",
          desc: "Avoids leaving these files on shared disks.", value: true, relaunch: ""),
    .init(id: "com.apple.desktopservices DSDontWriteUSBStores", group: "Finder", name: "No .DS_Store on USB drives",
          desc: "Avoids leaving these files on external disks.", value: true, relaunch: ""),
    .init(id: "com.apple.dock static-only", group: "Dock", name: "Open apps only",
          desc: "Hides the shortcuts of closed apps.", value: true, relaunch: "Dock"),
    .init(id: "com.apple.dock showhidden", group: "Dock", name: "Dim hidden apps",
          desc: "Makes the icon of hidden apps paler.", value: true, relaunch: "Dock"),
    .init(id: "com.apple.dock autohide-delay", group: "Dock", name: "No delay for a hidden Dock",
          desc: "It comes back at once, if it hides automatically.", value: 0, relaunch: "Dock"),
    .init(id: "com.apple.screencapture disable-shadow", group: "Screenshots", name: "No shadow around windows",
          desc: "Gives images that are easier to crop.", value: true, relaunch: "SystemUIServer"),
    .init(id: "com.apple.screencapture type", group: "Screenshots", name: "JPEG screenshots",
          desc: "Lighter files than the original PNG.", value: "jpg", relaunch: "SystemUIServer")
]

/// Reads and writes macOS settings; replaceable in tests.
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
        let command = t("Command run. No personal file deleted.")
        func item(_ id: String, _ group: String, _ name: String, _ desc: String, _ risk: Risk, _ ops: [Op], on: Bool = false) -> Item {
            Item(id: id, group: group, name: name, desc: desc, risk: risk, targets: ops.map { Target(op: $0) }, on: on, fate: command)
        }
        return [
            item("disk", t("Check"), t("Disk structure"), t("Read only. The Mac may slow down for a moment."), .safe,
                 [Engine.verifyDisk], on: true),
            item("open", t("Rebuild"), t("“Open With” menu"), t("Fixes duplicate or missing apps in the menu."), .safe,
                 [.command([Engine.lsregister, "-gc", "-r", "-f", "-apps", "system,local,user"])]),
            item("spotlight", t("Rebuild"), t("Spotlight index"), t("Fixes search, which is incomplete meanwhile."), .check,
                 [.admin(["mdutil", "-E", "/System/Volumes/Data"])]),
            item("dns", t("Network"), t("DNS cache"), t("Flush it when a site no longer opens."), .safe,
                 [.admin(["dscacheutil", "-flushcache"]), .admin(["killall", "-HUP", "mDNSResponder"])])
        ]
    }

    // MARK: state of the Mac

    func diskSpace() -> DiskSpace {
        let values = try? FileManager.default.attributesOfFileSystem(forPath: home)
        return DiskSpace(total: ((values?[.systemSize] as? Int) ?? 0) / 1024, free: ((values?[.systemFreeSize] as? Int) ?? 0) / 1024)
    }

    /// One refused access among these folders is enough; a missing folder is ignored.
    func hasFullDiskAccess() -> Bool {
        !["Library/Safari", "Library/Mail", "Library/Messages", ".Trash"].contains { folder in
            do { _ = try FileManager.default.contentsOfDirectory(atPath: "\(home)/\(folder)"); return false } catch {
                return (error as NSError).code == NSFileReadNoPermissionError
            }
        }
    }

    /// SMART state of the disk. Under load, diskutil sometimes wrongly answers "Not Supported": up to three reads.
    static func diskReading(pause: TimeInterval = 0.5, _ read: () -> String?) -> Reading {
        for attempt in 1...3 {
            let smart = read() ?? ""
            if !["", "Not Supported"].contains(smart) {
                let good = smart == "Verified"
                return Reading(name: t("Disk"), value: good ? t("Good") : t("Needs attention"), good: good)
            }
            if attempt < 3 { Thread.sleep(forTimeInterval: pause) }
        }
        return Reading(name: t("Disk"), value: t("Not measured"), good: nil)
    }

    /// Checks the disk structure, read-only.
    static let verifyDisk = Op.command(["diskutil", "verifyVolume", "/"])

    /// Conclusion of this check: healthy only if macOS says so.
    static func diskVerdict(_ result: ShellResult) -> (ok: Bool, message: String) {
        let text = result.out + result.err
        if text.contains("corrupt") || text.contains("needs to be repaired") { return (false, t("Errors found on the disk. Repair it with Disk Utility.")) }
        if result.ok, text.contains("appears to be OK") { return (true, t("Disk structure: no error found.")) }
        return (false, t("The disk check did not finish."))
    }

    func diskReading() -> Reading {
        Engine.diskReading { plistOutput(["diskutil", "info", "-plist", "/"])["SMARTStatus"] as? String }
    }

    func health() -> [Reading] {
        func says(_ args: [String], _ text: String) -> Bool { Shell.run(args).out.contains(text) }
        let pressure = Shell.run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        func onOff(_ on: Bool) -> String { on ? t("On") : t("Off") }
        let vault = says(["fdesetup", "status"], "FileVault is On"), sip = says(["csrutil", "status"], "enabled")
        let gate = says(["spctl", "--status"], "enabled")
        let wall = !says(["/usr/libexec/ApplicationFirewall/socketfilterfw", "--getglobalstate"], "State = 0")
        let access = hasFullDiskAccess()
        return [
            diskReading(),
            Reading(name: t("Memory"), value: pressure == "1" ? t("Normal") : t("Under pressure"), good: pressure == "1"),
            Reading(name: t("FileVault encryption"), value: onOff(vault), good: vault),
            Reading(name: t("System protection"), value: onOff(sip), good: sip),
            Reading(name: t("App checks"), value: onOff(gate), good: gate),
            Reading(name: t("Firewall"), value: onOff(wall), good: wall),
            Reading(name: t("Full Disk Access"), value: access ? t("Granted") : t("Missing"), good: access)
        ]
    }

    private func plistOutput(_ args: [String]) -> [String: Any] {
        (try? PropertyListSerialization.propertyList(from: Data(Shell.run(args).out.utf8), format: nil)) as? [String: Any] ?? [:]
    }

    // MARK: network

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
        func part(_ title: String, _ list: [String]) -> String { "\(title) " + (list.isEmpty ? t("none") : list.joined(separator: ", ")) }
        return [part(t("DNS servers:"), dns), part(t("Active proxies:"), proxies), part(t("Added to /etc/hosts:"), hosts)].joined(separator: "\n")
    }

    func dnsTest(_ site: String) -> String {
        guard site.range(of: "^[A-Za-z0-9][A-Za-z0-9.-]*$", options: .regularExpression) != nil else { return t("Invalid site name") }
        let lines = Shell.run(["dig", "+noall", "+answer", "+stats", site]).lines
        let time = lines.first { $0.contains("Query time:") }?.components(separatedBy: "time: ").last ?? "?"
        let address = lines.last { !$0.hasPrefix(";") }?.split(whereSeparator: \.isWhitespace).last.map(String.init)
        return address.map { "\(site) : \($0), \(time.replacingOccurrences(of: "msec", with: "ms"))" } ?? t("No answer")
    }

    func speedTest() -> String {
        let result = Shell.run(["networkQuality", "-c"])
        guard let json = (try? JSONSerialization.jsonObject(with: Data(result.out.utf8))) as? [String: Any],
              let down = json["dl_throughput"] as? Double, let up = json["ul_throughput"] as? Double else { return t("Failed") }
        return t("%@ Mbit/s down, %@ up", String(Int(down / 1_000_000)), String(Int(up / 1_000_000)))
    }

    // MARK: hidden settings

    private var originalsFile: String { "\(data)/reglages-origine.plist" }

    func isOn(_ setting: HiddenSetting) -> Bool {
        let now = prefs.get(setting.domain, setting.key)
        switch setting.value.base {
        case is Bool:
            // Depending on who wrote it, "yes" is a boolean, a number or a text
            return (now as? NSNumber)?.boolValue ?? ["1", "yes", "true"].contains((now as? String ?? "").lowercased())
        case let number as Int: return (now as? NSNumber)?.doubleValue == Double(number)
        default: return now as? String == setting.value.base as? String
        }
    }

    func settingItems() -> [Item] {
        hiddenSettings.map { s in
            Item(id: s.id, group: t(s.group), name: t(s.name), desc: t(s.desc), risk: .safe, targets: [Target(op: .setting(s.id, true))],
                 on: isOn(s), fate: t("macOS setting changed. No file deleted."))
        }
    }

    /// The original value is recorded before the first change.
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

    /// Puts every setting changed by core-eraser back to its original value.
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

    // MARK: watches

    /// launchd starts the app itself when one of these folders changes: it has Full Disk Access.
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
        // What is already there will not be reported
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

    /// True if the watcher starts an app that is no longer in place (moved or renamed).
    func isBroken(_ watch: Watch) -> Bool {
        guard let program = (plist(agent(watch.rawValue))["ProgramArguments"] as? [String])?.first else { return false }
        return !exists(program)
    }

    static func program(_ info: [String: Any]) -> String { info["Program"] as? String ?? (info["ProgramArguments"] as? [String])?.first ?? "" }

    /// What a service really runs: the script rather than the interpreter (/bin/bash). Empty if that program no longer exists.
    static func livePrograms(_ info: [String: Any]) -> [String] {
        let all = ([program(info)] + (info["ProgramArguments"] as? [String] ?? [])).filter { $0.hasPrefix("/") }
        let own = all.filter { path in !["/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/"].contains { path.hasPrefix($0) } }
        return (own.isEmpty ? all : own).filter(exists)
    }

    /// Services whose program still exists: file, name and programs.
    func liveServices() -> [(file: String, label: String, programs: [String])] {
        startupFolders.flatMap(children).filter { $0.hasSuffix(".plist") }.compactMap { file in
            let info = plist(file), programs = Engine.livePrograms(info)
            return programs.isEmpty ? nil : (file, info["Label"] as? String ?? "", programs)
        }
    }

    /// Files of the startup folders and the program each one runs, except those of Core-Eraser.
    private func startupEntries() -> [String: String] {
        let mine = Set(Watch.allCases.map { agent($0.rawValue) })
        let files = startupFolders.flatMap(children).filter { $0.hasSuffix(".plist") && !mine.contains($0) }
        return Dictionary(files.map { ($0, Engine.program(plist($0))) }, uniquingKeysWith: { first, _ in first })
    }

    func noteStartup() throws {
        try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: startupEntries(), format: .xml, options: 0).write(to: URL(fileURLWithPath: startupFile))
    }

    /// Services added, or whose program changed, since the last run.
    func newStartup() -> [(file: String, program: String)] {
        guard exists(startupFile) else { return [] }
        let known = plist(startupFile)
        return startupEntries().filter { known[$0.key] as? String != $0.value }.map { (file: $0.key, program: $0.value) }.sorted { $0.file < $1.file }
    }

    func startupCheck() {
        Thread.sleep(forTimeInterval: 1)    // lets the file finish being written
        let added = newStartup()
        // Recorded before the alert: a service is reported only once
        try? noteStartup()
        for (file, program) in added {
            let name = plist(file)["Label"] as? String ?? shortName(file)
            alert(t("%@ will be able to start on its own. Program: %@. File: %@.", name, program.isEmpty ? "?" : tilde(program), tilde(file)), t("Show services"), link: "services")
        }
    }

    /// macOS alert, shown even when the app is closed. "link": screen to open.
    private func alert(_ text: String, _ button: String, link: String) {
        var answer: CFOptionFlags = 0
        CFUserNotificationDisplayAlert(0, kCFUserNotificationNoteAlertLevel, nil, nil, nil, "Core-Eraser" as CFString, text as CFString,
                                       button as CFString, t("Later") as CFString, nil, &answer)
        if answer & 3 == kCFUserNotificationDefaultResponse { Shell.run(["open", "-a", Bundle.main.bundlePath, "core-eraser://\(link)"]) }
    }

    func removeAgent(_ name: String) {
        let path = agent(name)
        guard exists(path) else { return }
        Shell.run(["launchctl", "bootout", "gui/\(getuid())/\(appID).\(name)"])
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Apps that reached the Trash less than 2 minutes ago, with their files left in place.
    func recentlyTrashed() -> [(app: String, files: [String])] {
        let fresh = children(trash).filter { path in
            var info = stat()
            return path.hasSuffix(".app") && lstat(path, &info) == 0 && Date().timeIntervalSince1970 - Double(info.st_ctimespec.tv_sec) < 120
        }
        guard !fresh.isEmpty else { return [] }
        let apps = installed()
        return fresh.compactMap { app in
            // App still installed elsewhere (e.g. copy made before removing the Intel part): nothing to report
            if apps.has(bundleID(app).lowercased()) { return nil }
            let files = relatedFiles(appKeys(app)).filter { !apps.has(entryKey(($0 as NSString).lastPathComponent)) }
            return files.isEmpty ? nil : (app, files)
        }
    }

    func trashCheck() {
        for (app, files) in recentlyTrashed() {
            let size = sizeText(diskSizes(files).values.reduce(0, +))
            let text = t("%@ is in the Trash. %@ related files are still on the disk (%@).", shortName(app), String(files.count), size)
            alert(text, t("Open Core-Eraser"), link: "home")
        }
    }
}
