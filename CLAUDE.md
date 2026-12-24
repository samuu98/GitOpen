# GitOpen

Fast, cross-platform open-source **desktop git client** built with Flutter.
Wraps the system `git` CLI for every operation (no libgit2). Targets **Windows**
and **Linux**. Canonical repo: `github.com/samuu98/GitOpen`; the
`zN3utr4l/GitOpen` fork is a personal backup.

## Quick Start

```powershell
# Windows (PowerShell)
flutter pub get
.\run.ps1            # debug run on Windows desktop  (= flutter run -d windows)
.\run.ps1 test      # flutter test
.\run.ps1 analyze   # flutter analyze
.\run.ps1 clean     # flutter clean + pub get
```

```bash
# Linux
flutter pub get
flutter run -d linux
```

A working `git` on `PATH` is required at runtime. Dart SDK `^3.11.5`
(Flutter stable). After pulling schema changes, regenerate drift code:
`dart run build_runner build --delete-conflicting-outputs`.

## Architecture

Clean layering — **`domain` / `application` / `infrastructure` / `ui`**:

- **`lib/domain/`** — pure value types (commits, diffs, refs, status, files). No I/O.
- **`lib/application/`** — use cases, Riverpod providers, ports (interfaces).
  Pure: `dart:io` does **not** appear here except the composition root
  `lib/application/providers.dart`.
- **`lib/infrastructure/`** — adapters that touch the outside world: the `git`
  CLI runners/parsers, drift database, GitHub REST, file watchers. `dart:io`
  lives here.
- **`lib/ui/`** — Flutter widgets (shell, sidebar, toolbar, commit graph, diff,
  dialogs, settings). Riverpod `ConsumerWidget`s.

State is managed with **Riverpod 3**, persistence with **drift** (SQLite),
the chromeless window with **bitsdojo_window**. All git work goes through the
user's `git` CLI via `GitActionsService`/`GitActionsController`.

See `.claude/memory/project-map.md` for the module map and
`.claude/memory/gotchas.md` for landmines before editing.

## Conventions

- **Lint:** `very_good_analysis`. `flutter analyze` fails on any issue, `info`
  included, and covers `test/` too, so run bare `flutter analyze` (whole
  project, not per-file) before pushing.
- **Format:** `dart format`, on the files you touched only. This repo predates
  the Dart 3.12 tall-style formatter, so `dart format lib test` rewrites ~180
  files; a whole-tree format belongs in a dedicated chore PR. (This is why
  there is no format-on-save hook.)
- **Generated files** (`*.g.dart`, `*.freezed.dart`) are analyzer-excluded; never
  hand-edit them — change the source and re-run `build_runner`.
- **Tests:** `flutter test` (unit + widget). Widgets that watch
  `appSettingsProvider` must override it in tests or the real drift DB is built.
- **UI:** for Flutter UI work (screens, widgets, animations, state-connected
  widgets) invoke the `flutter-ui` skill (Claude Code only). The rules in this
  file win where they differ; keep the app's existing navigation (no
  `go_router` here).

## Build & packaging

- Windows installer: `flutter build windows --release` + Inno Setup
  (`installer/windows/gitopen.iss`); msix config lives in `pubspec.yaml`.
- Linux `.deb`: `bash scripts/build-deb.sh`.
- CD (`cd-release.yml`) runs when a merge to `main` touches the app paths, or by
  manual dispatch: it tags `v<version>` and builds the release artifacts. PR CI
  runs `version-check`, `analyze`, 3 test shards (split by file) and a `report`
  job, aggregated into the required `build-and-test (ubuntu-latest)` check
  together with the Windows installer and Linux `.deb` builds. The release inputs are listed only
  in `cd-release.yml`; the version guard reads them from there.

## Git workflow

- `main` is **PR-gated** (strict required checks + enforce_admins). The required
  check is `build-and-test (ubuntu-latest)`. When `lib/` changes, `version-check`
  expects a new unreleased `x.y.z` in `pubspec.yaml`; CD releases `v<version>` on
  merge.
- Commits use the **zN3utr4l** identity (configured via git `includeIf`). Verify
  before pushing.
- **Remotes:** `origin` =
  **samuu98/GitOpen** — the repo you work on (you're a collaborator with push);
  local `main` tracks `origin/main`. `fork` = **zN3utr4l/GitOpen** — personal
  backup. Open PRs **same-repo**: push the branch to `origin`, then
  `gh pr create --repo samuu98/GitOpen --base main --head <branch>`. Don't open
  cross-fork PRs from `zN3utr4l:<branch>`: a forked PR gets a read-only
  `GITHUB_TOKEN`, so CI skips the "Add coverage comment to PR" step and the PR
  gets no coverage comment. `samuu98` pushes
  occasionally, so `git fetch origin` and branch off a fresh `origin/main` (don't
  `git pull` blindly — check the tracking branch first).

---

`AGENTS.md` is a byte-for-byte copy of this file (some tools read `AGENTS.md`).
The versioned `.githooks/pre-commit` hook auto-regenerates `AGENTS.md` from the
**staged** `CLAUDE.md` at commit time (requires `git config core.hooksPath
.githooks`, set once per clone) — so just edit `CLAUDE.md` and `git add` it; no
manual `cp` needed.
