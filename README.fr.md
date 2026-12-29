# core-eraser

**Une app de nettoyage et d'entretien pour macOS, écrite en Swift.**
Une alternative légère et lisible à OnyX et Pearcleaner.

[English version](README.md)

> État : **0.6.0** (bêta). Testé sur macOS 27.3.1 (puce Apple). Commence par activer Simulation.

## Ce qu'elle fait

| Menu | Contenu |
|---|---|
| Accueil | Place à libérer, premières choses à faire, état du Mac |
| Nettoyage | Navigateurs (caches, historique, cookies), caches des apps et du système, journaux, `.DS_Store`, instantanés du disque, outils de développement, historique du terminal |
| Maintenance | Vérification du disque, menu « Ouvrir avec », index Spotlight, cache DNS |
| Applications | Désinstaller, restes d'apps supprimées, mises à jour, partie Intel |
| Démarrage et extensions | Services, plug-ins, traces `.pkg` |
| Autorisations | Apps qui peuvent lire le disque, voir l'écran ou contrôler le Mac ; apps introuvables et terminaux en premier. Effacer un accès, tous ceux d'une app, ou une catégorie entière |
| Réglages cachés | Options du Finder, du Dock et des captures d'écran, avec retour aux valeurs d'origine |
| Réseau | Diagnostic, test DNS, test de débit |

Réglages (Cmd+,) : langue, surveillance de la Corbeille, alerte quand un programme s'ajoute au démarrage, éléments protégés.

## La sécurité d'abord

- **Détails** : chaque ligne montre les chemins exacts ou la commande exacte, et chaque chemin peut être décoché.
- **Rien sans ton choix** : une confirmation liste tout avant d'agir.
- **Corbeille plutôt que suppression** : les fichiers vont à la Corbeille. Seuls les caches, journaux, fichiers `.DS_Store` et instantanés du disque sont effacés directement.
- **Simulation** : montre ce qui se passerait, sans rien modifier.
- **Éléments protégés** : un fichier ou dossier protégé n'est jamais signalé ni supprimé.
- **Droits administrateur à la demande** : par la fenêtre macOS de mot de passe ou Touch ID. Voir [SECURITY.md](SECURITY.md).
- **La détection des restes** s'appuie sur ce qui est vraiment installé (identifiants, extensions, groupes partagés déclarés dans la signature des apps), pas sur des listes fixes.

## Installation

Demande macOS 13 ou plus récent. [Homebrew](https://brew.sh) est facultatif.

- Télécharge `core-eraser-app.zip` sur la page [Releases](https://github.com/benjaminbusselet/core-eraser/releases) et décompresse-le, puis déplace l'app dans `/Applications`.
- L'app n'est pas notarisée par Apple : au premier lancement, macOS la bloque. Autorise-la dans Réglages Système > Confidentialité et sécurité > « Ouvrir quand même ».
- Donne-lui l'**accès complet au disque** (l'app affiche un bandeau avec un bouton s'il manque).
- Ou construis-la toi-même (Xcode requis) : `./sign-setup.sh` une fois, puis `./build-app.sh --install`, qui la place dans `/Applications`. Avec le certificat local, l'accès complet au disque survit aux recompilations.

## Limites connues

- Les extensions système (VPN, filtres réseau) restent enregistrées après suppression de leur app, même par le Finder : macOS refuse de les retirer, même avec les droits administrateur, tant que la protection de l'intégrité du système (SIP) est active. Elles restent inactives. Leur app peut les retirer (ProtonVPN : « Effacer les données de l'application »), puis un redémarrage. Sinon : désactiver SIP en mode récupération, cliquer Retirer dans core-eraser, redémarrer, puis réactiver SIP. core-eraser prévient avant de désinstaller une telle app.
- Les actions avec droits administrateur ne sont testées qu'en simulation : la fenêtre de mot de passe ne peut pas tourner dans les tests automatiques.
- Autorisations : macOS ne laisse aucune app lire qui utilise la caméra, le micro, les photos ou les dossiers. Ces catégories se vident, sans être listées. Réseau local et localisation se règlent seulement dans Réglages Système.
- Safari : seuls les caches sont nettoyés. Efface son historique et ses cookies depuis Safari.
- Mises à jour : seules les versions des apps Homebrew et Sparkle sont comparées ; une version bêta peut être signalée à tort comme en retard.
- Partie Intel : la retirer remplace la signature de l'app par une signature locale. Mises à jour automatiques et autorisations peuvent en souffrir.

## Tests

```sh
tests/run-tests.sh
```

Chaque test tourne dans un dossier perso temporaire, avec de fausses apps et de faux fichiers : ton Mac n'est jamais touché. Les mêmes tests tournent sur GitHub (machine macOS) à chaque envoi.

## Sécurité

Voir [SECURITY.md](SECURITY.md) pour signaler une faille.

## Licence

[MIT](LICENSE). Mac et macOS sont des marques d'Apple Inc., déposées aux États-Unis et dans d'autres pays et régions. Ce projet n'est affilié ni à Apple, ni à Pearcleaner, ni à OnyX.
