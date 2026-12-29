// Ce que l'app affiche et exécute : des éléments, faits de cibles précises.
import Foundation

enum Risk: Int, Comparable {
    case safe, check, danger
    static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
}

/// Action exacte sur une cible. L'app n'en connaît pas d'autres ; Engine.perform vérifie chacune avant d'agir.
enum Op: Hashable {
    case trash(String)              // vers la Corbeille
    case erase(String)              // effacement direct (caches, journaux, .DS_Store)
    case eraseContents(String)      // vide un dossier « Caches » de conteneur, sans le supprimer
    case adminErase(String)         // effacement direct avec droits administrateur
    case npx(String)                // dossier d'un outil npx
    case firefoxHistory(String)     // visites effacées, favoris gardés
    case zshHistory(String)         // Corbeille, puis fichier vide
    case thin(String)               // retire la partie Intel d'une app
    case service(String, String)    // fichier, nom du service
    case systemExtension(String)
    case setting(String, Bool)      // réglage caché, activé ou non
    case access(String, String)     // autorisation de macOS : service, app (vide : toutes les apps)
    case command([String])
    case admin([String])
}

struct Target: Identifiable, Hashable {
    let op: Op
    var kb = 0
    var id: Op { op }

    /// Fichier ou dossier concerné, s'il y en a un.
    var path: String? {
        switch op {
        case .trash(let p), .erase(let p), .eraseContents(let p), .adminErase(let p), .npx(let p), .firefoxHistory(let p),
             .zshHistory(let p), .thin(let p), .service(let p, _), .systemExtension(let p): return p
        case .setting, .access, .command, .admin: return nil
        }
    }

    /// Texte exact montré dans « Détails ».
    var label: String {
        switch op {
        case .command(let args), .admin(let args):
            return ([(args[0] as NSString).lastPathComponent] + args.dropFirst()).joined(separator: " ")
        case .setting(let id, _): return id
        case .access(let service, let client): return (["tccutil", "reset", service] + (client.isEmpty ? [] : [client])).joined(separator: " ")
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
    var on = false                  // coché au départ
    var fate = ""                   // ce que devient l'élément
    var blocked = ""                // raison qui empêche de le cocher
    var info: [String] = []         // précisions, par exemple ce qu'une commande effacera
    var exclusive: String?          // élément à décocher quand celui-ci est coché
    var kb: Int { targets.reduce(0) { $0 + $1.kb } }
    /// Cibles cochées par la case de la catégorie : ni les lignes bloquées, ni celles où il faut choisir l'une ou l'autre.
    var groupTargets: [Target] { blocked.isEmpty && exclusive == nil ? targets : [] }
}

struct Outcome: Identifiable {
    let id = UUID()
    let target: Target
    let ok: Bool
    var message = ""
}

/// Chemin raccourci pour l'affichage.
func tilde(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

/// Taille lisible : Mo et Go en français, MB et GB en anglais.
func sizeText(_ kb: Int) -> String {
    let french = appLang == "fr"
    let units = french ? ["Ko", "Mo", "Go", "To"] : ["KB", "MB", "GB", "TB"]
    var value = Double(kb), index = 0
    // Trois chiffres au plus : 1012 Ko s'écrit 1 Mo
    while value >= 999.5 && index < units.count - 1 { value /= 1024; index += 1 }
    let digits = index < 2 || value >= 100 ? 0 : 1
    let number = String(format: "%.\(digits)f", value)
    return (french ? number.replacingOccurrences(of: ".", with: ",") : number) + "\u{a0}" + units[index]
}
