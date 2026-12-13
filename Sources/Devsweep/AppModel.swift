import AppKit
import DevsweepCore
import ServiceManagement
import SwiftUI

struct Banner: Equatable {
    let isError: Bool
    let text: String
}

enum Format {
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

/// Holds the tasks, their scan results and the cleanup state for the menu bar window.
@MainActor
final class AppModel: ObservableObject {
    // Shared by the menu bar window and the window shown on reopen
    static let shared = AppModel()

    enum Status { case scanning, ready, queued, running, done }

    struct Row {
        var status: Status = .scanning
        var result: ScanResult?
        var checked = false
        var picked: Set<String> = []
        var expanded = false
        var log: [String] = []
        var failed = false
        var freed: Int64?
    }

    @Published private(set) var tasks: [CleanupTask] = []
    @Published private(set) var rows: [String: Row] = [:]
    @Published private(set) var disk: DiskInfo?
    @Published private(set) var running = false
    @Published var banner: Banner?
    @Published var pendingConfirm: [CleanupTask] = []
    @Published var showSettings = false
    @Published var loginError: String?

    @Published var projectsDir: String {
        didSet { defaults.set(projectsDir, forKey: Keys.projectsDir); settingsChanged = true }
    }
    @Published var staleDays: Int {
        didSet { defaults.set(staleDays, forKey: Keys.staleDays); settingsChanged = true }
    }
    @Published var showFreeInMenuBar: Bool {
        didSet { defaults.set(showFreeInMenuBar, forKey: Keys.showFree) }
    }

    private enum Keys {
        static let projectsDir = "projectsDir"
        static let staleDays = "staleDays"
        static let showFree = "showFreeInMenuBar"
    }

    private let defaults = UserDefaults.standard
    private var settingsChanged = false
    private var lastScan: Date?
    private var timer: Timer?
    private var orbStopTask: Task<Void, Never>?

