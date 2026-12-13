# Devsweep

A macOS menu bar app that frees up disk space on a developer's Mac. Devsweep
finds package manager caches, build products, unused `node_modules`, old git
worktrees and Docker leftovers, shows how much each one takes, and removes only
what you pick.

- **Lives in the menu bar.** It shows your free disk space next to the clock.
  Click it to see what can be cleaned.
- **Safe by default.** Opening the menu only measures. Nothing is deleted until
  you press **Clean selected**.
- **Every task has a risk level.** Caches are marked *Safe*. Anything that is not
  just a cache is marked *Caution* or *Can lose data*, is never selected by
  default, and asks for confirmation before it runs.
- **Native and dependency-free.** Swift and SwiftUI, no Node.js or other runtime.

> [!WARNING]
> Devsweep deletes files. Read what each task does before you run it, and keep
> backups of anything you cannot afford to lose. This software is provided
> "as is", without warranty of any kind (see [LICENSE](LICENSE)).

## Requirements

- macOS 13 Ventura or newer
- Xcode 15 or newer (or its command line tools) to build it

Optional: each task skips itself when its tool is not installed.

- [Homebrew](https://brew.sh), [pnpm](https://pnpm.io), Xcode
- Docker, or [OrbStack](https://orbstack.dev) (Devsweep can start and stop it for you)

## Install

```sh
git clone https://github.com/mateusnava/devsweep.git
cd devsweep
./scripts/build-app.sh --install   # builds Devsweep.app and copies it to /Applications
open /Applications/Devsweep.app
```

Without `--install`, the app is built in `build/Devsweep.app`.

To update, pull the latest code and run `./scripts/build-app.sh --install`
again. It quits the running app and replaces it.

The app is signed ad hoc, which is enough to run it on the Mac that built it.
To share a build with others, sign it with a Developer ID and notarize it.

To uninstall, quit Devsweep from its menu and delete `/Applications/Devsweep.app`.

## Usage

Click the drive icon in the menu bar. Devsweep measures every task and shows:

- your free disk space,
- each task with its risk level and size,
- a checkbox per task, and the total you will free,
- **Choose N items** for *Unused project dependencies* and *Git worktrees*, to
  pick single folders,
- the progress and logs of each task while it runs.

If the menu bar is full, macOS hides the icon behind the notch. Open
Devsweep again (from Applications or Spotlight) to show the same view in a
window.

Results are kept for 10 minutes. Use **Scan again** in the gear menu to measure
right away.

### Settings

Open the gear menu, then **Settings…**:

| Setting | Default | What it does |
| --- | --- | --- |
| Projects folder | `~/Projects` | Folder searched for unused dependencies and git worktrees |
| Unused after | 60 days | Days without changes before a project counts as unused |
| Show free space in the menu bar | On | Shows the free space next to the icon |
| Open at login | Off | Starts Devsweep when you log in |

### Full Disk Access

macOS protects the Trash. To measure and empty it, allow Devsweep in
**System Settings → Privacy & Security → Full Disk Access** (the **Allow
access** button opens that page), then reopen Devsweep.

## What it cleans

| Task | Risk | Default | What it removes |
| --- | --- | --- | --- |
| Yarn cache | Safe | On | `~/Library/Caches/Yarn` and `~/.yarn/berry/cache` |
| npm cache | Safe | On | `~/.npm/_cacache` |
| pnpm store | Safe | On | Packages no project references, in the current store (`pnpm store prune`) |
| Xcode DerivedData | Safe | On | `~/Library/Developer/Xcode/DerivedData` |
| Unavailable iOS simulators | Safe | On | Simulators left by old Xcode versions (`xcrun simctl delete unavailable`) |
| Homebrew downloads | Safe | On | Old downloads and versions (`brew cleanup -s`) |
| App caches | Safe | On | VS Code updater leftovers, Spotify and Google caches |
| Trash | Safe | On | `~/.Trash` (needs Full Disk Access) |
| Docker build cache and stopped containers | Safe | On | `docker container prune` and `docker builder prune -a` |
| Old pnpm stores | Caution | Off | Store versions of older pnpm releases (`~/Library/pnpm/store/vN`) that no project in the projects folder uses |
| Unused project dependencies | Caution | Off | `node_modules` and `Pods` of projects you have not touched for a while |
| Git worktrees | Caution | Off | Extra worktrees with no uncommitted work |
| Unused Docker images | Caution | Off | `docker image prune -a` |
| Unused Docker volumes | Can lose data | Off | `docker volume prune -a` |

Caches are emptied, not removed, so tools recreate what they need on the next
install or build.

### How "unused project dependencies" is decided

Devsweep looks for `node_modules` and `Pods` folders up to 5 levels deep in the
projects folder. A project counts as unused when, in the last *Unused after*
days:

- its `package.json`, `Podfile` and lock files were not changed, and
- no source file (`.js`, `.jsx`, `.mjs`, `.ts`, `.tsx`, `.swift`) up to 2 levels
  deep was changed.

Run `npm install`, `pnpm install`, `pod install` (or similar) to get them back.

### pnpm

On APFS, pnpm clones store files into `node_modules` instead of hardlinking
them, so the number of links does not show whether a file is still used.
Devsweep leaves the current store to `pnpm store prune`, which is why its size
is unknown until it runs. An old store version is offered only when no
`node_modules/.modules.yaml` in the projects folder points to it.

### How "git worktrees" is decided

Devsweep checks every git repository in the projects folder and removes an
extra worktree only when all of these are true:

- it is not locked and its folder still exists,
- `git status` shows no changed or untracked files,
- it has no ignored `.env` files (they often hold local secrets git cannot
  restore),
- its commit is on a local or remote branch.

Worktrees are removed with `git worktree remove` (never `--force`), and stale
worktree entries are pruned afterwards. Branches and commits are kept.

### Docker

The Docker tasks need a running Docker engine. If it is stopped and OrbStack is
installed, Devsweep offers **Start & measure**, and starts OrbStack on its own
when a Docker task runs. Devsweep stops OrbStack again when the cleanup is done,
10 minutes after a measure with no cleanup, or when you quit, but only if
Devsweep started it.

## How it works

```text
Package.swift                Swift package: the app, its core library and tests
Sources/DevsweepCore/        the cleanup logic, with no UI
  Tasks.swift                the task list: each task has scan and run
  Stale.swift                finds unused node_modules and Pods
  Worktrees.swift            finds removable git worktrees
  Pnpm.swift                 finds pnpm stores and the projects that use them
  Docker.swift               Docker and OrbStack
  Shell.swift, Files.swift   running tools, disk space, folder helpers
Sources/Devsweep/            the menu bar app (SwiftUI)
  DevsweepApp.swift          app entry point and menu bar item
  AppModel.swift             scan and cleanup state
  Views.swift                the menu window and settings
Tests/DevsweepCoreTests/     tests for the core library
Resources/Info.plist         app bundle settings (no Dock icon)
Resources/AppIcon.icns       the app icon
scripts/build-app.sh         builds Devsweep.app (--install copies it to /Applications)
scripts/make-icon.swift      draws the app icon
```

The amount freed is measured from the change in free disk space, so it may
differ a little from the estimate.

Apps opened from Finder get a minimal `PATH`, so Devsweep reads the `PATH` of
your login shell once at start and adds the Homebrew and OrbStack folders to it.

### Development

```sh
swift build        # build
swift test         # run the tests
swift run          # run the app from the terminal (no app bundle needed)
open Package.swift # open in Xcode
```

*Open at login* only works from the app bundle, not from `swift run`.

To change the icon, edit `scripts/make-icon.swift` and rebuild
`Resources/AppIcon.icns`:

```sh
swift scripts/make-icon.swift /tmp/icon.png
mkdir -p /tmp/AppIcon.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s /tmp/icon.png --out /tmp/AppIcon.iconset/icon_${s}x${s}.png
  sips -z $((s*2)) $((s*2)) /tmp/icon.png --out /tmp/AppIcon.iconset/icon_${s}x${s}@2x.png
done
iconutil -c icns /tmp/AppIcon.iconset -o Resources/AppIcon.icns
```

### Adding a task

Add a `CleanupTask` to `Catalog.tasks` in `Sources/DevsweepCore/Tasks.swift`:

```swift
CleanupTask(
    id: "my-cache",                 // unique
    name: "My tool cache",          // shown in the app
    description: "What it is and how it comes back.",
    risk: .safe,                    // .safe | .caution | .danger
    defaultOn: true,                // selected by default
    scan: { _ in ScanResult(size: bytes) },   // measure only, never delete
    run: { ctx in await ctx.log("…") }        // delete here, log progress
)
```

For a plain folder whose contents can be removed, use the helper:
`dirTask(id, name, description, [paths])`.

## Contributing

Issues and pull requests are welcome. Please:

- keep it dependency-free,
- keep new tasks conservative: if a task can delete something that cannot be
  downloaded or rebuilt, mark it `.caution` or `.danger` and set
  `defaultOn: false`,
- open the menu (which only measures) before running a new task for real.

## License

[MIT](LICENSE)
