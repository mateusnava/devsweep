import Foundation

/// Finds `node_modules` and `Pods` folders of projects nobody has touched for a while.
public enum Stale {
    static let sourceExtensions: Set<String> = ["ts", "tsx", "js", "jsx", "mjs", "swift"]
    static let skipped: Set<String> = ["node_modules", "Pods"]

    public static func find(in root: String, days: Int, now: Date = Date()) -> [String] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        var found: [String] = []
        func walk(_ dir: String, _ depth: Int) {
            if depth > 5 { return }
            for e in FS.entries(dir) where e.isDir {
                if skipped.contains(e.name) {
                    if projectIsStale(dir, cutoff: cutoff) { found.append(e.path) }
                } else if !e.name.hasPrefix(".") {
                    walk(e.path, depth + 1)
                }
            }
        }
        walk(root, 1)
        return found.sorted()
    }

    static func projectIsStale(_ project: String, cutoff: Date) -> Bool {
        for e in FS.entries(project) where e.isFile {
            let manifest = e.name == "package.json" || e.name == "Podfile" || e.name.lowercased().contains("lock")
            if manifest, let m = e.mtime, m > cutoff { return false }
        }
        return !hasRecentSource(project, depth: 2, cutoff: cutoff)
    }

    static func hasRecentSource(_ dir: String, depth: Int, cutoff: Date) -> Bool {
        for e in FS.entries(dir) {
            if e.isFile, sourceExtensions.contains((e.name as NSString).pathExtension) {
                if let m = e.mtime, m > cutoff { return true }
            } else if e.isDir, depth > 0, !e.name.hasPrefix("."), !skipped.contains(e.name) {
                if hasRecentSource(e.path, depth: depth - 1, cutoff: cutoff) { return true }
            }
        }
        return false
    }
}
