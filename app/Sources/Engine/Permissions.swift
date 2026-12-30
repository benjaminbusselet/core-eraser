// Access recorded by macOS for deleted apps: System Settings no longer shows it.
import AppKit
import SQLite3

extension Engine {
    /// Apps in the access list; empty if it cannot be read (no Full Disk Access).
    func accessClients() -> [String] {
        var db: OpaquePointer?, row: OpaquePointer?
        defer { sqlite3_finalize(row); sqlite3_close(db) }
        guard sqlite3_open_v2(accessBase, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT DISTINCT client FROM access ORDER BY client", -1, &row, nil) == SQLITE_OK else { return [] }
        var found: [String] = []
        while sqlite3_step(row) == SQLITE_ROW { if let client = sqlite3_column_text(row, 0) { found.append(String(cString: client)) } }
        return found
    }

    static func locate(_ id: String) -> String? {
        guard let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path, exists(path), !path.contains("/.Trash/") else { return nil }
        return path
    }

    /// Reason for the refusal, or nil: only a missing app, given by its identifier.
    func refusal(clearing client: String) -> String? {
        if client == appID { return t("Protected item") }
        guard client.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil, !client.hasPrefix("com.apple."),
              locate(client) == nil else { return t("Command refused") }
        return nil
    }

    /// Deletes every access of a missing app, then reads the list again. Returns the problem, or nil.
    func clearAccess(of client: String) -> String? {
        var result = ShellResult(status: 1, out: "", err: "")
        // tccutil refuses a missing app: an empty app with the same identifier takes its place for a moment
        withEmptyApp(client) {
            for turn in 0..<6 where !result.ok {
                if turn > 0 { usleep(500_000) }
                result = accessTool(["/usr/bin/tccutil", "reset", "All", client])
            }
        }
        guard result.ok else { return result.problem.isEmpty ? t("Failed") : result.problem }
        // macOS writes the list with a slight delay
        for _ in 0..<10 where accessClients().contains(client) { usleep(200_000) }
        return accessClients().contains(client) ? t("macOS keeps this access.") : nil
    }

    private func withEmptyApp(_ client: String, _ work: () -> Void) {
        let parent = "\(home)/Applications", isNew = !exists(parent)
        let folder = "\(parent)/\(appID)-\(UUID().uuidString)", app = "\(folder)/vide.app"
        defer {
            _ = accessTool([Engine.lsregister, "-u", app])
            try? FileManager.default.removeItem(atPath: folder)
            if isNew { rmdir(parent) }      // only removes an empty folder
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
}
