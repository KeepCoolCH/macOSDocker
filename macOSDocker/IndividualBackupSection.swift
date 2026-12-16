import SwiftUI
import AppKit

struct IndividualBackupButton: View {
    @ObservedObject var controller: BackupController
    let target: IndividualBackupTarget
    let action: () -> Void

    var body: some View {
        let plan = controller.preferences.individualPlans?[target.id]
        let active = !controller.preferences.usesSharedPlan && plan?.enabled == true && !(plan?.folder.isEmpty ?? true)
        let title = String(localized: "Backup-Plan …")
        Button(action: action) {
            Label(title, systemImage: "clock.arrow.circlepath")
                .labelStyle(.iconOnly)
                .foregroundStyle(active ? Color.green : Color.primary)
                .frame(width: 22, height: 17)
        }
        .help(active ? String(localized: "Automatisches Backup aktiv") : title)
        .accessibilityLabel(title)
        .accessibilityValue(active ? String(localized: "Automatisches Backup aktiv") : "")
        .disabled(!controller.available)
    }
}

struct IndividualBackupSection: View {
    @EnvironmentObject private var runtime: RuntimeManager
    @ObservedObject var controller: BackupController
    @State private var selectedTarget: IndividualBackupTarget?
    @State private var choosingTargets = false

    private var inventory: [IndividualBackupTarget] {
        runtime.containers.map { IndividualBackupTarget(kind: .container, reference: $0.id, name: $0.name) } +
            runtime.volumes.map { IndividualBackupTarget(kind: .volume, reference: $0.Name, name: $0.Name) }
    }

    var body: some View {
        let current = inventory
        let currentIDs = Set(current.map(\.id))
        let saved = controller.preferences.individualPlans ?? [:]
        let targets = current.filter { saved[$0.id] != nil } + saved.values.map(\.target).filter { !currentIDs.contains($0.id) }
        let candidates = current.filter { saved[$0.id] == nil }

        Group {
            Text(String(localized: "Einzelne Backup-Pläne")).font(.headline)
            Text(String(localized: "Container-Backups enthalten Image und Konfiguration. Sichere eingebundene Volumes separat. Bei Live-Backups können sich Dateien während der Sicherung ändern."))
                .font(.caption).foregroundStyle(.secondary)
            Button(String(localized: "Backup-Einträge hinzufügen …"), systemImage: "plus") {
                choosingTargets = true
            }
            .disabled(candidates.isEmpty)
            if targets.isEmpty {
                Text(String(localized: "Noch keine Backup-Einträge hinzugefügt.")).foregroundStyle(.secondary)
            }
            rows(targets.filter { $0.kind == .container }, title: String(localized: "Containers"), currentIDs: currentIDs)
            rows(targets.filter { $0.kind == .volume }, title: String(localized: "Volumes"), currentIDs: currentIDs)
        }
        .sheet(isPresented: $choosingTargets) {
            IndividualBackupPicker(targets: candidates, controller: controller)
        }
        .sheet(item: $selectedTarget) { target in
            let plan = saved[target.id] ?? IndividualBackupPlan(kind: target.kind, reference: target.reference, name: target.name)
            IndividualBackupEditor(plan: plan, target: target, controller: controller)
        }
    }

