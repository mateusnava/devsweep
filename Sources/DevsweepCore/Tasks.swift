import Foundation

public enum Risk: String, Sendable {
    case safe, caution, danger

    public var label: String {
        switch self {
        case .safe: "Safe"
        case .caution: "Caution"
        case .danger: "Can lose data"
        }
    }
}

public struct ScanItem: Identifiable, Hashable, Sendable {
    public let path: String
    public let size: Int64
    public var id: String { path }
}

public struct ScanResult: Sendable {
    // Bytes, or nil when the task cannot measure (see note)
    public var size: Int64?
    public var note: String?
    // Single folders the user can pick, for tasks that remove whole projects
    public var items: [ScanItem]?
    // The tool is stopped but can be started to measure and clean
    public var unavailable: Bool
    public var needsFullDiskAccess: Bool
    public var canClean: Bool

    public init(size: Int64?, note: String? = nil, items: [ScanItem]? = nil, unavailable: Bool = false,
                needsFullDiskAccess: Bool = false, canClean: Bool? = nil) {
        self.size = size
        self.note = note
        self.items = items
        self.unavailable = unavailable
        self.needsFullDiskAccess = needsFullDiskAccess
        self.canClean = canClean ?? ((size ?? 0) > 0)
    }
}

public struct RunContext: Sendable {
    public let log: Log
    // Paths the user picked, for tasks with items; nil means all of them
    public let items: Set<String>?

    public init(log: @escaping Log, items: Set<String>?) {
        self.log = log
        self.items = items
    }
}

/// One cleanup task. `scan` only measures; deleting happens only in `run`.
public struct CleanupTask: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let risk: Risk
    public let defaultOn: Bool
    public var needsDocker = false
    public var usesProjectsFolder = false
    public let scan: @Sendable (_ start: Bool) async throws -> ScanResult
    public let run: @Sendable (RunContext) async throws -> Void
}

public struct TaskSettings: Sendable, Equatable {
    public var projectsDir: String
    public var staleDays: Int

    public init(projectsDir: String, staleDays: Int) {
        self.projectsDir = projectsDir
        self.staleDays = staleDays
    }
}

public enum Catalog {
    static let home = NSHomeDirectory()
    static func P(_ path: String) -> String { (home as NSString).appendingPathComponent(path) }

    public static func tasks(_ settings: TaskSettings) -> [CleanupTask] {
        [
            dirTask("yarn", "Yarn cache", "Downloaded packages. Re-downloaded on the next install.",
                    [P("Library/Caches/Yarn"), P(".yarn/berry/cache")]),
            dirTask("npm", "npm cache", "Downloaded packages. Re-downloaded on the next install.",
                    [P(".npm/_cacache")]),
            pnpm,
            oldPnpmStores(settings),
            dirTask("xcode", "Xcode DerivedData", "Build products. Rebuilt on the next build.",
                    [P("Library/Developer/Xcode/DerivedData")]),
            simulators,
            brew,
            dirTask("apps", "App caches", "VS Code updater leftovers, Spotify and Google caches.",
                    [P("Library/Caches/com.microsoft.VSCode.ShipIt"), P("Library/Caches/com.spotify.client"),
                     P("Library/Caches/Google")]),
            dirTask("trash", "Trash", "Files in your Trash. They cannot be restored after this.",
                    [P(".Trash")], fullDiskAccess: true),
            stale(settings),
            worktrees(settings),
            dockerTask("docker-cache", "Docker build cache and stopped containers",
                       "Build cache and stopped containers. Starts OrbStack if needed.",
                       risk: .safe, defaultOn: true, types: ["Build Cache", "Containers"],
                       commands: [["container", "prune", "-f"], ["builder", "prune", "-af"]]),
            dockerTask("docker-images", "Unused Docker images",
                       "Images no container uses. They are pulled again when needed.",
                       risk: .caution, defaultOn: false, types: ["Images"],
                       commands: [["image", "prune", "-af"]]),
            dockerTask("docker-volumes", "Unused Docker volumes",
                       "Volumes no container uses. They can hold database data that cannot be recovered.",
                       risk: .danger, defaultOn: false, types: ["Local Volumes"],
                       commands: [["volume", "prune", "-af"]]),
        ]
    }

