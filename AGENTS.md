# AGENTS.md

Guidance for AI coding agents and contributors working on Devsweep, a native
macOS menu bar app (Swift and SwiftUI) that frees disk space on a developer's
Mac.

## Project layout

```text
Sources/DevsweepCore/   cleanup logic, no UI: each task has scan and run
Sources/Devsweep/       the menu bar app (AppModel holds the state, Views the UI)
Tests/DevsweepCoreTests/ tests for the core library
Resources/Info.plist    app bundle settings (LSUIElement: no Dock icon)
Resources/AppIcon.icns  the app icon, drawn by scripts/make-icon.swift
scripts/build-app.sh    builds build/Devsweep.app (--install: /Applications)
```

## Main rules

### Safety first

- Never delete anything during a scan. `scan` only measures. Deleting happens
  only in `run`.
- Opening the menu must stay read-only.
- A task that can remove something that cannot be downloaded or rebuilt must
  have `risk: .caution` or `.danger` and `defaultOn: false`. The app asks for
  confirmation before it runs them.
- Only caches and build products may be `.safe` with `defaultOn: true`.
- Prefer the tool's own cleanup command (`brew cleanup`, `pnpm store prune`,
  `docker ... prune`) over removing its files by hand.
- Empty cache folders (`FS.emptyDir`), do not remove the folder itself.
- Never use `--force` with `git worktree remove`. Keep the existing checks:
  no changes, no ignored `.env` files, commit on a branch.
- In `run`, check the targets again before deleting. Do not trust paths from
  an older scan without validating them against a fresh one.
- Stop only what Devsweep started (for example OrbStack, see `Docker`).

### Code

- No dependencies. Use only Apple frameworks. Minimum macOS 13.
- Keep the cleanup logic in `DevsweepCore`, with no SwiftUI or AppKit, so it
  can be tested.
- Run external tools with `Shell.run` or `Shell.check` (arguments as an array),
  never through a shell string, so paths cannot inject commands.
- Skip a task quietly when its tool is not installed (check with `Shell.has`).
- Sizes are in bytes everywhere (`size`, `freed`, `ScanItem.size`).
- UI state changes happen on the main actor (`AppModel`). Long work runs in
  the task closures, off the main actor.
- Keep code comments short: one or two lines that give the reason.

### Language and text

- Everything is in English: code, comments, UI text and docs.
- Write short, plain sentences. Describe what a task removes and how it comes
  back.

## Adding a task

1. Add a `CleanupTask` to `Catalog.tasks` in `Sources/DevsweepCore/Tasks.swift`.
   For a plain cache folder, use `dirTask(id, name, description, [paths])`.
2. Add a row to the "What it cleans" table in `README.md`.
3. Open the menu (which only measures) to check the size before running it.

## Testing changes

- `swift test` for the core library.
- `swift run` to try the app, including the dark appearance.
- `./scripts/build-app.sh` to check the app bundle builds.

## Docs

Update `README.md` in the same change whenever a task, setting, file,
script or behaviour changes. Keep its "What it cleans" table and its
"How it works" file list in step with the code.

## Commits

- Title: 50 characters or fewer. Body lines: 72 characters or fewer.
