// Runs the commands of macOS and Homebrew, never through a shell.
import Foundation

struct ShellResult {
    let status: Int32
    let out: String
    let err: String
    var ok: Bool { status == 0 }
    var lines: [String] { out.split(separator: "\n").map(String.init) }
    /// Last useful lines to show on failure.
    var problem: String {
        let text = (err.isEmpty ? out : err).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.split(separator: "\n").suffix(4).joined(separator: "\n")
    }
}

enum Shell {
    /// An app does not get the PATH of the terminal: without these folders, Homebrew and npm would not be found.
    static let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    static func find(_ tool: String) -> String? {
        if tool.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: tool) ? tool : nil }
        return folders.map { "\($0)/\(tool)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @discardableResult
    static func run(_ args: [String]) -> ShellResult {
        guard let name = args.first, let tool = find(name) else {
            return ShellResult(status: 127, out: "", err: t("Commande introuvable : %@", args.first ?? ""))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = Array(args.dropFirst())
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = folders.joined(separator: ":")
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["PYTHONDONTWRITEBYTECODE"] = "1"   // otherwise pip3 creates Python's cache again at every scan
        env["LC_ALL"] = "en_US.UTF-8"   // output read by the app: always in English
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            return ShellResult(status: 126, out: "", err: error.localizedDescription)
        }
        // Both outputs are read at the same time: a single full one would block the command
        var errData = Data()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { errData = err.fileHandleForReading.readDataToEndOfFile() }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        return ShellResult(status: process.terminationStatus, out: String(decoding: outData, as: UTF8.self),
                           err: String(decoding: errData, as: UTF8.self))
    }
}

/// Sizes on disk, in KB, of several paths (0 if unreadable).
func diskSizes(_ paths: [String]) -> [String: Int] {
    var sizes: [String: Int] = [:]
    let known = paths.filter { !$0.contains("\n") }
    for start in stride(from: 0, to: known.count, by: 200) {
        let part = Array(known[start..<min(start + 200, known.count)])
        for line in Shell.run(["du", "-sk"] + part).lines {
            let cells = line.split(separator: "\t", maxSplits: 1)
            if cells.count == 2 { sizes[String(cells[1])] = Int(cells[0].trimmingCharacters(in: .whitespaces)) }
        }
    }
    return sizes
}

/// True if the path exists, broken links included.
func exists(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0
}

/// Folder reserved for macOS: even an administrator cannot delete it.
func isLocked(_ path: String) -> Bool {
    var info = stat()
    guard lstat(path, &info) == 0 else { return errno == EPERM }
    return info.st_flags & UInt32(SF_RESTRICTED) != 0
}

func isFolder(_ path: String) -> Bool {
    var folder: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
}

/// Full paths of the content of a folder, sorted; empty if missing or unreadable.
func children(_ folder: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted().map { "\(folder)/\($0)" }
}

func plist(_ path: String) -> [String: Any] {
    guard let data = FileManager.default.contents(atPath: path) else { return [:] }
    return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
}

func bundleID(_ bundle: String) -> String { plist("\(bundle)/Contents/Info.plist")["CFBundleIdentifier"] as? String ?? "" }

/// Name without folder or extension.
func shortName(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