    @ViewBuilder private func rows(_ targets: [IndividualBackupTarget], title: String, currentIDs: Set<String>) -> some View {
        if !targets.isEmpty {
            Text(title).font(.headline)
            ForEach(targets.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { target in
                let plan = controller.preferences.individualPlans?[target.id]
                CompactInventoryRow {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(verbatim: target.name)
                            if plan?.enabled == true {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(Color.accentColor)
                                    .help(String(localized: "Automatisches Backup aktiv"))
                                    .accessibilityLabel(Text("Automatisches Backup aktiv"))
                            }
                        }
                        if !currentIDs.contains(target.id) {
                            Text(String(localized: "Derzeit nicht verfügbar")).font(.caption).foregroundStyle(.secondary)
                            if target.kind == .container,
                               let replacement = runtime.containers.first(where: { $0.name == target.name }),
                               controller.preferences.individualPlans?["container:" + replacement.id] == nil {
                                Button(String(localized: "Mit vorhandenem Container verbinden")) {
                                    controller.reconnectIndividualPlan(target, to: replacement)
                                }
                                .disabled(!runtime.canQueryDocker)
                            }
                        }
                        if let plan, !plan.folder.isEmpty {
                            Text(verbatim: plan.folder).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if let plan, plan.enabled {
                            LabeledContent(String(localized: "Nächstes Backup")) {
                                Text(plan.next, format: .dateTime.day().month().year().hour().minute())
                            }
                            .font(.caption)
                        }
                        if let error = controller.individualErrors[target.id] {
                            Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                        }
                    }
                } actions: {
                    ActionButtons {
                        Button(String(localized: "Backup-Plan …")) { selectedTarget = target }
                        Button(String(localized: "Jetzt sichern")) {
                            if let plan, !plan.folder.isEmpty {
                                controller.backupIndividual(target, to: URL(fileURLWithPath: plan.folder, isDirectory: true))
                            } else if let folder = chooseIndividualBackupFolder() {
                                controller.backupIndividual(target, to: folder)
                            }
                        }
                        .disabled(!runtime.canQueryDocker || !currentIDs.contains(target.id))
                        Button(role: .destructive) {
                            controller.removeIndividualPlan(for: target)
                        } label: {
                            Label(String(localized: "Backup-Plan entfernen"), systemImage: "xmark")
                                .labelStyle(.iconOnly)
                                .frame(width: 22, height: 17)
                        }
                        .help(String(localized: "Backup-Plan entfernen"))
                    }
                }
            }
        }
    }
}

