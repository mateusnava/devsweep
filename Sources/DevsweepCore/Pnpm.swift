import Foundation

/// Finds pnpm store versions and which projects still use them.
///
/// Link counts cannot tell if a store file is used: on APFS pnpm clones files
/// into node_modules instead of hardlinking them, so every file has one link.
public enum Pnpm {
    public static let storeRoot = (NSHomeDirectory() as NSString).appendingPathComponent("Library/pnpm/store")

    /// Store version folders, such as `.../store/v10`.
    public static func stores(in root: String = storeRoot) -> [String] {
        FS.entries(root)
            .filter { $0.isDir && $0.name.range(of: #"^v\d+$"#, options: .regularExpression) != nil }
            .map(\.path)
            .sorted()
    }

    /// The store the installed pnpm uses, or nil when pnpm is not installed.
    public static func currentStore() async -> String? {
        guard Shell.has("pnpm") else { return nil }
        let path = (await Shell.run("pnpm", ["store", "path"])).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : standard(path)
    }

    /// Store path -> projects whose node_modules were installed from it.
    public static func storesInUse(in projectsDir: String) -> [String: [String]] {
        var used: [String: [String]] = [:]
        func walk(_ dir: String, _ depth: Int) {
            if depth > 5 { return }
            for e in FS.entries(dir) where e.isDir {
                if e.name == "node_modules" {
                    if let store = storeDir(of: e.path) { used[store, default: []].append(dir) }
                } else if !e.name.hasPrefix(".") && e.name != "Pods" {
                    walk(e.path, depth + 1)
                }
            }
        }
        walk(projectsDir, 1)
        return used
    }

    /// Reads `storeDir` from `node_modules/.modules.yaml` (written as YAML or JSON).
    static func storeDir(of nodeModules: String) -> String? {
        let file = (nodeModules as NSString).appendingPathComponent(".modules.yaml")
        guard let text = try? String(contentsOfFile: file, encoding: .utf8),
              let range = text.range(of: #"(?m)^\s*"?storeDir"?\s*:\s*"?([^"\n,]+)"?"#, options: .regularExpression)
        else { return nil }
        let line = String(text[range])
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \"\t"))
        return value.isEmpty ? nil : standard(value)
    }

    /// Old store versions that no project in the projects folder uses.
    public static func unusedOldStores(all: [String], current: String?, inUse: [String: [String]]) -> [String] {
        all.map(standard).filter { $0 != current && inUse[$0] == nil }
    }

    static func standard(_ path: String) -> String {
        ((path as NSString).expandingTildeInPath as NSString).standardizingPath
    }
}