    static func dirTask(_ id: String, _ name: String, _ description: String, _ dirs: [String],
                        fullDiskAccess: Bool = false) -> CleanupTask {
        CleanupTask(
            id: id, name: name, description: description, risk: .safe, defaultOn: true,
            scan: { _ in
                if fullDiskAccess && !FS.canRead(dirs) {
                    return ScanResult(size: nil, note: "Needs Full Disk Access. Reopen Devsweep after you allow it.",
                                      needsFullDiskAccess: true)
                }
                return ScanResult(size: await FS.du(dirs))
            },
            run: { ctx in
                for dir in dirs { await FS.emptyDir(dir, log: ctx.log) }
            }
        )
    }

    // MARK: pnpm

    static let pnpm = CleanupTask(
        id: "pnpm", name: "pnpm store",
        description: "Runs pnpm store prune to remove packages no project references.",
        risk: .safe, defaultOn: true,
        scan: { _ in
            guard let current = await Pnpm.currentStore(), FS.exists(current) else {
                return ScanResult(size: 0)
            }
            // pnpm cannot report the size in advance, and link counts do not show it on APFS
            return ScanResult(size: nil, note: "Size unknown until pnpm runs", canClean: true)
        },
        run: { ctx in
            guard await Pnpm.currentStore() != nil else { return }
            await ctx.log(lastLine(try await Shell.check("pnpm", ["store", "prune"])))
        }
    )

    static func oldPnpmStores(_ s: TaskSettings) -> CleanupTask {
        @Sendable func find() async -> [String] {
            Pnpm.unusedOldStores(all: Pnpm.stores(), current: await Pnpm.currentStore(),
                                 inUse: Pnpm.storesInUse(in: s.projectsDir))
        }
        var task = CleanupTask(
            id: "pnpm-old", name: "Old pnpm stores",
            description: "Store versions from older pnpm releases that no project in your projects folder uses. "
                + "Projects elsewhere download their packages again.",
            risk: .caution, defaultOn: false,
            scan: { _ in
                let items = await measure(await find())
                return ScanResult(size: items.reduce(0) { $0 + $1.size }, items: items)
            },
            run: { ctx in
                // Check again: never trust paths from an older scan
                let valid = Set(await find())
                for path in (ctx.items ?? valid).filter(valid.contains).sorted() {
                    do {
                        try FileManager.default.removeItem(atPath: path)
                        await ctx.log("removed \(tilde(path))")
                    } catch {
                        await ctx.log("skipped \(tilde(path)): \(error.localizedDescription)")
                    }
                }
            }
        )
        task.usesProjectsFolder = true
        return task
    }

    // MARK: Xcode and Homebrew

    // /usr/bin/xcrun asks to install the command line tools when they are missing
    static func hasXcodeTools() async -> Bool {
        (await Shell.run("/usr/bin/xcode-select", ["-p"])).ok
    }

    static let simulators = CleanupTask(
        id: "simulators", name: "Unavailable iOS simulators",
        description: "Simulators left behind by old Xcode versions.",
        risk: .safe, defaultOn: true,
        scan: { _ in
            guard await hasXcodeTools() else { return ScanResult(size: 0) }
            let out = (await Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "unavailable"])).stdout
            let count = out.split(separator: "\n")
                .filter { $0.range(of: #"\([0-9A-F-]{36}\)"#, options: .regularExpression) != nil }.count
            return ScanResult(size: nil, note: count > 0 ? "\(count) unavailable devices" : "Nothing to clean",
                              canClean: count > 0)
        },
        run: { _ in
            try await Shell.check("/usr/bin/xcrun", ["simctl", "delete", "unavailable"])
        }
    )

    static let brew = CleanupTask(
        id: "brew", name: "Homebrew downloads",
        description: "Old formula downloads and outdated versions.",
        risk: .safe, defaultOn: true,
        scan: { _ in
            guard Shell.has("brew") else { return ScanResult(size: 0) }
            let cache = try await Shell.check("brew", ["--cache"]).trimmingCharacters(in: .whitespacesAndNewlines)
            return ScanResult(size: await FS.du([cache]))
        },
        run: { ctx in
            guard Shell.has("brew") else { return }
            await ctx.log(lastLine(try await Shell.check("brew", ["cleanup", "-s"])))
        }
    )

