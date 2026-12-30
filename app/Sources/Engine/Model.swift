// What the app shows and runs: items, made of precise targets.
import Foundation

enum Risk: Int, Comparable {
    case safe, check, danger
    static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
}

/// Exact action on a target. The app knows no others; Engine.perform checks each one before acting.
enum Op: Hashable {
    case trash(String)              // to the Trash
    case erase(String)              // effacement direct (caches, journaux, .DS_Store)
    case eraseContents(String)      // empties the "Caches" folder of a container, without deleting it
    case adminErase(String)         // direct deletion with administrator rights
    case npx(String)                // folder of an npx tool
    case firefoxHistory(String)     // visits deleted, bookmarks kept
    case zshHistory(String)         // Corbeille, puis fichier vide
    case thin(String)               // removes the Intel part of an app
    case service(String, String)    // file, name of the service
    case systemExtension(String)
    case setting(String, Bool)      // hidden setting, enabled or not
    case access(String)             // access recorded for a missing app
    case command([String])
    case admin([String])
}

struct Target: Identifiable, Hashable {
    let op: Op
    var kb = 0
    var id: Op { op }

    /// File or folder concerned, if any.
    var path: String? {
        switch op {
        case .trash(let p), .erase(let p), .eraseContents(let p), .adminErase(let p), .npx(let p), .firefoxHistory(let p),
             .zshHistory(let p), .thin(let p), .service(let p, _), .systemExtension(let p): return p
        case .setting, .access, .command, .admin: return nil
        }
    }

    /// Exact text shown in "Détails".
    var label: String {
        switch op {
        case .command(let args), .admin(let args):
            return ([(args[0] as NSString).lastPathComponent] + args.dropFirst()).joined(separator: " ")
        case .setting(let id, _): return id
        case .access(let client): return "tccutil reset All \(client)"
        case .eraseContents(let p): return tilde(p) + "/*"
        default: return tilde(path ?? "")
        }
    }

    var needsAdmin: Bool {
        switch op {
        case .admin, .adminErase, .systemExtension: return true
        case .trash(let p), .service(let p, _): return p.hasPrefix("/Library/")
        default: return false
        }
    }
}

struct Item: Identifiable {
    let id: String
    let group: String
    let name: String
    let desc: String
    let risk: Risk
    var targets: [Target]
    var on = false                  // checked at first
    var fate = ""                   // what becomes of the item
    var blocked = ""                // reason why it cannot be checked
    var info: [String] = []         // details, for example what a command will delete
    var exclusive: String?          // item to uncheck when this one is checked
    var kb: Int { targets.reduce(0) { $0 + $1.kb } }
    /// Targets checked by the category checkbox: neither blocked lines, nor those where one or the other must be chosen.
    var groupTargets: [Target] { blocked.isEmpty && exclusive == nil ? targets : [] }
}

struct Outcome: Identifiable {
    let id = UUID()
    let target: Target
    let ok: Bool
    var message = ""
}

/// Shortened path, for display.
func tilde(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

/// Readable size: Mo and Go in French, MB and GB in English.
func sizeText(_ kb: Int) -> String {
    let french = appLang == "fr"
    let units = french ? ["Ko", "Mo", "Go", "To"] : ["KB", "MB", "GB", "TB"]
    var value = Double(kb), index = 0
    // Three digits at most: 1012 KB is written 1 MB
    while value >= 999.5 && index < units.count - 1 { value /= 1024; index += 1 }
    let digits = index < 2 || value >= 100 ? 0 : 1
    let number = String(format: "%.\(digits)f", value)
    return (french ? number.replacingOccurrences(of: ".", with: ",") : number) + "\u{a0}" + units[index]
}
