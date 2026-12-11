import Foundation

public typealias Log = @Sendable (String) async -> Void

public struct DiskInfo: Sendable, Equatable {
    public let total: Int64
    public let free: Int64
    public var used: Int64 { total - free }
}

public enum Disk {
    public static func info() -> DiskInfo? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        guard let v = try? URL(fileURLWithPath: "/System/Volumes/Data").resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacity else { return nil }
        return DiskInfo(total: Int64(total), free: Int64(free))
    }

    public static func free() -> Int64 { info()?.free ?? 0 }
}

struct Entry {
    let name: String
    let path: String
    let isDir: Bool
    let isFile: Bool
    let mtime: Date?
}

enum FS {
    static var fm: FileManager { .default }

    static func exists(_ path: String) -> Bool { fm.fileExists(atPath: path) }

    /// Lists a folder without following symlinks. Returns nothing when it cannot be read.
    static func entries(_ dir: String) -> [Entry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let urls = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: keys)
        else { return [] }
        return urls.map { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            let link = v?.isSymbolicLink ?? false
            return Entry(
                name: url.lastPathComponent,
                path: (dir as NSString).appendingPathComponent(url.lastPathComponent),
                isDir: (v?.isDirectory ?? false) && !link,
                isFile: (v?.isRegularFile ?? false) && !link,
                mtime: v?.contentModificationDate
            )
        }
    }

    /// True when every existing folder can be listed (false without Full Disk Access).
    static func canRead(_ dirs: [String]) -> Bool {
        dirs.filter(exists).allSatisfy { (try? fm.contentsOfDirectory(atPath: $0)) != nil }
    }

    /// Total size in bytes, as `du` counts it.
    static func du(_ paths: [String]) async -> Int64 {
        var total: Int64 = 0
        for p in paths where exists(p) {
            // du exits non-zero on unreadable files but still prints the total
            let r = await Shell.run("/usr/bin/du", ["-sk", p])
            let kb = r.stdout.split(whereSeparator: { $0 == "\t" || $0 == " " }).first.flatMap { Int64($0) } ?? 0
            total += kb * 1024
        }
        return total
    }

    /// Removes what is inside a folder and keeps the folder itself.
    static func emptyDir(_ dir: String, log: Log?) async {
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
        for name in names {
            do {
                try fm.removeItem(atPath: (dir as NSString).appendingPathComponent(name))
            } catch {
                await log?("skipped \(name): \(error.localizedDescription)")
            }
        }
    }
}
