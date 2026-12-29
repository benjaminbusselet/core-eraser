// Lancement des commandes de macOS et de Homebrew, sans jamais passer par un interpréteur de commandes.
import Foundation

struct ShellResult {
    let status: Int32
    let out: String
    let err: String
    var ok: Bool { status == 0 }
    var lines: [String] { out.split(separator: "\n").map(String.init) }
    /// Dernières lignes utiles à afficher en cas d'échec.
    var problem: String {
        let text = (err.isEmpty ? out : err).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.split(separator: "\n").suffix(4).joined(separator: "\n")
    }
}

enum Shell {
    /// Une app ne reçoit pas le PATH du terminal : sans ces dossiers, Homebrew et npm seraient introuvables.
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
        env["PYTHONDONTWRITEBYTECODE"] = "1"   // sinon pip3 recrée le cache de Python à chaque analyse
        env["LC_ALL"] = "en_US.UTF-8"   // sorties lues par l'app : toujours en anglais
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            return ShellResult(status: 126, out: "", err: error.localizedDescription)
        }
        // Les deux sorties sont lues en même temps : une seule pleine bloquerait la commande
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

/// Tailles sur le disque, en Ko, de plusieurs chemins (0 si illisible).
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

/// Vrai si le chemin existe, lien cassé compris.
func exists(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0
}

/// Dossier réservé à macOS : même un administrateur ne peut pas l'effacer.
func isLocked(_ path: String) -> Bool {
    var info = stat()
    guard lstat(path, &info) == 0 else { return errno == EPERM }
    return info.st_flags & UInt32(SF_RESTRICTED) != 0
}

func isFolder(_ path: String) -> Bool {
    var folder: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
}

/// Chemins complets du contenu d'un dossier, triés ; vide s'il est absent ou illisible.
func children(_ folder: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted().map { "\(folder)/\($0)" }
}

func plist(_ path: String) -> [String: Any] {
    guard let data = FileManager.default.contents(atPath: path) else { return [:] }
    return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
}

func bundleID(_ bundle: String) -> String { plist("\(bundle)/Contents/Info.plist")["CFBundleIdentifier"] as? String ?? "" }

/// Nom sans dossier ni extension.
func shortName(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