    init() {
        projectsDir = defaults.string(forKey: Keys.projectsDir) ?? NSHomeDirectory() + "/Projects"
        let days = defaults.integer(forKey: Keys.staleDays)
        staleDays = days > 0 ? days : 60
        showFreeInMenuBar = defaults.object(forKey: Keys.showFree) as? Bool ?? true
        tasks = Catalog.tasks(settings)
        refreshDisk()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDisk() }
        }
    }

    var settings: TaskSettings { TaskSettings(projectsDir: projectsDir, staleDays: staleDays) }

    var menuTitle: String { disk.map { Format.size($0.free) } ?? "" }

    func row(_ task: CleanupTask) -> Row { rows[task.id] ?? Row() }

    func refreshDisk() { disk = Disk.info() }

    // MARK: Selection

    func canCheck(_ task: CleanupTask) -> Bool {
        let r = row(task)
        guard !running, r.status == .ready || r.status == .done, let result = r.result else { return false }
        return result.canClean || result.unavailable
    }

    /// Bytes the task frees with the current selection, or nil when it cannot measure.
    func selectedSize(_ task: CleanupTask) -> Int64? {
        let r = row(task)
        guard let result = r.result else { return nil }
        if let items = result.items, !items.isEmpty {
            return items.filter { r.picked.contains($0.path) }.reduce(0) { $0 + $1.size }
        }
        return result.size
    }

    var selectedTasks: [CleanupTask] { tasks.filter { row($0).checked } }
    var selectedTotal: Int64 { selectedTasks.reduce(0) { $0 + (selectedSize($1) ?? 0) } }

    func setChecked(_ task: CleanupTask, _ on: Bool) {
        rows[task.id, default: Row()].checked = on
        if on, let items = row(task).result?.items, row(task).picked.isEmpty {
            rows[task.id]?.picked = Set(items.map(\.path))
        }
    }

    func setPicked(_ task: CleanupTask, _ path: String, _ on: Bool) {
        if on { rows[task.id]?.picked.insert(path) } else { rows[task.id]?.picked.remove(path) }
        rows[task.id]?.checked = !(rows[task.id]?.picked.isEmpty ?? true)
    }

    func toggleExpanded(_ task: CleanupTask) { rows[task.id]?.expanded.toggle() }

    // MARK: Scanning

    /// Scans on the first open, and again when the last scan is old.
    func scanAllIfStale() {
        guard !running else { return }
        if let last = lastScan, Date().timeIntervalSince(last) < 600 { return }
        scanAll()
    }

    func scanAll() {
        guard !running else { return }
        lastScan = Date()
        banner = nil
        let all = tasks
        Task {
            _ = await mapConcurrently(all, limit: 3) { task in await self.scan(task) }
        }
    }

    func scan(_ task: CleanupTask, start: Bool = false) async {
        rows[task.id, default: Row()].status = .scanning
        let result: ScanResult
        do { result = try await task.scan(start) } catch {
            result = ScanResult(size: nil, note: error.localizedDescription)
        }
        var r = rows[task.id] ?? Row()
        r.status = .ready
        r.result = result
        r.picked = Set(result.items?.map(\.path) ?? [])
        r.checked = task.defaultOn && result.canClean
        rows[task.id] = r
    }

    /// Starts OrbStack to measure the Docker tasks, and stops it later if nothing runs.
    func startAndMeasure() {
        let docker = tasks.filter(\.needsDocker)
        for t in docker { rows[t.id]?.status = .scanning }
        Task {
            if let first = docker.first { await scan(first, start: true) }
            for t in docker.dropFirst() { await scan(t) }
            scheduleOrbStop()
        }
    }

    private func scheduleOrbStop() {
        orbStopTask?.cancel()
        orbStopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10 * 60 * 1_000_000_000)
            guard !Task.isCancelled, let self, !self.running else { return }
            await Docker.shared.cleanup()
        }
    }

    // MARK: Cleaning

    func requestClean() {
        let risky = selectedTasks.filter { $0.risk != .safe }
        if risky.isEmpty { Task { await clean() } } else { pendingConfirm = risky }
    }

    func confirmClean() {
        pendingConfirm = []
        Task { await clean() }
    }

    func clean() async {
        let selected = selectedTasks
        guard !selected.isEmpty, !running else { return }
        orbStopTask?.cancel()
        running = true
        banner = nil
        let freeBefore = Disk.free()
        for t in selected {
            rows[t.id]?.status = .queued
            rows[t.id]?.log = []
            rows[t.id]?.failed = false
            rows[t.id]?.freed = nil
        }

        var failed = 0
        for t in selected {
            rows[t.id]?.status = .running
            let items: Set<String>? = row(t).result?.items?.isEmpty == false ? row(t).picked : nil
            let id = t.id
            let log: Log = { [weak self] line in
                guard !line.isEmpty else { return }
                await self?.appendLog(id, line)
            }
            let before = Disk.free()
            do {
                try await t.run(RunContext(log: log, items: items))
                rows[t.id]?.status = .done
                rows[t.id]?.freed = max(0, Disk.free() - before)
                rows[t.id]?.checked = false
            } catch {
                failed += 1
                rows[t.id]?.status = .ready
                rows[t.id]?.failed = true
                appendLog(t.id, "Failed: \(error.localizedDescription)")
            }
        }
        await Docker.shared.cleanup()
        refreshDisk()
        running = false

        let freed = Format.size(Disk.free() - freeBefore)
        banner = failed > 0
            ? Banner(isError: true, text: "Freed \(freed). \(failed) task\(failed > 1 ? "s" : "") failed, see the logs below.")
            : Banner(isError: false, text: "Freed \(freed)")
        for t in selected where row(t).status == .done { await scan(t) }
    }

    private func appendLog(_ id: String, _ line: String) {
        rows[id]?.log.append(line)
    }

    // MARK: Settings

    func closeSettings() {
        showSettings = false
        guard settingsChanged else { return }
        settingsChanged = false
        tasks = Catalog.tasks(settings)
        for t in tasks where t.usesProjectsFolder { Task { await scan(t) } }
    }

    func chooseProjectsDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: projectsDir)
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { projectsDir = url.path }
    }

    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Could not change this: \(error.localizedDescription)"
        }
        objectWillChange.send()
    }

    func openFullDiskAccess() {
        let url = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }

    func quit() { NSApp.terminate(nil) }
}
