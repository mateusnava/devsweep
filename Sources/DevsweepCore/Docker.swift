import Foundation
import os

/// Talks to the Docker engine, and starts OrbStack when it is stopped.
public final class Docker: Sendable {
    public static let shared = Docker()

    private let startedOrb = OSAllocatedUnfairLock(initialState: false)

    public func isRunning() async -> Bool {
        guard Shell.has("docker") else { return false }
        return await Shell.run("docker", ["info"]).ok
    }

    public func up(log: Log?) async -> Bool {
        if await isRunning() { return true }
        guard Shell.has("orbctl") else { return false }
        await log?("Starting OrbStack…")
        _ = await Shell.run("orbctl", ["start"])
        startedOrb.withLock { $0 = true }
        for _ in 0..<30 {
            if await isRunning() { return true }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return false
    }

    /// Stops OrbStack only if Devsweep started it.
    public func cleanup() async {
        guard takeStarted() else { return }
        _ = await Shell.run("orbctl", ["stop"])
    }

    /// Same as `cleanup()`, for when the app is quitting and cannot wait on async work.
    public func cleanupNow() {
        guard takeStarted() else { return }
        _ = Shell.runSync("orbctl", ["stop"])
    }

    /// Reclaimable bytes per `docker system df` type, or nil when the engine is not running.
    func reclaimable(start: Bool) async throws -> [String: Int64]? {
        if !(await isRunning()) {
            guard start, await up(log: nil) else { return nil }
        }
        let out = try await Shell.check("docker", ["system", "df", "--format", "{{json .}}"])
        var map: [String: Int64] = [:]
        for line in out.split(separator: "\n") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = json["Type"] as? String else { continue }
            map[type] = Self.parseSize(json["Reclaimable"] as? String ?? "")
        }
        return map
    }

    private func takeStarted() -> Bool {
        startedOrb.withLock { started in
            defer { started = false }
            return started
        }
    }

    /// Parses Docker sizes such as "1.2GB (50%)" into bytes.
    public static func parseSize(_ text: String) -> Int64 {
        let units: [String: Double] = ["B": 1, "kB": 1e3, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12]
        guard let range = text.range(of: #"[\d.]+\s*[kKMGT]?B"#, options: .regularExpression) else { return 0 }
        let match = text[range]
        let number = match.prefix { $0.isNumber || $0 == "." }
        let unit = match.drop { $0.isNumber || $0 == "." || $0 == " " }
        guard let value = Double(number), let factor = units[String(unit)] else { return 0 }
        return Int64((value * factor).rounded())
    }
}
