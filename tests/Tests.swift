// Tests of the engine. Each uses a temporary home folder, with fake apps: nothing is touched on the real Mac.
import Foundation
import SQLite3

var passed = 0, failed = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passed += 1; print("  ok    \(name)") } else { failed += 1; print("  FAILED \(name)") }
}

let files = FileManager.default
final class Home {
    let path: String
    let engine: Engine
    var memory: [String: Any] = [:]
    init() {
        path = NSTemporaryDirectory().replacingOccurrences(of: "//", with: "/") + "ce-" + UUID().uuidString
        engine = Engine(home: path)
        engine.accessBase = "\(path)/TCC.db"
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
    check("admin: /Library to the Trash", e.adminAllowed(["mv", "/Library/Foo/x.plugin", "\(trash)/x.plugin"]))
    check("admin: app to the Trash", e.adminAllowed(["mv", "/Applications/A B.app", "\(trash)/A B.app"]))
    check("admin: system tool by path name", e.adminAllowed(["rm", "-rf", "/Library/Caches/com.x"]) && e.adminAllowed(["rm", "-rf", "/private/var/log/install.log.0.gz"]))
    for (name, args) in [("outside /Library", ["mv", "/etc/hosts", "\(trash)/hosts"]), ("to another folder", ["mv", "/Library/Foo", "/tmp/Foo"]),
                         ("to a subfolder of the Trash", ["mv", "/Applications/A.app", "\(trash)/x/A.app"]),
                         ("path with ..", ["mv", "/Library/../etc/hosts", "\(trash)/hosts"]), ("delete the root", ["rm", "-rf", "/"]),
                         ("delete the whole /Library/Caches", ["rm", "-rf", "/Library/Caches"]), ("delete with ..", ["rm", "-rf", "/Library/Caches/.."]),
                         ("delete a log in use", ["rm", "-rf", "/private/var/log/system.log"]), ("delete deeper", ["rm", "-rf", "/Library/Caches/a/b"]),
                         ("reset the extensions", ["systemextensionsctl", "reset"]), ("trapped extension", ["systemextensionsctl", "uninstall", "TC3Q7MAJXF", "a;b"]),
                         ("pkgutil option", ["pkgutil", "--forget", "--volume"]), ("other command", ["sh", "-c", "id"]),
                         ("trapped snapshot date", ["tmutil", "deletelocalsnapshots", "/"])] {
        check("admin refused: \(name)", !e.adminAllowed(args))
    }
    let trap = "/x$(touch \(h.path)/TRAP)'`touch \(h.path)/TRAP`\"y"
    let out = Shell.run(["/bin/sh", "-c", Engine.adminScript([["echo", trap], ["false"], ["echo", "b"]])]).lines
    check("a trapped path does not run", !h.has("TRAP") && out.contains(trap))
    check("each command reports its own success", out.contains("CE_OK_0") && !out.contains("CE_OK_1") && out.contains("CE_OK_2"))
    let mixed = Engine.adminResults(["CE_OK_0", "rm: /a: Operation not permitted", "CE_KO_1", "rm: /b: other", "CE_KO_2", "CE_KO_3"])
    check("each failure keeps its own error", mixed.done == [0] && mixed.errors == [1: t("Locked by macOS."), 2: "rm: /b: other", 3: ""])
    check("real failure read with its message", Engine.adminResults(Shell.run(["/bin/sh", "-c", Engine.adminScript([["ls", "/missing-ce"], ["true"]])]).lines).errors[0]?.contains("missing-ce") == true)
    check("folder locked by macOS recognized, ordinary folder not", isLocked("/System") && !isLocked(h.path) && !isLocked("\(h.path)/absent"))
    check("ordinary command outside the list refused", !h.ok(.command(["rm", "-rf", h.path])) && h.has("Library"))
    check("Trash refused outside the home folder", !h.ok(.trash("/etc/hosts")))
    check("whole Library and Documents refused", !h.ok(.trash("\(h.path)/Library")) && !h.ok(.trash("\(h.path)/Documents")))
    check("deletion refused outside caches and logs", !h.ok(.erase("\(h.path)/Library/Preferences")) && h.has("Library/Preferences"))
    check("deletion refused with ..", !h.ok(.erase("\(h.path)/Library/Caches/../Preferences")) && h.has("Library/Preferences"))
    check("deletion of the whole Caches folder refused", !h.ok(.erase("\(h.path)/Library/Caches")))
    check("npx refused outside its folder", !h.ok(.npx("\(h.path)/Library/Preferences")) && h.has("Library/Preferences"))
}

func protection() {
    let h = Home(), e = h.engine
    let keep = h.file("Library/Preferences/com.test.keep.plist"), inside = h.file("Library/Caches/com.test.x/keep/a")
    try! e.protect(keep); try! e.protect("\(h.path)/Library/Caches/com.test.x/keep")
    check("protected item never trashed", !h.ok(.trash(keep)) && exists(keep))
    check("folder holding a protected item: untouched", !h.ok(.erase("\(h.path)/Library/Caches/com.test.x")) && exists(inside))
    check("the list is written with ~", (try! String(contentsOfFile: "\(e.data)/exclusions.txt", encoding: .utf8)).hasPrefix("~/Library/Preferences"))
    try! e.unprotect(keep)
    check("protection removed: to the Trash", h.ok(.trash(keep)) && h.has(".Trash/com.test.keep.plist"))
    try! e.protect("\(h.path)/Library/Logs/*.keep")
    check("wildcard accepted", e.isProtected("\(h.path)/Library/Logs/a.keep") && !e.isProtected("\(h.path)/Library/Logs/a.log"))
    check("core-eraser files protected", e.isProtected("\(h.path)/Library/Preferences/\(appID).plist") && e.isProtected(e.data))
}

func actions() {
    let h = Home(), e = h.engine
    for _ in 0..<2 { _ = h.ok(.trash(h.file("a.txt"))) }
    check("same name twice: nothing overwritten", h.has(".Trash/a.txt") && h.has(".Trash/a.txt.1"))
    let one = h.folder("Library/Logs/one"), two = h.folder("Library/Logs/two")
    e.dryRun = true
    check("dry run: nothing moves", h.ok(.erase(one)) && h.ok(.trash(two)) && exists(one) && exists(two))
    check("dry run: no administrator rights requested", h.ok(.admin(["dscacheutil", "-flushcache"])))
    e.dryRun = false
    check("only the target is deleted", h.ok(.erase(one)) && !exists(one) && exists(two))
    h.file("Library/Containers/com.x/Data/Library/Caches/a")
    check("container cache emptied, folder kept", h.ok(.eraseContents("\(h.path)/Library/Containers/com.x/Data/Library/Caches"))
          && h.has("Library/Containers/com.x/Data/Library/Caches") && !h.has("Library/Containers/com.x/Data/Library/Caches/a"))
    let zsh = h.file(".zsh_history", "ls")
    check("terminal history: copy in the Trash, empty file", h.ok(.zshHistory(zsh)) && h.has(".Trash/.zsh_history") && files.contents(atPath: zsh) == Data())
    let agent = h.file("Library/LaunchAgents/com.test.x.plist")
    check("service of the home folder removed", h.ok(.service(agent, "com.test.ce.absent")) && !exists(agent))
    check("service outside the expected folders refused", !h.ok(.service(h.file("b.plist"), "x")) && h.has("b.plist"))
}

func apps() {
    check("key: vendor prefix and group removed", entryKey("ABCDE12345.group.com.Test.App.plist") == "com.test.app")
    check("key: variant recognized, neighbour not", keyMatches("com.test.app.helper", ["com.test.app"]) && !keyMatches("com.test.apple", ["com.test.app"]))
    let h = Home(), e = h.engine
    let app = h.app("CoreEraserTest", "com.test.coreeraser.app")
    _ = h.app("CoreEraserTest Pro", "com.test.coreeraser.pro")
    h.file("Library/Preferences/com.test.coreeraser.app.plist"); h.file("Library/Preferences/com.test.other.plist")
    h.file("Library/Caches/com.test.coreeraser.app/a"); h.file("Library/Application Support/com.test.coreeraser.app/a")
    h.file("Library/Application Support/CoreEraserTest/a")
    let items = e.uninstallItems(app)
    func item(_ part: String) -> Item? { items.first { $0.targets.contains { ($0.path ?? "").hasSuffix(part) } } }
    check("uninstall: app, settings and caches checked", item("CoreEraserTest.app")?.on == true && item("Preferences/com.test.coreeraser.app.plist")?.on == true && item("Caches/com.test.coreeraser.app")?.on == true)
    check("uninstall: data never checked", item("Application Support/com.test.coreeraser.app")?.on == false)
    check("uninstall: shared folder apart, not checked", item("Application Support/CoreEraserTest")?.risk == .danger && item("Application Support/CoreEraserTest")?.on == false)
    check("uninstall: other app ignored", item("com.test.other.plist") == nil)
    check("uninstall: app in the Trash", h.ok(.trash(app)) && h.has(".Trash/CoreEraserTest.app"))
    let left = e.leftovers().flatMap(\.targets).compactMap(\.path)
    check("leftovers: deleted app found, installed app not", left.contains { $0.hasSuffix("com.test.coreeraser.app.plist") } && !left.contains { $0.contains("coreeraser.pro") })
    let me = h.app("Core-Eraser", appID)
    check("core-eraser does not offer to uninstall itself", !e.removableApps().contains(me) && e.removableApps().contains { $0.hasSuffix("CoreEraserTest Pro.app") })
    func watch(_ program: String) { (["ProgramArguments": [program, "--run", "sentinel-check"]] as NSDictionary).write(toFile: "\(h.folder("Library/LaunchAgents"))/\(appID).sentinel.plist", atomically: true) }
    let none = e.isBroken(.trash); watch(me); let good = e.isBroken(.trash); watch("\(h.path)/ancienne.app"); let moved = e.isBroken(.trash)
    check("Trash watch: moved app found", !none && !good && moved)
    check("leftovers: nothing is checked", e.leftovers().allSatisfy { !$0.on })
    check("Trash watched: recent app reported with its files", e.recentlyTrashed().first?.files.isEmpty == false)
    h.file("Library/Developer/Xcode/DerivedData/X/a"); h.file("Library/Logs/x.log"); h.file("Documents/.DS_Store")
    // Python records in this folder the files it prepares: the scan must not create anything there
    let python = "\(h.path)/python"
    setenv("PYTHONPYCACHEPREFIX", python, 1)
    let clean = e.cleaning()
    unsetenv("PYTHONPYCACHEPREFIX")
    check("the scan does not create Python's cache again", !exists(python))
    check("cleaning: Xcode, logs and .DS_Store found", ["xcode", "logs", "dsstore"].allSatisfy { id in clean.contains { $0.id == id } })
    let op = Target(op: .trash("/x"))
    func row(blocked: String = "", exclusive: String? = nil) -> Item { Item(id: "x", group: "g", name: "x", desc: "", risk: .safe, targets: [op], blocked: blocked, exclusive: exclusive) }
    check("category checkbox: blocked lines and exclusive choices left out", row().groupTargets == [op] && row(blocked: "ouvert").groupTargets.isEmpty && row(exclusive: "y").groupTargets.isEmpty)
    check("cleaning: caches, histories and cookies apart", clean.allSatisfy { item in
        ["cache-": "Browser caches", "history-": "Browser history", "cookies-": "Browser cookies"].allSatisfy { !item.id.hasPrefix($0.key) || item.group == $0.value }
    })
    check("cleaning: cookies, histories and administrator targets never checked", clean.allSatisfy { !$0.on || ($0.risk == .safe && !$0.targets.contains(where: \.needsAdmin)) })
}

func npx() {
    let h = Home(), folder = h.engine.npxFolder()
    // The real npm gives the real folder: only the detection of a tool in use is tested here
    check("npx folder read", folder.hasSuffix("/_npx"))
    let used = h.folder("npx [a]+(b)")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash"); process.arguments = ["-c", "sleep 20; :", "\(used)/x"]
    try! process.run()
    Thread.sleep(forTimeInterval: 0.3)
    check("tool in use found", h.engine.isUsed(used) && !h.engine.isUsed(h.folder("other")))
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
    check("Firefox: history offered only if visits remain", before && !Engine.hasFirefoxHistory(path) && Engine.hasFirefoxHistory(h.file("illisible.sqlite")))
    sqlite3_open(path, &db)
    check("Firefox: visits deleted, bookmark kept", ok && text("SELECT count(*) FROM moz_historyvisits") == "0" && text("SELECT group_concat(url) FROM moz_places") == "favori")
    check("Firefox: copy in the Trash", h.has(".Trash/places.sqlite"))
    sqlite3_close(db)
    check("Firefox: other file refused", !h.ok(.firefoxHistory(h.file("places.sqlite"))))
}

func settings() {
    let h = Home(), e = h.engine, id = "com.apple.dock static-only", delay = "com.apple.dock autohide-delay"
    h.memory[delay] = 0.5
    // Direct call: perform() would restart the real Dock
    for s in hiddenSettings where [id, delay].contains(s.id) { e.apply(s, on: true); e.apply(s, on: false); e.apply(s, on: true) }
    check("hidden settings: enabled", e.settingItems().filter(\.on).count == 2)
    check("hidden settings: 1 and YES mean yes", { h.memory["com.apple.finder QuitMenuItem"] = "YES"; return e.settingItems().filter(\.on).count == 3 }())
    for s in hiddenSettings { if let saved = plist("\(e.data)/reglages-origine.plist")[s.id] as? [String: Any] { e.prefs.set(s.domain, s.key, saved["value"]) } }
    check("hidden settings: original values recorded", h.memory[id] == nil && h.memory[delay] as? Double == 0.5)
}

func software() {
    check("versions compared by number", Engine.isNewer("1.10", than: "1.9") && !Engine.isNewer("1.9", than: "1.10") && !Engine.isNewer("2.0", than: "2.0"))
    check("Sparkle: both notations read, trapped text ignored", Engine.sparkleVersions("<sparkle:shortVersionString>1.2</x> sparkle:shortVersionString=\"1.10\" <sparkle:shortVersionString>$(id)</x>") == ["1.2", "1.10"])
    check("Sparkle: http refused", Engine.sparkleLatest("http://example.com/feed.xml") == nil)
    check("Homebrew: sizes read", Engine.homebrewSize("/x (12.5MB)") == 12800 && Engine.homebrewSize("/x (4 files, 2GB)") == 2_097_152 && Engine.homebrewSize("/x") == nil)
    let h = Home()
    h.file("Caskroom/demo/.metadata/INSTALL_RECEIPT.json", #"{"uninstall_artifacts":[{"app":["Demo.app"]},{"zap":[]}]}"#)
    check("Homebrew: record read", h.engine.casks(root: "\(h.path)/Caskroom").first.map { $0.token == "demo" && $0.apps == ["Demo.app"] } == true)
    check("trapped host name refused", h.engine.dnsTest("-f/etc/hosts") == t("Invalid site name"))
}

func disk() {
    /// Reads the state with prepared answers; also returns the number of reads.
    func read(_ answers: [String?]) -> (Reading, Int) {
        var count = 0
        let reading = Engine.diskReading(pause: 0) { count += 1; return answers[count - 1] }
        return (reading, count)
    }
    let retry = read(["Not Supported", nil, "Verified"]), none = read(["Not Supported", "", nil]), bad = read(["Failing"])
    check("disk: a failed answer is read again", retry.0.good == true && retry.1 == 3)
    check("disk: three failed answers, not measured", none.0.good == nil && none.0.value == t("Not measured") && none.1 == 3)
    check("disk: failure reported on the first read", bad.0.good == false && bad.1 == 1)
}

func diskCheck() {
    func verdict(_ status: Int32, _ out: String, _ err: String = "") -> (ok: Bool, message: String) { Engine.diskVerdict(ShellResult(status: status, out: out, err: err)) }
    let ok = "The volume /dev/rdisk3s1 with UUID X appears to be OK\nFile system check exit code is 0"
    check("disk check: healthy", verdict(0, ok).ok && verdict(0, ok).message == t("Disk structure: no error found."))
    let bad = verdict(1, "The volume /dev/rdisk3s1 with UUID X was found to be corrupt and needs to be repaired")
    check("disk check: errors found", !bad.ok && bad.message == t("Errors found on the disk. Repair it with Disk Utility."))
    let unclear = t("The disk check did not finish.")
    check("disk check: unclear answer, never healthy", [verdict(0, ""), verdict(1, ok), verdict(1, "", "Error")].allSatisfy { !$0.ok && $0.message == unclear })
}

func startup() {
    let h = Home(), e = h.engine, folder = h.folder("Library/LaunchAgents")
    func service(_ name: String, _ program: String) { (["Label": name, "ProgramArguments": [program]] as NSDictionary).write(toFile: "\(folder)/\(name).plist", atomically: true) }
    func added() -> [String] { e.newStartup().map { shortName($0.file) }.filter { $0.hasPrefix("com.test.") || $0.hasPrefix(appID) } }
    service("com.test.old", "/bin/a")
    check("startup: nothing reported without a first list", added().isEmpty)
    try! e.noteStartup()
    check("startup: existing services ignored", added().isEmpty)
    service("com.test.nouveau", "/bin/b"); service("\(appID).startup", "/bin/c")
    check("startup: addition reported, Core-Eraser not", added().count == 1 && e.newStartup().contains { $0.program == "/bin/b" })
    try! e.noteStartup(); service("com.test.old", "/bin/other")
    check("startup: replaced program reported", e.newStartup().contains { $0.program == "/bin/other" })
    try! e.noteStartup(); try! files.removeItem(atPath: "\(folder)/com.test.old.plist")
    check("startup: removal not reported", added().isEmpty)
}

func liveServices() {
    let h = Home(), e = h.engine, folder = h.folder("Library/LaunchAgents"), script = h.file("dev/copie/copie.sh")
    let app = h.app("CoreEraserCopie", "com.test.copie", in: "dev/copie"), program = h.file("dev/copie/CoreEraserCopie.app/Contents/MacOS/CoreEraserCopie")
    func service(_ name: String, _ args: [String]) { (["Label": name, "ProgramArguments": args] as NSDictionary).write(toFile: "\(folder)/\(name).plist", atomically: true) }
    service("com.test.copie-script", ["/bin/bash", script]); service("com.test.copie-app", [program])
    service("com.test.mort-script", ["/bin/bash", "\(h.path)/absent.sh"]); service("com.test.mort-app", ["\(h.path)/Absente.app/Contents/MacOS/Absente"])
    h.file("Library/Preferences/com.test.copie-script.plist"); h.file("Library/Preferences/com.test.copie.plist"); h.file("Library/Preferences/com.test.mort.plist")
    let state = h.folder("Library/Application Support/CoreEraserCopie"), dead = h.folder("Library/Application Support/CoreEraserMort")
    for path in [state, dead] { setxattr(path, "com.apple.provenance", "x", 1, 0, 0) }
    check("services: a user's script is never called a missing app", e.services().first { $0.name == "com.test.copie-script" }?.group == t("Unknown origin"))
    let left = Set(e.leftovers().flatMap(\.targets).compactMap(\.path))
    check("leftovers: script and app started at login kept", exists(app) && !left.contains { $0.contains("com.test.copie") })
    check("leftovers: folder of an app started at login kept", !left.contains(state) && left.contains(dead))
    check("leftovers: services without a program still offered", left.isSuperset(of: ["\(folder)/com.test.mort-script.plist", "\(folder)/com.test.mort-app.plist", "\(h.path)/Library/Preferences/com.test.mort.plist"]))
}

func access() {
    let h = Home(), base = "\(h.path)/TCC.db"
    var db: OpaquePointer?
    func sql(_ text: String) { sqlite3_open(base, &db); sqlite3_exec(db, text, nil, nil, nil); sqlite3_close(db) }
    sql("""
    CREATE TABLE access(service TEXT, client TEXT, client_type INT, auth_value INT);
    INSERT INTO access VALUES('kTCCServiceSystemPolicyAllFiles','/bin/bash',1,2),('kTCCServiceScreenCapture','com.test.partie',0,2),('kTCCServiceAccessibility','com.test.partie',0,0),
    ('kTCCServiceCamera','com.test.here',0,2),('kTCCServiceCamera','com.apple.missing',0,2),('kTCCServiceCamera','\(appID)',0,2);
    """)
    h.engine.accessBase = base
    h.engine.locate = { $0 == "com.test.here" ? "/Applications/X.app" : nil }
    // Fake tccutil: it refuses a missing app, unless an empty app bears its identifier
    var calls: [[String]] = [], empty = "", deaf = false
    h.engine.accessTool = { args in
        calls.append(args)
        if args[0] == Engine.lsregister { empty = args[1] == "-f" ? bundleID(args[2]) : ""; return ShellResult(status: 0, out: "", err: "") }
        guard empty == args[3] else { return ShellResult(status: 70, out: "", err: "No such bundle identifier") }
        if !deaf { sql("DELETE FROM access WHERE client='\(args[3])'") }
        return ShellResult(status: 0, out: "", err: "")
    }
    func rows() -> [Item] { h.engine.leftovers().filter { $0.id.hasPrefix("access:") } }
    check("access: only the deleted app is offered, never checked", rows().map(\.name) == ["com.test.partie"] && rows().allSatisfy { !$0.on && $0.risk == .check })
    for client in [appID, "/bin/bash", "-x", "a;id", "", "com.apple.missing", "com.test.here"] { check("access: deletion refused for \(client)", !h.ok(.access(client))) }
    h.engine.dryRun = true
    check("access: dry run, nothing starts", h.ok(.access("com.test.partie")) && calls.isEmpty && rows().count == 1)
    h.engine.dryRun = false; deaf = true
    check("access: kept by macOS, it is reported", !h.ok(.access("com.test.partie")))
    deaf = false
    check("access: deleted, those of others kept", h.ok(.access("com.test.partie")) && rows().isEmpty && h.engine.accessClients().count == 4)
    check("access: empty app removed afterwards", empty.isEmpty && calls.last?[1] == "-u" && children("\(h.path)/Applications").isEmpty)
    h.engine.accessBase = "\(h.path)/absent.db"
    check("access: unreadable list, nothing is offered", rows().isEmpty)
}

func intel() {
    let h = Home(), app = h.app("Double", "com.test.double"), program = "\(app)/Contents/MacOS/Double"
    h.folder("Applications/Double.app/Contents/MacOS")
    let source = h.file("a.c", "char gros[3000000] = {1}; int main(void) { return 42 - gros[0] * 42; }")
    guard Shell.run(["clang", "-arch", "arm64", "-arch", "x86_64", source, "-o", program]).ok else { return check("build of a universal app", false) }
    Shell.run(["codesign", "--force", "--sign", "-", app])
    check("universal program recognized, text ignored", Engine.slices(program).count == 2 && Engine.slices(source).isEmpty)
    let result = h.engine.thin(app)
    check("Intel part removed, app still valid and runnable", result.problem == nil && Shell.run(["lipo", "-archs", program]).out.trimmingCharacters(in: .whitespacesAndNewlines) == "arm64"
          && Shell.run(["codesign", "--verify", "--deep", "--strict", app]).ok && Shell.run([program]).ok)
    check("full copy in the Trash", children("\(h.path)/.Trash").contains { Engine.slices("\($0)/Contents/MacOS/Double").count == 2 })
    check("app outside the expected folders refused", h.engine.thin("\(h.path)/.Trash").problem != nil)

    // Rights reserved for the vendor: with a local signature, macOS would refuse to start the app
    guard Shell.run(["clang", "-arch", "arm64", "-arch", "x86_64", source, "-o", program]).ok else { return check("second build of a universal app", false) }
    Shell.run(["codesign", "--force", "--sign", "-", app])
    check("app without reserved rights offered", h.engine.intelApps().contains { $0.id == app })
    func untouched() -> Bool { !h.engine.intelApps().contains { $0.id == app } && h.engine.thin(app).problem != nil && Engine.slices(program).count == 2 }
    let rights = h.file("rights.plist", "<plist version=\"1.0\"><dict><key>com.apple.developer.team-identifier</key><string>TEST</string></dict></plist>")
    check("signature with a reserved right", Shell.run(["codesign", "--force", "--entitlements", rights, "--sign", "-", app]).ok)
    check("reserved right: app neither offered nor changed", untouched())
    Shell.run(["codesign", "--force", "--sign", "-", app])
    h.file("Applications/Double.app/Contents/embedded.provisionprofile", "test")
    check("vendor profile: app neither offered nor changed", untouched())
}

func texts(_ root: String) {
    var missing: [String] = []
    let list = files.enumerator(atPath: "\(root)/app/Sources")!.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
    let search = try! NSRegularExpression(pattern: #"\bt\("((?:[^"\\]|\\.)*)""#)
    var keys = hiddenSettings.flatMap { [$0.group, $0.name, $0.desc] } + Engine.pluginKinds.values
    for name in list {
        let code = try! String(contentsOfFile: "\(root)/app/Sources/\(name)", encoding: .utf8)
        keys += search.matches(in: code, range: NSRange(code.startIndex..., in: code)).map { String(code[Range($0.range(at: 1), in: code)!]) }
    }
    for key in Set(keys) where french[key] == nil { missing.append(key) }
    check("every text has its translation \(missing)", missing.isEmpty)
    let unused = Set(french.keys).subtracting(keys)
    check("no useless translation \(unused)", unused.isEmpty)
    func count(_ text: String) -> Int { text.components(separatedBy: "%@").count }
    check("same number of values in each language", french.allSatisfy { count($0.key) == count($0.value) })
    appLang = "en"
    check("English: text and sizes", t("%@ to %@", "1", "100%@") == "1 to 100%@" && sizeText(1_572_864) == "1.5\u{a0}GB")
    appLang = "fr"
    check("French: sizes", sizeText(1_572_864) == "1,5\u{a0}Go" && sizeText(2048) == "2\u{a0}Mo" && sizeText(1012) == "1\u{a0}Mo" && sizeText(999) == "999\u{a0}Ko")
}

security(); protection(); actions(); apps(); npx(); firefox(); settings(); software(); disk(); diskCheck(); startup(); liveServices(); access(); intel(); texts(CommandLine.arguments[1])
print("\nResult: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
