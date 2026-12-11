import DevsweepCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if model.showSettings { SettingsView() } else { MainView() }
        }
        .frame(width: 420)
        .onAppear {
            model.refreshDisk()
            model.scanAllIfStale()
        }
    }
}

struct MainView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DiskHeader().padding(14)
            if let banner = model.banner {
                BannerView(banner: banner).padding([.horizontal, .bottom], 14)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.tasks) { task in
                        TaskRowView(task: task).padding(.horizontal, 14).padding(.vertical, 10)
                        Divider().padding(.leading, 14)
                    }
                }
            }
            .frame(height: 480)
            if !model.pendingConfirm.isEmpty {
                Divider()
                ConfirmView().padding(14)
            }
            Divider()
            Footer().padding(14)
        }
    }
}

struct DiskHeader: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Devsweep").font(.headline)
                Spacer()
                if let disk = model.disk {
                    Text("\(Format.size(disk.free)) free of \(Format.size(disk.total))")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let disk = model.disk {
                let low = Double(disk.free) / Double(max(disk.total, 1)) < 0.05
                ProgressView(value: Double(disk.used), total: Double(max(disk.total, 1)))
                    .tint(low ? .red : .accentColor)
            }
        }
    }
}

struct BannerView: View {
    let banner: Banner

    var body: some View {
        let color: Color = banner.isError ? .red : .green
        Label(banner.text, systemImage: banner.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
            .font(.callout.weight(.medium))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.12)))
    }
}

struct RiskBadge: View {
    let risk: Risk

    var body: some View {
        let color: Color = switch risk {
        case .safe: .green
        case .caution: .orange
        case .danger: .red
        }
        Text(risk.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
    }
}

struct TaskRowView: View {
    @EnvironmentObject private var model: AppModel
    let task: CleanupTask

    var body: some View {
        let row = model.row(task)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Toggle("", isOn: Binding(get: { row.checked }, set: { model.setChecked(task, $0) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(!model.canCheck(task))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(task.name).fontWeight(.medium)
                        RiskBadge(risk: task.risk)
                    }
                    Text(task.description)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    details(row)
                }
                Spacer(minLength: 8)
                trailing(row)
            }
            if let items = row.result?.items, row.expanded, !items.isEmpty {
                ItemList(task: task, items: items, picked: row.picked)
            }
            if !row.log.isEmpty {
                Text(row.log.suffix(4).joined(separator: "\n"))
                    .font(.caption2.monospaced())
                    .foregroundStyle(row.failed ? .red : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.08)))
                    .padding(.leading, 26)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private func details(_ row: AppModel.Row) -> some View {
        if let result = row.result, row.status == .ready || row.status == .done {
            if let freed = row.freed {
                Text("Freed \(Format.size(freed))").font(.caption.weight(.medium)).foregroundStyle(.green)
            }
            if let note = result.note, result.size != nil || result.unavailable || result.needsFullDiskAccess {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            if let items = result.items, !items.isEmpty {
                Button("\(row.expanded ? "Hide" : "Choose") \(items.count) items") { model.toggleExpanded(task) }
                    .buttonStyle(.link).font(.caption)
            }
        }
    }

    @ViewBuilder
    private func trailing(_ row: AppModel.Row) -> some View {
        switch row.status {
        case .scanning, .running:
            ProgressView().controlSize(.small)
        case .queued:
            Text("Queued").font(.caption).foregroundStyle(.secondary)
        case .ready, .done:
            if let result = row.result {
                if result.needsFullDiskAccess {
                    Button("Allow access") { model.openFullDiskAccess() }.controlSize(.small)
                } else if result.unavailable {
                    Button("Start & measure") { model.startAndMeasure() }.controlSize(.small).disabled(model.running)
                } else if let size = model.selectedSize(task), size > 0 || row.checked {
                    Text(Format.size(size)).monospacedDigit()
                } else if model.selectedSize(task) == 0 {
                    Text("Nothing to clean").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(result.note ?? "—").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ItemList: View {
    @EnvironmentObject private var model: AppModel
    let task: CleanupTask
    let items: [ScanItem]
    let picked: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(items) { item in
                Toggle(isOn: Binding(get: { picked.contains(item.path) },
                                     set: { model.setPicked(task, item.path, $0) })) {
                    HStack {
                        Text(tilde(item.path)).lineLimit(1).truncationMode(.head).help(item.path)
                        Spacer()
                        Text(Format.size(item.size)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
                .toggleStyle(.checkbox)
                .disabled(model.running)
            }
        }
        .padding(.leading, 26)
    }
}

struct ConfirmView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("These tasks remove data that is not just cache:", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            ForEach(model.pendingConfirm) { Text("• \($0.name)").font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { model.pendingConfirm = [] }
                Button("Clean anyway", role: .destructive) { model.confirmClean() }
            }
        }
    }
}

struct Footer: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack {
            Menu {
                Button("Scan again") { model.scanAll() }.disabled(model.running)
                Button("Settings…") { model.showSettings = true }
                Divider()
                Button("Quit Devsweep") { model.quit() }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            let count = model.selectedTasks.count
            Text(count == 0 ? "Nothing selected"
                 : "\(Format.size(model.selectedTotal)) in \(count) task\(count > 1 ? "s" : "")")
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button(model.running ? "Cleaning…" : "Clean selected") { model.requestClean() }
                .buttonStyle(.borderedProminent)
                .disabled(model.running || model.selectedTasks.isEmpty || !model.pendingConfirm.isEmpty)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    private let dayOptions = [14, 30, 60, 90, 180, 365]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Button { model.closeSettings() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless)
                Text("Settings").font(.headline)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Projects folder").font(.callout.weight(.medium))
                HStack {
                    Text(tilde(model.projectsDir)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose…") { model.chooseProjectsDir() }
                }
                Text("Searched for unused dependencies and git worktrees.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Picker("Unused after", selection: $model.staleDays) {
                    ForEach(Array(Set(dayOptions + [model.staleDays])).sorted(), id: \.self) {
                        Text("\($0) days").tag($0)
                    }
                }
                Text("A project counts as unused when its manifests and source files have not changed in this time.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle("Show free space in the menu bar", isOn: $model.showFreeInMenuBar)
            Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            if let error = model.loginError {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Done") { model.closeSettings() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }
}
