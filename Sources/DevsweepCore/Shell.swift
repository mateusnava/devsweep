import Foundation

public struct ShellResult: Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String
    public var ok: Bool { status == 0 }
}

public struct ShellError: LocalizedError {
    public let command: String
    public let result: ShellResult

    public var errorDescription: String? {
        let last = lastLine(result.stderr)
        return last.isEmpty ? "\(command) exited with status \(result.status)" : last
    }
}

public struct DevsweepError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Runs external tools directly (never through a shell string), with a usable PATH.
public enum Shell {
    /// PATH for child processes: the user's shell PATH plus common tool folders.
    public static let path: String = resolvePath()

    public static func which(_ cmd: String) -> String? {
        for dir in path.split(separator: ":") {
            let full = "\(dir)/\(cmd)"
            if FileManager.default.isExecutableFile(atPath: full) { return full }
        }
        return nil
    }

    public static func has(_ cmd: String) -> Bool { which(cmd) != nil }

    /// Runs a command and returns its output, whatever the exit status.
    public static func run(_ cmd: String, _ args: [String]) async -> ShellResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: runSync(cmd, args))
            }
        }
    }

    /// Runs a command and throws when it exits with a non-zero status.
    @discardableResult
    public static func check(_ cmd: String, _ args: [String]) async throws -> String {
        let r = await run(cmd, args)
        guard r.ok else { throw ShellError(command: ([cmd] + args).joined(separator: " "), result: r) }
        return r.stdout
    }

    public static func runSync(_ cmd: String, _ args: [String]) -> ShellResult {
        guard let exe = cmd.hasPrefix("/") ? cmd : which(cmd) else {
            return ShellResult(status: 127, stdout: "", stderr: "\(cmd): command not found")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch {
            return ShellResult(status: 126, stdout: "", stderr: error.localizedDescription)
        }
        // Read both pipes at once so a full stderr buffer cannot block the process
        let errBox = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        return ShellResult(
            status: p.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errBox.data, as: UTF8.self)
        )
    }

    static func resolvePath() -> String {
        let home = NSHomeDirectory()
        var dirs = loginShellPath()?.split(separator: ":").map(String.init) ?? []
        dirs += ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "\(home)/.orbstack/bin",
                 "\(home)/Library/pnpm", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
    }

    // Apps opened from Finder get a minimal PATH, so ask the user's shell for theirs
    private static func loginShellPath() -> String? {
        let marker = "__DEVSWEEP_PATH__"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        p.arguments = ["-ilc", "printf '\(marker)%s' \"$PATH\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return nil }
        if done.wait(timeout: .now() + 3) == .timedOut {
            p.terminate()
            return nil
        }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let range = text.range(of: marker, options: .backwards) else { return nil }
        return String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}

public func lastLine(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").last ?? ""
}

/// Shortens a path under the home folder to `~/...`.
public func tilde(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}

/// Maps items with at most `limit` running at a time, keeping the order.
public func mapConcurrently<T: Sendable, R: Sendable>(
    _ items: [T], limit: Int, _ transform: @escaping @Sendable (T) async -> R
) async -> [R] {
    await withTaskGroup(of: (Int, R).self) { group in
        var results = [R?](repeating: nil, count: items.count)
        var next = 0
        func add() {
            let i = next
            group.addTask { (i, await transform(items[i])) }
            next += 1
        }
        while next < min(limit, items.count) { add() }
        for await (i, r) in group {
            results[i] = r
            if next < items.count { add() }
        }
        return results.map { $0! }
    }
}
