# Security policy

## Reporting a vulnerability

Please **do not open a public issue** for a security problem.
Use GitHub's private reporting instead: **Security** tab > **Report a vulnerability**.
You will get an answer as soon as possible; a fix is released before details are made public.

## Supported versions

Only the latest release receives security fixes.

## Design principles

core-eraser deletes files, so it is built to fail safe:

- It runs with your normal user rights. Actions needing administrator rights run only after confirmation, through the macOS authentication prompt (`osascript … with administrator privileges`). Only a fixed list of commands is accepted (`Engine.adminAllowed`), with checked arguments: `/../` is refused, moves go only from `/Library` or `/Applications` to your Trash, deletions are limited to system caches and archived logs, and every argument is quoted so that a crafted file name cannot run code.
- Files are moved to the **Trash** rather than deleted, except caches, logs, `.DS_Store` files and disk snapshots. Moving to the Trash is refused outside your home folder and `/Applications`, and for any item on the exclusion list.
- Permissions are cleared with Apple's `tccutil`, one app at a time; only the categories macOS keeps unreadable can be cleared for all apps. Core-Eraser never grants an access. For a deleted app, an empty app with the same identifier is created in `~/Applications`, then removed.
- Commands run without a shell, except the quoted administrator batch.
- Data read from the internet (Sparkle update feeds) is fetched over HTTPS only, and version strings are filtered to safe characters.
- No code is downloaded or run, except by Homebrew when you ask for an update or a reinstall.

## Scope

In scope: anything that could make core-eraser delete, move or expose something the user did not choose, or run unintended code.
