# GitOpen

[![CI](https://github.com/samuu98/GitOpen/actions/workflows/ci-gitopen.yml/badge.svg)](https://github.com/samuu98/GitOpen/actions/workflows/ci-gitopen.yml)
[![Latest release](https://img.shields.io/github/v/release/samuu98/GitOpen?sort=semver)](https://github.com/samuu98/GitOpen/releases/latest)
[![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Linux-blue)](https://github.com/samuu98/GitOpen/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

A fast, cross-platform open-source **desktop git client** built with Flutter.
GitOpen runs the system `git` CLI for every operation. It draws the history as a
line map, shows a merge or a rebase before it happens, and can undo it. Targets
**Windows** and **Linux**.

**[Try it on its page](https://zn3utr4l.github.io/GitOpen/)**: drag a branch onto
another and see the merge before it happens.

Maintained at [samuu98/GitOpen](https://github.com/samuu98/GitOpen) by
[s.porta](https://github.com/samuu98) and
[zN3utr4l](https://github.com/zN3utr4l) under the MIT license.

## Install

Grab the latest build from the
[**Releases**](https://github.com/samuu98/GitOpen/releases/latest) page.

**Windows** — download `GitOpen-Setup-<version>.exe` and run it (per-user install,
no admin required).
> The installer is not code-signed yet, so Windows SmartScreen may warn on first
> run — click **More info → Run anyway**. GitOpen can update itself afterwards from
> **Settings → Updates**. From 1.17.0 on, `gh attestation verify <file> --repo
> samuu98/GitOpen` tells whether a file was built by this repository.

**Linux (Debian/Ubuntu)** — download `gitopen_<version>_amd64.deb` and install it:

```bash
sudo apt install ./gitopen_<version>_amd64.deb
```

This pulls in `libgtk-3-0`, `libstdc++6`, `libc6`, and `git`, and adds a `gitopen`
command plus a desktop entry.

A working `git` on `PATH` is required at runtime on both platforms.

## Features

| Area | Capabilities |
| --- | --- |
| **Graph & history** | The history drawn as a line map with a sign for each branch, read a page at a time, commit search, commits that open under their row, co-author avatars, compare refs (ahead/behind and combined diff), GPG signature badges |
| **Merge & rebase** | Drag a branch onto another and see the result in the graph, with the expected conflicts and the Git commands, before you confirm; full interactive rebase (reorder, reword, squash, fixup, drop), cherry-pick, revert, stacked branches |
| **Undo & recovery** | Undo and redo of any local action, restore points kept for 30 days, one list of commits, branches and stashes that nothing leads to any more, the Git commands of every action |
| **Changes & commit** | All the changes on one sheet, taken by file, block or single line; amend, sign-off, signing; add what you have taken to an earlier commit that is not pushed yet |
| **Conflicts** | Resolved inside the graph with both sides next to the result, for every kind of conflict; skip or keep an empty commit when a rebase stops |
| **Files** | Unified and side-by-side diffs, word-level changes, ignore whitespace, image diff, blame, and the history of a file on a slider that follows renames |
| **Branches & remotes** | Create, check out, rename, delete one or many, pin, fetch / pull / push with real progress, force push that lists what it replaces, tags, stashes, worktrees, submodules, Git LFS |
| **GitHub** | Device Flow sign-in, clone, pull requests with review comments on their lines, checks and Actions runs |
| **Experience** | All your repositories on one page, command palette (`Ctrl+P`), everything from the keyboard, light and dark themes, custom shortcuts, refresh when files change outside the app, updates from inside the app |

## Build and run

Prerequisites:
- Flutter SDK (stable channel) — Dart `^3.11.5`
- `git` CLI on `PATH` (Git for Windows on Windows; `apt install git` on Ubuntu)
- **Windows:** Visual Studio 2022 with the "Desktop development with C++" workload
- **Linux:** `sudo apt install clang cmake ninja-build libgtk-3-dev liblzma-dev`

```powershell
# Windows
flutter pub get
flutter run -d windows
```

```bash
# Linux
flutter pub get
flutter run -d linux
```

## Tests

```bash
flutter test       # unit + widget suite
flutter analyze    # static analysis (very_good_analysis)
```

## Packaging

CD builds release artifacts automatically on every tagged release. To build them
locally:

```bash
# Linux .deb (outputs build/gitopen_<version>_amd64.deb)
bash scripts/build-deb.sh

# Windows installer (requires Inno Setup 6)
flutter build windows --release
& "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe" /DAppVersion=<version> installer\windows\gitopen.iss
```

## Architecture

Clean layering — `application` / `domain` / `infrastructure` / `ui` — with all git
work going through the system `git` CLI (no libgit2). State is managed with Riverpod
and persisted with Drift (SQLite); the chromeless window uses `bitsdojo_window`.
`dart:io` is confined to the infrastructure layer and the composition root. See
`docs/superpowers/specs/` for designs and `docs/superpowers/plans/` for the
slice-by-slice implementation plans, and `CHANGELOG.md` for the release history.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT — see [LICENSE](LICENSE).
