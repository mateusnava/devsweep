import Foundation

public struct Worktree: Equatable, Sendable {
    public var path = ""
    public var head: String?
    public var branch: String?
    public var locked = false
    public var prunable = false
}

/// Finds extra git worktrees that can be removed without losing work.
public enum Worktrees {
    public struct Found: Sendable {
        public var repos: [String] = []
        public var removable: [(repo: String, path: String)] = []
        public var kept = 0
        public var prunable = 0
    }

    /// Parses `git worktree list --porcelain`.
    public static func parse(_ output: String) -> [Worktree] {
        output.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n\n").compactMap { block in
            var wt = Worktree()
            for line in block.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1)
                let value = parts.count > 1 ? String(parts[1]) : ""
                switch parts.first {
                case "worktree": wt.path = value
                case "HEAD": wt.head = value
                case "branch": wt.branch = value
                case "locked": wt.locked = true
                case "prunable": wt.prunable = true
                default: break
                }
            }
            return wt.path.isEmpty ? nil : wt
        }
    }

    public static func find(in root: String) async -> Found {
        var found = Found()
        found.repos = findRepos(in: root)
        let perRepo = await mapConcurrently(found.repos, limit: 4) { repo -> Found in
            var f = Found()
            let list = parse((await Shell.run("git", ["-C", repo, "worktree", "list", "--porcelain"])).stdout)
            for wt in list.dropFirst() {
                if wt.prunable { f.prunable += 1 }
                else if await isRemovable(repo: repo, wt) { f.removable.append((repo, wt.path)) }
                else { f.kept += 1 }
            }
            return f
        }
        for f in perRepo {
            found.removable += f.removable
            found.kept += f.kept
            found.prunable += f.prunable
        }
        return found
    }

    /// True when the worktree has no uncommitted work and its commit is on a branch.
    public static func isRemovable(repo: String, _ wt: Worktree) async -> Bool {
        if wt.locked || wt.prunable || !FS.exists(wt.path) { return false }
        let status = await Shell.run("git", ["-C", wt.path, "status", "--porcelain", "--ignored"])
        guard status.ok else { return false }
        let lines = status.stdout.split(separator: "\n").map(String.init)
        if lines.contains(where: { !$0.hasPrefix("!!") }) { return false }
        // Ignored .env files hold local secrets that git cannot restore
        if lines.contains(where: { isEnvFile(String($0.dropFirst(3))) }) { return false }
        if wt.branch != nil { return true }
        guard let head = wt.head else { return false }
        let refs = await Shell.run("git", ["-C", repo, "for-each-ref", "--contains", head, "--count=1",
                                           "refs/heads", "refs/remotes"])
        return refs.ok && !refs.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isEnvFile(_ path: String) -> Bool {
        path.range(of: #"(^|/)\.env[^/]*/?$"#, options: .regularExpression) != nil
    }

    static func findRepos(in root: String) -> [String] {
        var repos: [String] = []
        func walk(_ dir: String, _ depth: Int) {
            if depth > 5 { return }
            let entries = FS.entries(dir)
            if entries.contains(where: { $0.name == ".git" && $0.isDir }) { repos.append(dir) }
            for e in entries where e.isDir && !e.name.hasPrefix(".") && !Stale.skipped.contains(e.name) {
                walk(e.path, depth + 1)
            }
        }
        walk(root, 1)
        return repos
    }
}
