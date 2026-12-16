import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct BackupView: View {
    @EnvironmentObject var runtime: RuntimeManager
    @ObservedObject var controller: BackupController
    @State private var restoreURL: URL?
    @State private var showResourceRestoreHint = false
    @State private var confirmBackup = false
    @State private var importURL: URL?
    @State private var importName = ""
    @State private var importingContainer = false
    @State private var restoreChoices: [BackupRestoreCategory: [BackupRestoreChoice]] = [:]
    @State private var chosenRestores: [BackupRestoreCategory: URL] = [:]

    private struct RestoreCatalogQuery: Equatable {
        let folders: Set<String>
        let working: Bool
    }

    private var restoreCatalogQuery: RestoreCatalogQuery {
        let plans = controller.preferences.individualPlans ?? [:]
        let folders = Set(([controller.preferences.folder] + plans.values.map(\.folder)).filter { !$0.isEmpty })
        return RestoreCatalogQuery(folders: folders, working: controller.working)
    }

    var body: some View {
        Form {
            Section(String(localized: "Automatische Backups")) {
                Toggle(String(localized: "Gemeinsamer Backup-Plan"), isOn: Binding(
                    get: { controller.preferences.usesSharedPlan },
                    set: { controller.preferences.sharedPlan = $0 }
                ))
                .toggleStyle(.switch)
                if controller.preferences.usesSharedPlan {
                    LabeledContent(String(localized: "Zielordner")) {
                        Text(controller.preferences.folder.isEmpty ? "—" : controller.preferences.folder).textSelection(.enabled)
                    }
                    ActionButtons {
                        Button(String(localized: "Backup-Ordner wählen …")) { controller.chooseFolder() }
                        Button {
                            controller.clearFolder()
                        } label: {
                            Label { Text(String(localized: "Pfad löschen")) } icon: { DashboardTrashIcon() }
                        }
                        .disabled(controller.preferences.folder.isEmpty)
                        .help(String(localized: "Entfernt nur den Zielpfad und deaktiviert den Zeitplan. Vorhandene Backups bleiben erhalten."))
                        Button(String(localized: "Jetzt sichern")) {
                            if controller.preferences.usesFullBackup {
                                confirmBackup = true
                            } else {
                                controller.backupSelectedResources()
                            }
                        }
                        .disabled(controller.preferences.folder.isEmpty || !controller.preferences.hasSharedSelection ||
                                  (!controller.preferences.usesFullBackup && !runtime.canQueryDocker))
                    }
                    Toggle(String(localized: "Zeitplan aktivieren"), isOn: $controller.preferences.enabled)
                        .disabled(controller.preferences.folder.isEmpty)
                        .onChange(of: controller.preferences.enabled) { _, enabled in
                            if enabled { controller.preferences.enabledAt = Date(); controller.preferences.lastAutomatic = nil }
                        }
                    Stepper(value: $controller.preferences.hours, in: 1...720) {
                        HStack { Text(String(localized: "Intervall")); Spacer(); Text(verbatim: String(controller.preferences.hours)) }
                    }
                    Picker(String(localized: "Einheit"), selection: Binding(get: { controller.preferences.intervalUnit ?? "hours" }, set: { controller.preferences.intervalUnit = $0 })) {
                        Text(String(localized: "Stunden")).tag("hours")
                        Text(String(localized: "Tage")).tag("days")
                        Text(String(localized: "Wochen")).tag("weeks")
                        Text(String(localized: "Monate")).tag("months")
                    }
                    Toggle(String(localized: "Vollsicherung (VM und Docker)"), isOn: Binding(
                        get: { controller.preferences.usesFullBackup },
                        set: { controller.preferences.sharedFullBackup = $0 }
                    ))
                    .toggleStyle(.switch)
                    if controller.preferences.usesFullBackup {
                        Text(String(localized: "Vollständige Sicherung der VM inklusive Container, Images, Netzwerke und Volumes."))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        sharedResourceSwitch(.containers, title: String(localized: "Containers"))
                        sharedResourceSwitch(.images, title: String(localized: "Images"))
                        sharedResourceSwitch(.volumes, title: String(localized: "Volumes"))
                        sharedResourceSwitch(.networks, title: String(localized: "Netzwerkkonfigurationen"))
                        Text(String(localized: "Die Auswahl wird bei laufender VM gesichert. Container-Backups enthalten ihr Image. Netzwerke werden als JSON exportiert."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Stepper(value: $controller.preferences.keep, in: 1...100) {
                        HStack { Text(String(localized: "Versionen aufbewahren")); Spacer(); Text(verbatim: String(controller.preferences.keep)) }
                    }
                    Text(String(localized: "Aufbewahrung getrennt pro Sicherungsart.")).font(.caption).foregroundStyle(.secondary)
                    if controller.preferences.enabled && controller.preferences.hasSharedSelection {
                        LabeledContent(String(localized: "Nächstes Backup")) { Text(controller.next, format: .dateTime.day().month().year().hour().minute()) }
                    }
                } else {
                    IndividualBackupSection(controller: controller)
                }
                Text(String(localized: "Die Planung läuft, solange die Menüleisten-App geöffnet ist. Verpasste Termine werden nachgeholt, sobald die Runtime frei ist. Die Versionsaufbewahrung zählt automatische und manuelle Sicherungen. Ältere Versionen werden nach einer erfolgreichen Sicherung entfernt."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            restoreActions
            if !controller.status.isEmpty { Text(controller.status).font(.caption).textSelection(.enabled) }
        }
        .formStyle(.grouped)
        .disabled(!controller.available)
        .task(id: restoreCatalogQuery) {
            let query = restoreCatalogQuery
            guard !query.working else { return }
            let choices = await Task.detached(priority: .utility) { BackupStore.restoreChoices(in: query.folders) }.value
            guard !Task.isCancelled else { return }
            restoreChoices = choices
            chosenRestores = chosenRestores.filter { category, url in
                choices[category]?.contains(where: { $0.url == url }) == true
            }
        }
        .confirmationDialog(String(localized: "VM für Vollsicherung stoppen?"), isPresented: $confirmBackup, titleVisibility: .visible) {
            Button(String(localized: "Jetzt sichern")) { controller.backup() }
        }
        .confirmationDialog(String(localized: "Gesamten Docker-Zustand ersetzen? Vorher wird eine Sicherheitssicherung erstellt. Externe Mac-Ordner werden nicht wiederhergestellt."), isPresented: Binding(get: { restoreURL != nil }, set: { if !$0 { restoreURL = nil } }), titleVisibility: .visible) {
            Button(String(localized: "Wiederherstellen"), role: .destructive) { if let url = restoreURL { controller.restore(url) }; restoreURL = nil }
        }
        .alert(String(localized: "Sicherung einzeln wiederherstellen"), isPresented: $showResourceRestoreHint) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(String(localized: "Diese Sicherung enthält ausgewählte Docker-Ressourcen. Wähle den passenden Wiederherstellungsbutton für die Dateien oder Ordner in der Sicherung."))
        }
        .sheet(isPresented: Binding(get: { importURL != nil }, set: { if !$0 { importURL = nil } })) {
            VStack(alignment: .leading, spacing: 16) {
                Text(importingContainer ? String(localized: "Container importieren") : String(localized: "Volume importieren")).font(.headline)
                TextField(importingContainer ? String(localized: "Neuer Containername") : String(localized: "Neuer Volume-Name"), text: $importName)
                Text(importingContainer
                     ? String(localized: "Legt einen neuen Container an. Importiere fehlende Volumes zuerst mit ihrem ursprünglichen Namen. Verwende nur vertrauenswürdige Sicherungen.")
                     : String(localized: "Bestehende Volumes werden nicht überschrieben. Nur vertrauenswürdige TAR-Archive importieren."))
                    .font(.caption)
                ActionButtons {
                    Button(String(localized: "Abbrechen")) { importURL = nil }
                    Button(String(localized: "Importieren")) {
                        if let url = importURL {
                            let name = importName.trimmingCharacters(in: .whitespacesAndNewlines)
                            if importingContainer {
                                controller.importContainer(from: url, name: name)
                            } else {
                                controller.importVolume(from: url, name: name)
                            }
                        }
                        importURL = nil
                    }.disabled(importName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !controller.available)
                }
            }.padding().frame(width: 440)
        }
    }

    private var restoreActions: some View {
        Section(String(localized: "Backups wiederherstellen")) {
            ForEach(BackupRestoreCategory.allCases, id: \.self) { category in
                let choices = restoreChoices[category] ?? []
                let available = category == .full || runtime.canQueryDocker
                VStack(alignment: .leading, spacing: 6) {
                    Text(restoreTitle(category)).font(.headline)
                    Picker(String(localized: "Backup auswählen"), selection: Binding(
                        get: { chosenRestores[category] },
                        set: { chosenRestores[category] = $0 }
                    )) {
                        Text(choices.isEmpty ? String(localized: "Keine passenden Backups") : String(localized: "Backup auswählen"))
                            .tag(nil as URL?)
                        ForEach(choices) { choice in
                            Text(restoreChoiceLabel(choice)).tag(Optional(choice.url))
                        }
                    }
                    .labelsHidden()
                    .disabled(choices.isEmpty)
                    ActionButtons {
                        Button(String(localized: "Wiederherstellen")) {
                            if let url = chosenRestores[category] { restore(category, from: url) }
                        }
                        .disabled(!available || chosenRestores[category] == nil)
                        Button(String(localized: "Manuell auswählen …")) {
                            if let url = chooseBackup(category) { restore(category, from: url) }
                        }
                        .disabled(!available)
                    }
                }
            }
        }
    }

    private func restoreTitle(_ category: BackupRestoreCategory) -> String {
        switch category {
        case .full: String(localized: "Vollsicherung")
        case .container: String(localized: "Containers")
        case .volume: String(localized: "Volumes")
        case .images: String(localized: "Images")
        case .networks: String(localized: "Netzwerkkonfigurationen")
        }
    }

    private func restoreChoiceLabel(_ choice: BackupRestoreChoice) -> String {
        let date = choice.created == .distantPast ? "" : choice.created.formatted(.dateTime.day().month().year().hour().minute())
        let name = choice.url.lastPathComponent == "images.tar" ? String(localized: "Alle Images") : choice.name
        return [name, date].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func chooseBackup(_ category: BackupRestoreCategory) -> URL? {
        let tar = UTType(filenameExtension: "tar") ?? .data
        switch category {
        case .full: return chooseBackupLocation(directories: true)
        case .container, .volume: return chooseBackupLocation(type: tar, directories: true)
        case .images: return chooseBackupLocation(type: tar)
        case .networks: return chooseBackupLocation(type: .json)
        }
    }

    private func restore(_ category: BackupRestoreCategory, from url: URL) {
        switch category {
        case .full:
            do {
                if try BackupStore.read(url).kind == nil { restoreURL = url }
                else { showResourceRestoreHint = true }
            } catch {
                runtime.error = error.localizedDescription
            }
        case .container:
            guard let entry = BackupStore.individualEntry(at: url), !entry.isVolume else {
                runtime.error = String(localized: "Der Ordner enthält kein Container-Backup.")
                return
            }
            prepareImport(entry)
        case .volume:
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                guard let entry = BackupStore.individualEntry(at: url), entry.isVolume else {
                    runtime.error = String(localized: "Der Ordner enthält kein Volume-Backup.")
                    return
                }
                prepareImport(entry)
            } else {
                if let entry = BackupStore.individualEntry(at: url) {
                    guard entry.isVolume else {
                        runtime.error = String(localized: "Das Archiv gehört zu einem Container-Backup.")
                        return
                    }
                    prepareImport(entry)
                } else {
                    importingContainer = false
                    importName = url.deletingPathExtension().lastPathComponent
                    importURL = url
                }
            }
        case .images:
            controller.restoreImages(from: url)
        case .networks:
            controller.restoreNetworks(from: url)
        }
    }

    private func sharedResourceSwitch(_ resource: SharedBackupResource, title: String) -> some View {
        Toggle(title, isOn: Binding(
            get: { controller.preferences.selectedResources.contains(resource) },
            set: { enabled in
                var selection = controller.preferences.selectedResources
                if enabled { selection.insert(resource) } else { selection.remove(resource) }
                controller.preferences.sharedResources = selection
            }
        ))
        .toggleStyle(.switch)
    }

    private func chooseBackupLocation(type: UTType? = nil, directories: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directories
        panel.canChooseFiles = type != nil
        if let type { panel.allowedContentTypes = [type] }
        if !controller.preferences.folder.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: controller.preferences.folder, isDirectory: true)
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func prepareImport(_ entry: IndividualBackupEntry) {
        importingContainer = !entry.isVolume
        let savedVolumeNames = (controller.preferences.individualPlans ?? [:]).values
            .filter { $0.kind == .volume }.map(\.reference)
        importName = BackupStore.originalName(for: entry, knownVolumes: savedVolumeNames + runtime.volumes.map(\.Name))
        importURL = entry.isVolume ? entry.archive : entry.url
    }

}

struct BackupActivityView: View {
    @ObservedObject var controller: BackupController
    var body: some View {
        if controller.working {
            HStack(alignment: .top, spacing: 12) {
                ProgressView().controlSize(.small).frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(controller.background ? String(localized: "Backup im Hintergrund") : String(localized: "Backup läuft"))
                        .font(.callout.weight(.semibold))
                    Text(controller.status).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }
}
