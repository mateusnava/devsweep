# AGENTS.md

Guidance for AI coding agents and contributors working on Devsweep, a macOS CLI
and local web UI that frees disk space on a developer's Mac.

## Project layout

```text
devsweep       CLI entry point (report, run, ui)
tasks.mjs      the cleanup tasks: each one has scan() and run()
server.mjs     local HTTP server for the UI
ui/index.html  the app window (plain HTML, CSS and JS)
```

## Main rules

### Safety first

- Never delete anything during a scan. `scan()` only measures. Deleting happens
  only in `run()`.
- `devsweep` with no arguments must stay read-only.
- A task that can remove something that cannot be downloaded or rebuilt must
  have `risk: 'caution'` or `risk: 'danger'` and `defaultOn: false`.
- Only caches and build products may be `risk: 'safe'` with `defaultOn: true`.
- Prefer the tool's own cleanup command (`brew cleanup`, `pnpm store prune`,
  `docker ... prune`) over removing its files by hand.
- Empty cache folders (`rmContents`), do not remove the folder itself.
- Never use `--force` with `git worktree remove`. Keep the existing checks:
  no changes, no ignored `.env` files, commit on a branch.
- In `run()`, check the targets again before deleting. Do not trust paths sent
  by the UI without validating them against a fresh scan.
- Stop only what Devsweep started (for example OrbStack, see `cleanup()`).

### Code

- No dependencies. Use only Node.js built-ins (Node 20+, ES modules).
- Run external tools with `execFile` (the `sh` helper), never through a shell
  string, so paths cannot inject commands.
- Skip a task quietly when its tool is not installed (check with `has()`).
- Sizes are in KB everywhere (`size`, `freed`, `items[].size`).
- Keep code comments short: one or two lines that give the reason.

### UI server

- Listen on `127.0.0.1` only.
- Keep the `Host` header check and the per-start token on every API call.
- Escape every value shown in the UI with `esc()`.

### Language and text

- Everything is in English: code, comments, UI text, CLI output and docs.
- Write short, plain sentences. Describe what a task removes and how it comes
  back.

## Adding a task

1. Add an object to the `tasks` array in `tasks.mjs` with `id`, `name`,
   `description`, `risk`, `defaultOn`, `scan` and `run`. For a plain cache
   folder, use `dirTask(id, name, description, [paths])`.
2. Add a row to the "What it cleans" table in `README.md`.
3. Test with `./devsweep` (report only) before running it for real.

## Testing changes

- `./devsweep` to check the report.
- `./devsweep run` and answer `y` only for the task you changed.
- `./devsweep ui` to check the app window, including the dark theme.

## Docs

Update `README.md` whenever a task, command, flag or environment variable
changes.

## Commits

- Title: 50 characters or fewer. Body lines: 72 characters or fewer.