private struct IndividualBackupPicker: View {
    @EnvironmentObject private var runtime: RuntimeManager
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []
    let targets: [IndividualBackupTarget]
    @ObservedObject var controller: BackupController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "Backup-Einträge hinzufügen …")).font(.headline)
            List {
                rows(.container, title: String(localized: "Containers"))
                rows(.volume, title: String(localized: "Volumes"))
            }
            HStack {
                Button(String(localized: "Alle abwählen")) { selection.removeAll() }
                    .disabled(selection.isEmpty)
                Button(String(localized: "Alle anwählen")) { selection = Set(targets.map(\.id)) }
                    .disabled(targets.allSatisfy { selection.contains($0.id) })
                Spacer()
                Button(String(localized: "Abbrechen")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(String(localized: "Hinzufügen")) {
                    controller.addIndividualTargets(targets.filter { selection.contains($0.id) })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection.isEmpty || !controller.available)
            }
        }
        .padding()
        .frame(width: 540, height: 400)
    }

    @ViewBuilder private func rows(_ kind: IndividualBackupTarget.Kind, title: String) -> some View {
        let group = targets.filter { $0.kind == kind }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !group.isEmpty {
            Section(title) {
                ForEach(group) { target in
                    let related = relatedTargets(to: target)
                    HStack {
                        Toggle(isOn: Binding(get: { selection.contains(target.id) }, set: { enabled in
                            if enabled { selection.insert(target.id) } else { selection.remove(target.id) }
                        })) {
                            Text(verbatim: target.name)
                        }
                        .toggleStyle(.checkbox)
                        Spacer()
                        if !related.isEmpty {
                            Button(kind == .container ? String(localized: "Volumes") : String(localized: "Container"), systemImage: "plus") {
                                selection.insert(target.id)
                                selection.formUnion(related.map(\.id))
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { dimensions in dimensions[.leading] }
                    .alignmentGuide(.listRowSeparatorTrailing) { dimensions in dimensions[.trailing] }
                }
            }
        }
    }

    private func relatedTargets(to target: IndividualBackupTarget) -> [IndividualBackupTarget] {
        if target.kind == .container {
            guard let container = runtime.containers.first(where: { $0.id == target.reference }) else { return [] }
            return targets.filter { $0.kind == .volume && container.usesVolume($0.reference) }
        }
        let consumers = Set(runtime.containers.filter { $0.usesVolume(target.reference) }.map(\.id))
        return targets.filter { $0.kind == .container && consumers.contains($0.reference) }
    }
}

struct IndividualBackupEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var plan: IndividualBackupPlan
    let target: IndividualBackupTarget
    @ObservedObject var controller: BackupController

    var body: some View {
        Form {
            Section {
                LabeledContent(String(localized: "Zielordner")) {
                    Text(verbatim: plan.folder.isEmpty ? "—" : plan.folder)
                }
                ActionButtons {
                    Button(String(localized: "Backup-Ordner wählen …")) {
                        if let folder = chooseIndividualBackupFolder() { plan.folder = folder.path }
                    }
                    Button(role: .destructive) {
                        plan.folder = ""
                        plan.enabled = false
                        plan.lastBackup = nil
                    } label: {
                        Label { Text(String(localized: "Pfad löschen")) } icon: { DashboardTrashIcon() }
                    }
                    .disabled(plan.folder.isEmpty)
                    .help(String(localized: "Entfernt nur den Zielpfad und deaktiviert den Zeitplan. Vorhandene Backups bleiben erhalten."))
                }
                Toggle(String(localized: "Zeitplan aktivieren"), isOn: $plan.enabled)
                    .disabled(plan.folder.isEmpty)
                    .onChange(of: plan.enabled) { _, enabled in
                        if enabled {
                            plan.lastBackup = nil
                            plan.enabledAt = Date()
                        }
                    }
                Stepper(value: $plan.interval, in: 1...720) {
                    HStack {
                        Text(String(localized: "Intervall"))
                        Spacer()
                        Text(plan.interval.formatted())
                    }
                }
                Picker(String(localized: "Einheit"), selection: $plan.unit) {
                    Text(String(localized: "Stunden")).tag("hours")
                    Text(String(localized: "Tage")).tag("days")
                    Text(String(localized: "Wochen")).tag("weeks")
                    Text(String(localized: "Monate")).tag("months")
                }
                Stepper(value: Binding(get: { plan.keep ?? 7 }, set: { plan.keep = $0 }), in: 1...100) {
                    HStack {
                        Text(String(localized: "Versionen aufbewahren"))
                        Spacer()
                        Text((plan.keep ?? 7).formatted())
                    }
                }
                Text(String(localized: "Einzelbackups laufen bei gestarteter VM. Verpasste Sicherungen werden nachgeholt. Die Archive bleiben im gewählten Zielordner."))
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text(verbatim: plan.name)
            }
            HStack {
                if controller.preferences.individualPlans?[target.id] != nil {
                    Button(String(localized: "Backup-Plan entfernen"), role: .destructive) {
                        controller.removeIndividualPlan(for: target)
                        dismiss()
                    }
                    .disabled(!controller.available)
                }
                Spacer()
                Button(String(localized: "Abbrechen")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(String(localized: "Speichern")) {
                    var edited = plan
                    edited.name = target.name
                    edited.retentionID = controller.preferences.individualPlans?[target.id]?.retentionID ?? edited.retentionID
                    if edited.enabled && controller.preferences.individualPlans?[target.id]?.enabled == true,
                       let lastBackup = controller.preferences.individualPlans?[target.id]?.lastBackup,
                       lastBackup > (edited.lastBackup ?? .distantPast),
                       lastBackup >= edited.enabledAt {
                        edited.lastBackup = lastBackup
                    }
                    controller.saveIndividualPlan(edited)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!controller.available)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}


@MainActor
private func chooseIndividualBackupFolder() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    return panel.runModal() == .OK ? panel.url : nil
}