    // MARK: Projects

    static func measure(_ paths: [String]) async -> [ScanItem] {
        let items = await mapConcurrently(paths, limit: 4) { ScanItem(path: $0, size: await FS.du([$0])) }
        return items.sorted { $0.size > $1.size }
    }

    static func stale(_ s: TaskSettings) -> CleanupTask {
        var task = CleanupTask(
            id: "stale", name: "Unused project dependencies",
            description: "node_modules and Pods of projects untouched for \(s.staleDays)+ days. Reinstall restores them.",
            risk: .caution, defaultOn: false,
            scan: { _ in
                let items = await measure(Stale.find(in: s.projectsDir, days: s.staleDays))
                return ScanResult(size: items.reduce(0) { $0 + $1.size }, items: items)
            },
            run: { ctx in
                // Check again: never trust paths from an older scan
                let valid = Set(Stale.find(in: s.projectsDir, days: s.staleDays))
                let targets = (ctx.items ?? valid).filter(valid.contains).sorted()
                for path in targets {
                    do {
                        try FileManager.default.removeItem(atPath: path)
                        await ctx.log("removed \(tilde(path))")
                    } catch {
                        await ctx.log("skipped \(tilde(path)): \(error.localizedDescription)")
                    }
                }
            }
        )
        task.usesProjectsFolder = true
        return task
    }

    static func worktrees(_ s: TaskSettings) -> CleanupTask {
        var task = CleanupTask(
            id: "worktrees", name: "Git worktrees",
            description: "Extra worktrees with no uncommitted changes. Their branches and commits are kept.",
            risk: .caution, defaultOn: false,
            scan: { _ in
                let found = await Worktrees.find(in: s.projectsDir)
                let items = await measure(found.removable.map(\.path))
                let notes = [found.kept > 0 ? "\(found.kept) with changes kept" : nil,
                             found.prunable > 0 ? "\(found.prunable) stale entries" : nil].compactMap { $0 }
                return ScanResult(size: items.reduce(0) { $0 + $1.size }, note: notes.isEmpty ? nil : notes.joined(separator: ", "),
                                  items: items, canClean: !items.isEmpty || found.prunable > 0)
            },
            run: { ctx in
                // Check again: never trust paths from an older scan
                let found = await Worktrees.find(in: s.projectsDir)
                for wt in found.removable where ctx.items?.contains(wt.path) ?? true {
                    let r = await Shell.run("git", ["-C", wt.repo, "worktree", "remove", wt.path])
                    await ctx.log(r.ok ? "removed \(tilde(wt.path))" : "skipped \(tilde(wt.path)): \(lastLine(r.stderr))")
                }
                for repo in found.repos { _ = await Shell.run("git", ["-C", repo, "worktree", "prune"]) }
            }
        )
        task.usesProjectsFolder = true
        return task
    }

    // MARK: Docker

    static func dockerTask(_ id: String, _ name: String, _ description: String, risk: Risk, defaultOn: Bool,
                           types: [String], commands: [[String]]) -> CleanupTask {
        var task = CleanupTask(
            id: id, name: name, description: description, risk: risk, defaultOn: defaultOn,
            scan: { start in
                guard Shell.has("docker") else { return ScanResult(size: nil, note: "Docker is not installed") }
                guard let map = try await Docker.shared.reclaimable(start: start) else {
                    return Shell.has("orbctl")
                        ? ScanResult(size: nil, note: "OrbStack is stopped", unavailable: true)
                        : ScanResult(size: nil, note: "Docker is not running")
                }
                return ScanResult(size: types.reduce(0) { $0 + (map[$1] ?? 0) })
            },
            run: { ctx in
                guard await Docker.shared.up(log: ctx.log) else { throw DevsweepError("Docker is not available") }
                for args in commands {
                    await ctx.log("docker \(args.joined(separator: " "))")
                    await ctx.log(lastLine(try await Shell.check("docker", args)))
                }
            }
        )
        task.needsDocker = true
        return task
    }
}
