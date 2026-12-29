# core-eraser

**A cleanup and maintenance app for macOS, written in Swift.**
A lightweight, readable alternative to OnyX and Pearcleaner.

[Version française](README.fr.md)

> Status: **0.6.0** (beta). Tested on macOS 27.3.1 (Apple silicon). Turn on Simulation first.

## What it does

| Menu | Content |
|---|---|
| Home | Space that can be freed, first things to do, Mac status |
| Cleanup | Browsers (caches, history, cookies), app and system caches, logs, `.DS_Store`, disk snapshots, developer tools, terminal history |
| Maintenance | Disk check, "Open With" menu, Spotlight index, DNS cache |
| Applications | Uninstall, leftovers of deleted apps, updates, Intel part |
| Startup and extensions | Services, plug-ins, `.pkg` receipts |
| Permissions | Which apps can read the disk, see the screen or control the Mac; missing apps and terminals first. Clear an access, all those of an app, or a whole category |
| Hidden settings | Finder, Dock and screenshot options, with a return to the original values |
| Network | Diagnostics, DNS test, speed test |

Settings (Cmd+,): language, Trash monitoring, alert when a program is added at startup, protected items.

## Safety first

- **Details**: every row shows the exact paths or the exact command, and each path can be unchecked.
- **Nothing without your choice**: a confirmation lists everything before any action.
- **Trash, not delete**: files go to the Trash. Only caches, logs, `.DS_Store` files and disk snapshots are deleted directly.
- **Simulation**: shows what would happen and changes nothing.
- **Protected items**: a protected file or folder is never reported nor deleted.
- **Administrator rights on request**: through the macOS password or Touch ID prompt. See [SECURITY.md](SECURITY.md).
- **Leftover detection** is based on what is really installed (identifiers, extensions, shared groups declared in app signatures), not on fixed lists.

## Install

Requires macOS 13 or later. [Homebrew](https://brew.sh) is optional.

- Download `core-eraser-app.zip` from the [Releases](https://github.com/benjaminbusselet/core-eraser/releases) page, unzip it and move the app to `/Applications`.
- The app is not notarized by Apple: on first launch, macOS blocks it. Allow it in System Settings > Privacy & Security > "Open Anyway".
- Give it **Full Disk Access** (the app shows a banner with a button when it is missing).
- Or build it yourself (requires Xcode): `./sign-setup.sh` once, then `./build-app.sh --install`, which puts it in `/Applications`. With the local certificate, Full Disk Access survives rebuilds.

## Known limitations

- System extensions (VPN, network filters) stay registered after their app is deleted, even through the Finder: macOS refuses to remove them, even with administrator rights, while System Integrity Protection is on. They stay inactive. Their app can remove them (ProtonVPN: Clear Application Data), then a restart. Otherwise turn SIP off in Recovery, click Remove in core-eraser, restart, then turn SIP back on. core-eraser warns before uninstalling such an app.
- Actions with administrator rights are tested in simulation only: the password prompt cannot run in automatic tests.
- Permissions: macOS lets no app read who can use the camera, the microphone, photos or folders. These categories can be cleared, not listed. Local network and location are changed in System Settings only.
- Safari: only the caches are cleaned. Clear its history and cookies from Safari.
- Updates: versions are compared for Homebrew and Sparkle apps only; a beta version may be reported as outdated.
- Intel part: removing it replaces the app's signature with a local one. Automatic updates and permissions may be affected.

## Tests

```sh
tests/run-tests.sh
```

Every test runs in a temporary home folder with fake apps and files: your Mac is never touched. The same tests run on GitHub (macOS runner) on every push.

## Security

See [SECURITY.md](SECURITY.md) to report a vulnerability.

## License

[MIT](LICENSE). Mac and macOS are trademarks of Apple Inc., registered in the U.S. and other countries and regions. This project is not affiliated with Apple, Pearcleaner or OnyX.
