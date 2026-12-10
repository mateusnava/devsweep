# Devsweep

Free up disk space on a developer's Mac. Devsweep finds package manager caches,
build products, unused `node_modules`, old git worktrees and Docker leftovers,
shows how much each one takes, and removes only what you pick.

- **Safe by default.** Running `devsweep` with no arguments only measures. Nothing
  is deleted until you run `devsweep run` or press **Clean selected**.
- **Every task has a risk level.** Caches are marked *Safe*. Anything that is not
  just a cache is marked *Caution* or *Can lose data* and is never selected by
  default.
- **No dependencies.** Plain Node.js, no `npm install` needed.
- **CLI and app window.** Use it in the terminal or in a small local web UI.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/ui-dark.png">
    <img src="docs/ui-light.png" alt="The Devsweep app window: free disk space at the top, then each cleanup task with its risk level and size" width="600">
  </picture>
</p>

> [!WARNING]
> Devsweep deletes files. Read what each task does before you run it, and keep
> backups of anything you cannot afford to lose. This software is provided
> "as is", without warranty of any kind (see [LICENSE](LICENSE)).

## Requirements

- macOS (it reads disk usage from `/System/Volumes/Data` and uses macOS tools)
- Node.js 20 or newer

Optional: each task skips itself when its tool is not installed.

- [Homebrew](https://brew.sh), [pnpm](https://pnpm.io), Xcode command line tools
- Docker, or [OrbStack](https://orbstack.dev) (Devsweep can start and stop it for you)
- Google Chrome, to open the UI as an app window (otherwise your default
  browser is used)

## Install

```sh
git clone https://github.com/mateusnava/devsweep.git
cd devsweep
npm link        # adds the `devsweep` command to your PATH
```

You can also run it without linking: `node devsweep` from the project folder.

To uninstall, run `npm unlink -g devsweep` and delete the folder.

## Usage

```sh
devsweep                  # report: show what can be freed, change nothing
devsweep run              # ask y/n for each task, then clean
devsweep run --yes        # clean the default (safe) tasks without asking
devsweep run --yes --all  # clean every task without asking, risky ones included
devsweep ui               # open the app window
```

Example report:

```text
Yarn cache                                             2.3 GB
npm cache                                              812 MB
pnpm store                                             1.1 GB
Xcode DerivedData                                      9.4 GB
...
Estimated reclaimable: 18.6 GB. Run "devsweep run" to clean.
```

> [!CAUTION]
> `--all` includes **Unused Docker volumes**, which can hold database data that
> cannot be recovered. Prefer the interactive `devsweep run` or the UI when you
> want more than the default tasks.

### App window

`devsweep ui` starts a local server and opens a window where you can:

- see free disk space,
- check or uncheck each task and see the total you will free,
- pick single folders for the *Unused project dependencies* and *Git worktrees*
  tasks,
- follow the progress and logs of each task.

Risky tasks ask for confirmation before they run. Press `Ctrl+C` in the
terminal to quit.

## What it cleans

| Task | Risk | Default | What it removes |
| --- | --- | --- | --- |
| Yarn cache | Safe | On | `~/Library/Caches/Yarn` and `~/.yarn/berry/cache` |
| npm cache | Safe | On | `~/.npm/_cacache` |
| pnpm store | Safe | On | Packages no project uses, in the current and old store versions (`~/Library/pnpm/store`) |
| Xcode DerivedData | Safe | On | `~/Library/Developer/Xcode/DerivedData` |
| Unavailable iOS simulators | Safe | On | Simulators left by old Xcode versions (`xcrun simctl delete unavailable`) |
| Homebrew downloads | Safe | On | Old downloads and versions (`brew cleanup -s`) |
| App caches | Safe | On | VS Code updater leftovers, Spotify and Google caches |
| Trash | Safe | On | `~/.Trash` (your terminal needs Full Disk Access to read it) |
| Docker build cache and stopped containers | Safe | On | `docker container prune` and `docker builder prune -a` |
| Unused project dependencies | Caution | Off | `node_modules` and `Pods` of projects you have not touched for a while |
| Git worktrees | Caution | Off | Extra worktrees with no uncommitted work |
| Unused Docker images | Caution | Off | `docker image prune -a` |
| Unused Docker volumes | Can lose data | Off | `docker volume prune -a` |

Caches are emptied, not removed, so tools recreate what they need on the next
install or build.

### How "unused project dependencies" is decided

Devsweep looks for `node_modules` and `Pods` folders up to 5 levels deep in
`PROJECTS_DIR`. A project counts as unused when, in the last `STALE_DAYS` days:

- its `package.json`, `Podfile` and lock files were not changed, and
- no source file (`.js`, `.jsx`, `.mjs`, `.ts`, `.tsx`, `.swift`) up to 2 levels
  deep was changed.

Run `npm install`, `pnpm install`, `pod install` (or similar) to get them back.

### How "git worktrees" is decided

Devsweep checks every git repository in `PROJECTS_DIR` and removes an extra
worktree only when all of these are true:

- it is not locked and its folder still exists,
- `git status` shows no changed or untracked files,
- it has no ignored `.env` files (they often hold local secrets git cannot
  restore),
- its commit is on a local or remote branch.

Worktrees are removed with `git worktree remove` (never `--force`), and stale
worktree entries are pruned afterwards. Branches and commits are kept.

### Docker

The Docker tasks need a running Docker engine. If it is stopped and OrbStack is
installed, the UI offers **Start & measure**, and `devsweep run` starts OrbStack
on its own. Devsweep stops OrbStack again when it is done, but only if Devsweep
started it.

## Configuration

| Variable | Default | Used by |
| --- | --- | --- |
| `PROJECTS_DIR` | `~/Projects` | Folder scanned for unused dependencies and git worktrees |
| `STALE_DAYS` | `60` | Days without changes before a project counts as unused |

```sh
PROJECTS_DIR=~/code STALE_DAYS=90 devsweep
```

## How it works

```text
devsweep       CLI entry point (report, run, ui)
tasks.mjs      the cleanup tasks: each one has scan() and run()
server.mjs     local HTTP server for the UI
ui/index.html  the app window (plain HTML, CSS and JS)
```

The amount freed is measured from the change in free disk space, so it may
differ a little from the estimate.

The UI server listens on `127.0.0.1` on a random port. It only answers requests
whose `Host` header matches that address, and every API call needs a random
token created at startup. This stops other websites from calling the local API.

### Adding a task

Add an object to the `tasks` array in `tasks.mjs`:

```js
{
  id: 'my-cache',              // unique, used by the API
  name: 'My tool cache',       // shown in the CLI and UI
  description: 'What it is and how it comes back.',
  risk: 'safe',                // 'safe' | 'caution' | 'danger'
  defaultOn: true,             // selected by default and run by --yes
  scan: async () => ({ size }),          // size in KB, or { size: null, note }
  run: async ({ log }) => { /* ... */ }, // call log('text') to show progress
}
```

For a plain folder whose contents can be removed, use the helper:
`dirTask(id, name, description, [paths])`.

## Contributing

Issues and pull requests are welcome. Please:

- keep it dependency-free,
- keep new tasks conservative: if a task can delete something that cannot be
  downloaded or rebuilt, mark it `caution` or `danger` and set `defaultOn: false`,
- test with `devsweep` (report only) before running a new task for real.

## License

[MIT](LICENSE)
