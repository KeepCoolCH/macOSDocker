import AppKit
import Combine

@MainActor
final class BackupController: ObservableObject {
    private unowned let runtime: RuntimeManager
    @Published var preferences: BackupPreferences { didSet { save() } }
    @Published var working = false
    @Published private(set) var background = false
    private var ownsMaintenance = false
    @Published var status = ""
    private var timer: AnyCancellable?
    private var retryAfter = Date.distantPast
    private var individualRetryAfter: [String: Date] = [:]
    @Published private(set) var individualErrors: [String: String] = [:]
    private static var file: URL { RuntimeSettings.directory.appendingPathComponent("backups.json") }
    init(runtime: RuntimeManager) {
        self.runtime = runtime
        preferences = (try? JSONDecoder().decode(BackupPreferences.self, from: Data(contentsOf: Self.file))) ?? BackupPreferences()
    }
    var next: Date { preferences.next }
    var available: Bool { !working && !runtime.busy && !runtime.commandRunning && !runtime.engineMaintenance && runtime.activeOperations == 0 }
    private func save() {
        do {
            try FileManager.default.createDirectory(at: RuntimeSettings.directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(preferences).write(to: Self.file, options: .atomic)
        } catch { status = error.localizedDescription }
    }
    func startScheduler() {
        guard timer == nil else { return }
        timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self, self.available else { return }
            let now = Date()
            if self.preferences.usesSharedPlan {
                if self.retryAfter <= now && self.preferences.isDue(at: now) &&
                    self.preferences.hasSharedSelection &&
                    (self.preferences.usesFullBackup || self.runtime.canQueryDocker) {
                    if self.preferences.usesFullBackup { self.backup(automatic: true) }
                    else { self.backupSelectedResources(automatic: true) }
                }
            } else {
                self.runDueIndividualBackup(at: now)
            }
        }
    }
    func saveIndividualPlan(_ plan: IndividualBackupPlan) {
        guard available else { return }
        var plans = preferences.individualPlans ?? [:]
        let id = plan.target.id
        plans[id] = plan
        preferences.individualPlans = plans
        individualRetryAfter[id] = nil
        individualErrors[id] = nil
    }

    func addIndividualTargets(_ targets: [IndividualBackupTarget]) {
        guard available else { return }
        var plans = preferences.individualPlans ?? [:]
        for target in targets where plans[target.id] == nil {
            plans[target.id] = IndividualBackupPlan(kind: target.kind, reference: target.reference, name: target.name)
        }
        preferences.individualPlans = plans
    }

    func removeIndividualPlan(for target: IndividualBackupTarget) {
        guard available else { return }
        preferences.individualPlans?.removeValue(forKey: target.id)
        individualRetryAfter[target.id] = nil
        individualErrors[target.id] = nil
    }

    func reconnectIndividualPlan(_ previous: IndividualBackupTarget, to container: DockerContainer) {
        guard available, runtime.canQueryDocker,
              !runtime.containers.contains(where: { $0.id == previous.reference }),
              runtime.containers.contains(where: { $0.id == container.id && $0.name == previous.name }) else { return }
        moveContainerBackupPlan(from: previous.reference, to: container.id, name: container.name)
    }

    private func moveContainerBackupPlan(from previousID: String, to newID: String, name: String) {
        guard previousID != newID, var plans = preferences.individualPlans else { return }
        let previousKey = IndividualBackupTarget(kind: .container, reference: previousID, name: name).id
        let target = IndividualBackupTarget(kind: .container, reference: newID, name: name)
        guard plans[target.id] == nil, var plan = plans.removeValue(forKey: previousKey) else { return }
        plan.reference = newID
        plan.name = name
        plans[target.id] = plan
        preferences.individualPlans = plans
        individualRetryAfter[previousKey] = nil
        individualErrors[previousKey] = nil
    }

    func backupIndividual(_ target: IndividualBackupTarget, to folder: URL) {
        guard runtime.canQueryDocker else { return }
        var plan = preferences.individualPlans?[target.id] ??
            IndividualBackupPlan(kind: target.kind, reference: target.reference, name: target.name, retentionID: nil, keep: preferences.keep)
        plan.folder = folder.path
        plan.name = target.name
        runIndividualBackup(plan, automatic: false)
    }

    private func runDueIndividualBackup(at now: Date) {
        guard runtime.canQueryDocker else { return }
        let containerIDs = Set(runtime.containers.map(\.id))
        let volumeNames = Set(runtime.volumes.map(\.Name))
        guard let plan = preferences.individualPlans?.values.filter({ plan in
            plan.enabled && !plan.folder.isEmpty && plan.next <= now &&
                (individualRetryAfter[plan.target.id] ?? .distantPast) <= now &&
                (plan.kind == .container ? containerIDs : volumeNames).contains(plan.reference)
        }).min(by: { $0.next < $1.next }) else { return }

        runIndividualBackup(plan, automatic: true)
    }

    private func runIndividualBackup(_ plan: IndividualBackupPlan, automatic: Bool) {
        launch { [self] in
            let id = plan.target.id
            do {
                let retentionKey = BackupStore.individualRetentionKey(for: plan.target, planID: plan.retentionID)
                let archive = try await writeIndividualBackup(plan, automatic: automatic, retentionKey: retentionKey)
                if automatic {
                    preferences.individualPlans?[id]?.lastBackup = Date()
                    individualRetryAfter[id] = nil
                }
                let folder = URL(fileURLWithPath: plan.folder, isDirectory: true)
                let keep = plan.keep ?? 7
                try await Task.detached(priority: .utility) {
                    try BackupStore.pruneIndividual(folder, retentionKey: retentionKey, keep: keep, keeping: archive)
                }.value
                individualErrors[id] = nil
                status = String(localized: "Einzelbackup abgeschlossen.")
            } catch {
                individualErrors[id] = error.localizedDescription
                if !automatic {
                    runtime.error = error.localizedDescription
                } else {
                    individualRetryAfter[id] = Date().addingTimeInterval(300)
                }
                status = error.localizedDescription
            }
        }
    }

    private func writeIndividualBackup(_ plan: IndividualBackupPlan, automatic: Bool, retentionKey: String) async throws -> URL {
        let fm = FileManager.default
        let folder = URL(fileURLWithPath: plan.folder, isDirectory: true)
        try BackupStore.validateDestination(folder)
        var manifest = BackupManifest(automatic: automatic, containers: [], settings: runtime.settings, hashes: [:])
        manifest.kind = "individual"
        manifest.retentionKey = retentionKey
        let staging = folder.appendingPathComponent(".backup-" + manifest.id.uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let category: SharedBackupResource = plan.kind == .container ? .containers : .volumes
        let directory = staging.appendingPathComponent(category.rawValue, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let name = backupResourceName(plan.name)
        try await exportBackupResource(plan, to: directory.appendingPathComponent(name))
        let completed = manifest
        return try await Task.detached(priority: .utility) {
            try BackupStore.finishBackup(staging: staging, at: folder, manifest: completed, name: name)
        }.value
    }

    private func backupResourceName(_ name: String) -> String {
        String(name.prefix(60)).replacingOccurrences(of: "[^a-zA-Z0-9_.-]", with: "_", options: .regularExpression)
    }

    private func exportBackupResource(_ plan: IndividualBackupPlan, to staging: URL) async throws {
        let backupID = UUID().uuidString.lowercased()
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

        switch plan.kind {
        case .container:
            status = String(localized: "Container wird gesichert …")
            let configuration = try await cli(["container", "inspect", plan.reference])
            try configuration.stdout.write(to: staging.appendingPathComponent("container.json"), options: .atomic)

            let inspection = try JSONSerialization.jsonObject(with: configuration.stdout) as? [[String: Any]]
            let originalName = (inspection?.first?["Name"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? plan.name
            let archive = staging.appendingPathComponent(backupResourceName(originalName) + ".tar")
            let temporaryImage = "macosdocker-container-backup:" + backupID
            _ = try await cli(["container", "commit", "--pause=false", plan.reference, temporaryImage])
            do {
                _ = try await cli(["image", "save", "--output", archive.path, temporaryImage])
                _ = try await cli(["image", "rm", temporaryImage])
            } catch {
                _ = try? await cli(["image", "rm", temporaryImage])
                throw error
            }
        case .volume:
            try await exportVolumeArchive(plan.reference, to: staging.appendingPathComponent(backupResourceName(plan.reference) + ".tar"))
            try Data(plan.reference.utf8).write(to: staging.appendingPathComponent("volume-name.txt"), options: .atomic)
        }

    }

    func chooseFolder() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { preferences.folder = url.path }
    }
    func clearFolder() {
        guard available else { return }
        var updated = preferences
        updated.folder = ""
        updated.enabled = false
        updated.lastAutomatic = nil
        preferences = updated
        status = ""
    }
    private func launch(_ operation: @escaping () async throws -> Void) {
        guard available else { return }
        status = String(localized: "Bitte warten …")
        working = true; runtime.backupInProgress = true
        ownsMaintenance = true; runtime.engineMaintenance = true
        Task {
            defer {
                working = false; background = false; runtime.backupInProgress = false
                if ownsMaintenance { runtime.engineMaintenance = false; ownsMaintenance = false }
            }
            do { try await operation() }
            catch { status = error.localizedDescription; runtime.error = status; retryAfter = Date().addingTimeInterval(300) }
        }
    }
    private func ids() async throws -> [String] {
        try JSONDecoder().decode([DockerContainer].self, from: await runtime.api.request("GET", "/containers/json")).map(\.id)
    }
    private func resume(_ ids: [String]) async throws {
        status = String(localized: "VM wird gestartet …")
        try await runtime.start()
        guard runtime.running else { throw AppFailure(message: String(localized: "Runtime ist beschäftigt oder gestoppt.")) }
        for id in ids { _ = try await runtime.api.request("POST", "/containers/" + id + "/start", acceptedStatuses: [304]) }
        try await runtime.refresh()
    }
    func backup(automatic: Bool = false) {
        guard !preferences.folder.isEmpty else { return }
        let folder = URL(fileURLWithPath: preferences.folder)
        let settings = runtime.settings
        launch { [self] in
            try await Task.detached(priority: .utility) { try BackupStore.validateDestination(folder) }.value
            let wasRunning = runtime.running
            let active = wasRunning ? try await ids() : []
            status = String(localized: "VM wird gestoppt und gesichert …")
            if wasRunning { try await runtime.stop() }
            var snapshot: BackupStore.Snapshot?
            do {
                status = String(localized: "Lokale APFS-Klonkopie wird erstellt …")
                snapshot = try await Task.detached(priority: .utility) { try BackupStore.snapshot(at: folder) }.value
                if let immutable = snapshot {
                    if wasRunning { try await resume(active) }
                    ownsMaintenance = false; runtime.engineMaintenance = false; background = true
                    status = String(localized: "Klonkopie wird gespeichert und geprüft …")
                    _ = try await Task.detached(priority: .utility) { try BackupStore.create(from: immutable, at: folder, automatic: automatic, ids: active, settings: settings) }.value
                } else {
                    status = String(localized: "Dateisystem unterstützt keine Klone. Normale Sicherung bei gestoppter VM …")
                    _ = try await Task.detached(priority: .utility) { try BackupStore.create(at: folder, automatic: automatic, ids: active, settings: settings) }.value
                    if wasRunning { try await resume(active) }
                }
                if let immutable = snapshot { try await Task.detached(priority: .utility) { try immutable.discard() }.value }
            } catch {
                var failures = [error.localizedDescription]
                if let immutable = snapshot {
                    do { try await Task.detached(priority: .utility) { try immutable.discard() }.value } catch { failures.append(error.localizedDescription) }
                }
                if ownsMaintenance && wasRunning && !runtime.running {
                    do { try await resume(active) } catch { failures.append(error.localizedDescription) }
                }
                throw AppFailure(message: failures.joined(separator: "\n"))
            }
            if automatic { preferences.lastAutomatic = Date() }
            let keep = preferences.keep
            try await Task.detached(priority: .utility) { try BackupStore.prune(folder, keep: keep) }.value
            status = String(localized: "Backup erfolgreich erstellt und geprüft.")
        }
    }
    func restore(_ source: URL) {
        launch { [self] in
            status = String(localized: "Backup wird geprüft …")
            let verified = try await Task.detached(priority: .utility) { try BackupStore.read(source, verify: true) }.value
            guard verified.kind == nil else { throw AppFailure(message: String(localized: "Diese Sicherung enthält Volume-Archive. Bitte die TAR-Dateien über Volume importieren öffnen.")) }
            let wasRunning = runtime.running
            let active = wasRunning ? try await ids() : []
            status = String(localized: "VM wird gestoppt und gesichert …")
            if wasRunning { try await runtime.stop() }
            do {
                if FileManager.default.fileExists(atPath: RuntimeSettings.directory.appendingPathComponent("data.raw").path) {
                    try await Task.detached(priority: .utility) { try EngineRecovery.snapshot(containers: active, kind: .backupRestore) }.value
                    runtime.engineRecoveryAvailable = EngineRecovery.latest != nil
                }
                status = String(localized: "Backup-Daten werden wiederhergestellt …")
                let manifest = try await Task.detached(priority: .utility) { try BackupStore.restore(source) }.value
                if wasRunning { try await resume(manifest.containers) }
                status = String(localized: "Backup wiederhergestellt. Mac-Freigaben und Adaptereinstellungen dieses Macs bleiben bestehen.")
            } catch {
                throw AppFailure(message: error.localizedDescription + "\n" + String(localized: "Die VM bleibt gestoppt. Eine vorhandene Sicherheitssicherung kann unter Runtime wiederhergestellt werden."))
            }
        }
    }
    private func cli(_ args: [String]) async throws -> CLIResult {
        try await CLIProcess().run(arguments: args, host: "unix://" + runtime.dockerPath).checked()
    }
    private func exportVolumeArchive(_ name: String, to destination: URL) async throws {
        guard runtime.running else { throw AppFailure(message: String(localized: "Runtime ist beschäftigt oder gestoppt.")) }
        let helper = "macosdocker-backup-" + UUID().uuidString.lowercased()
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".volume-" + UUID().uuidString + ".tar")
        let inspect = try await cli(["volume", "inspect", name])
        guard let objects = try JSONSerialization.jsonObject(with: inspect.stdout) as? [[String: Any]], let volume = objects.first,
              volume["Driver"] as? String == "local", (volume["Options"] as? [String: String] ?? [:]).isEmpty else {
            throw AppFailure(message: String(localized: "Nur lokale Docker-Volumes ohne Treiberoptionen können migriert werden."))
        }
        status = String(localized: "Volume wird exportiert …")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            _ = try await cli(["run", "--name", helper, "--network", "none", "--mount", "type=volume,source=" + name + ",target=/source,readonly,volume-nocopy", VolumeMigration.image, "tar", "--create", "--sparse", "--numeric-owner", "--acls", "--xattrs", "--xattrs-include=*", "-f", "/backup.tar", "-C", "/source", "."])
            _ = try await cli(["cp", helper + ":/backup.tar", temp.path])
            _ = try await cli(["rm", helper])
        } catch {
            _ = try? await cli(["rm", "-f", helper])
            throw error
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        try FileManager.default.moveItem(at: temp, to: destination)
        status = String(localized: "Volume erfolgreich exportiert.")
    }
    func backupSelectedResources(automatic: Bool = false) {
        let selected = preferences.selectedResources
        guard runtime.canQueryDocker, !preferences.folder.isEmpty, !selected.isEmpty else { return }
        let folder = URL(fileURLWithPath: preferences.folder, isDirectory: true)
        let kind = selected == [.volumes] ? "volumes" : "resources"
        let keep = preferences.keep
        launch { [self] in
            let fm = FileManager.default
            try BackupStore.validateDestination(folder)
            var manifest = BackupManifest(automatic: automatic, containers: [], settings: runtime.settings, hashes: [:])
            manifest.kind = kind
            let staging = folder.appendingPathComponent(".backup-" + manifest.id.uuidString)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: staging) }

            if selected.contains(.images) {
                let output = try await cli(["image", "ls", "--no-trunc", "--format", "{{.Repository}} {{.Tag}} {{.ID}}"])
                var images: [String: Set<String>] = [:]
                for line in String(decoding: output.stdout, as: UTF8.self).split(whereSeparator: \.isNewline) {
                    let fields = line.split(separator: " ")
                    guard fields.count == 3 else { continue }
                    let id = String(fields[2])
                    if fields[0] == "<none>" || fields[1] == "<none>" {
                        images[id, default: []].insert(id)
                    } else {
                        images[id, default: []].insert("\(fields[0]):\(fields[1])")
                    }
                }
                if !images.isEmpty {
                    try fm.createDirectory(at: staging.appendingPathComponent("images", isDirectory: true), withIntermediateDirectories: false)
                    var names: [String: String] = [:]
                    for id in images.keys.sorted() {
                        let tags = (images[id] ?? []).filter { $0 != id }.sorted()
                        let displayName = tags.first ?? id
                        let safeName = String(displayName.prefix(100))
                            .replacingOccurrences(of: "[^a-zA-Z0-9_.-]", with: "_", options: .regularExpression)
                        let digest = id.split(separator: ":").last ?? Substring(id)
                        let relativePath = "images/" + safeName + "-" + digest + ".tar"
                        let archive = staging.appendingPathComponent(relativePath)
                        _ = try await cli(["image", "save", "--output", archive.path] + (tags.isEmpty ? [id] : tags))
                        names[relativePath] = displayName
                    }
                    manifest.imageNames = names
                }
            }
            if selected.contains(.networks) {
                let output = try await cli(["network", "ls", "--quiet", "--no-trunc"])
                let ids = String(decoding: output.stdout, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
                if !ids.isEmpty {
                    let data = try await cli(["network", "inspect"] + ids).stdout
                    let directory = staging.appendingPathComponent("networks", isDirectory: true)
                    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
                    try data.write(to: directory.appendingPathComponent("networks.json"), options: .atomic)
                }
            }
            if selected.contains(.containers) {
                let data = try await runtime.api.request("GET", "/containers/json?all=1")
                let items = try JSONDecoder().decode([DockerContainer].self, from: data)
                let directory = staging.appendingPathComponent("containers", isDirectory: true)
                if !items.isEmpty { try fm.createDirectory(at: directory, withIntermediateDirectories: false) }
                for item in items {
                    let plan = IndividualBackupPlan(kind: .container, reference: item.id, name: item.name)
                    let entryName = backupResourceName(item.name) + "-" + String(item.id.prefix(12))
                    try await exportBackupResource(plan, to: directory.appendingPathComponent(entryName))
                }
            }
            if selected.contains(.volumes) {
                let data = try await runtime.api.request("GET", "/volumes")
                let volumes = (try JSONDecoder().decode(VolumeList.self, from: data).Volumes ?? []).filter { $0.Driver == "local" }
                let directory = staging.appendingPathComponent("volumes", isDirectory: true)
                if !volumes.isEmpty { try fm.createDirectory(at: directory, withIntermediateDirectories: false) }
                for volume in volumes {
                    try VolumeMigration.validate(source: "", destination: volume.Name)
                    try await exportVolumeArchive(volume.Name, to: directory.appendingPathComponent(volume.Name + ".tar"))
                }
            }

            status = String(localized: "Backup-Daten werden kopiert und geprüft …")
            let completed = manifest
            _ = try await Task.detached(priority: .utility) {
                try BackupStore.finishBackup(staging: staging, at: folder, manifest: completed)
            }.value
            if automatic { preferences.lastAutomatic = Date() }
            try await Task.detached(priority: .utility) { try BackupStore.prune(folder, keep: keep, kind: kind) }.value
            status = String(localized: "Backup erfolgreich erstellt und geprüft.")
        }
    }
    func restoreImages(from archive: URL) {
        guard runtime.canQueryDocker else { return }
        launch { [self] in
            status = String(localized: "Images werden wiederhergestellt …")
            _ = try await cli(["image", "load", "--input", archive.path])
            try await runtime.refresh()
            status = String(localized: "Images wiederhergestellt.")
        }
    }

    func restoreNetworks(from archive: URL) {
        guard runtime.canQueryDocker else { return }
        launch { [self] in
            status = String(localized: "Netzwerke werden wiederhergestellt …")
            let data = try Data(contentsOf: archive)
            guard let networks = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  networks.allSatisfy({ network in
                      guard let name = network["Name"] as? String, let driver = network["Driver"] as? String else { return false }
                      return !name.isEmpty && !driver.isEmpty
                  }) else { throw CocoaError(.fileReadCorruptFile) }

            let existingData = try await runtime.api.request("GET", "/networks")
            let existing = try JSONDecoder().decode([DockerNetwork].self, from: existingData)
            var names = Set(existing.map(\.Name)).union(DockerNetwork.builtInNames)
            let fields = Set(["Name", "Driver", "Scope", "EnableIPv4", "EnableIPv6", "IPAM", "Internal", "Attachable",
                              "Ingress", "ConfigOnly", "ConfigFrom", "Options", "Labels"])
            var failures: [String] = []
            var restored = 0
            var skipped = 0
            for network in networks.sorted(by: { ($0["ConfigOnly"] as? Bool == true) && ($1["ConfigOnly"] as? Bool != true) }) {
                guard let name = network["Name"] as? String else { continue }
                if names.contains(name) {
                    skipped += 1
                    continue
                }
                do {
                    let payload = network.filter { fields.contains($0.key) && !($0.value is NSNull) }
                    let body = try JSONSerialization.data(withJSONObject: payload)
                    _ = try await runtime.api.request("POST", "/networks/create", body: body)
                    names.insert(name)
                    restored += 1
                } catch {
                    failures.append(name + " · " + error.localizedDescription)
                }
            }
            try await runtime.refresh()
            let summary = String(localized: "Netzwerke wiederhergestellt: \(restored). Bereits vorhanden: \(skipped).")
            if !failures.isEmpty { throw AppFailure(message: ([summary] + failures).joined(separator: "\n")) }
            status = summary
        }
    }

    func importContainer(from folder: URL, name: String) {
        launch { [self] in
            guard runtime.running else { throw AppFailure(message: String(localized: "Runtime ist beschäftigt oder gestoppt.")) }
            guard name.range(of: "^[A-Za-z0-9][A-Za-z0-9_.-]*$", options: .regularExpression) != nil else {
                throw AppFailure(message: String(localized: "Ungültiger Containername."))
            }
            guard !runtime.containers.contains(where: { $0.name == name }) else {
                throw AppFailure(message: String(localized: "Der Containername ist bereits vergeben."))
            }
            status = String(localized: "Container wird importiert …")
            let configuration = try Data(contentsOf: folder.appendingPathComponent("container.json"))
            guard let items = try JSONSerialization.jsonObject(with: configuration) as? [[String: Any]],
                  let item = items.first, var config = item["Config"] as? [String: Any],
                  var host = item["HostConfig"] as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }

            let savedMounts = item["Mounts"] as? [[String: Any]] ?? []
            var mounts = host["Mounts"] as? [[String: Any]] ?? []
            let explicitBinds = host["Binds"] as? [String] ?? []
            for mount in savedMounts where mount["Type"] as? String == "volume" {
                guard let source = mount["Name"] as? String, let destination = mount["Destination"] as? String else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                do { _ = try await cli(["volume", "inspect", source]) }
                catch { throw AppFailure(message: String(localized: "Volume \(source) fehlt. Importiere es zuerst mit seinem ursprünglichen Namen.")) }
                if !mounts.contains(where: { $0["Target"] as? String == destination }) &&
                    !explicitBinds.contains(where: { $0.hasPrefix(source + ":" + destination + ":") || $0 == source + ":" + destination }) {
                    mounts.append(["Type": "volume", "Source": source, "Target": destination, "ReadOnly": mount["RW"] as? Bool == false])
                }
            }
            if !mounts.isEmpty { host["Mounts"] = mounts }

            if let networkSettings = item["NetworkSettings"] as? [String: Any],
               let networks = networkSettings["Networks"] as? [String: [String: Any]] {
                let mode = host["NetworkMode"] as? String ?? ""
                if let primary = networks.first(where: { $0.value["NetworkID"] as? String == mode }) {
                    host["NetworkMode"] = primary.key
                }
                if !mode.hasPrefix("container:") && !["none", "host"].contains(mode) {
                    let endpoints = networks.filter { !["none", "host"].contains($0.key) }.mapValues { endpoint in
                        endpoint.filter { ["IPAMConfig", "Links", "Aliases", "DriverOpts"].contains($0.key) && !($0.value is NSNull) }
                    }
                    if !endpoints.isEmpty { config["NetworkingConfig"] = ["EndpointsConfig": endpoints] }
                }
            }

            guard let backup = BackupStore.individualEntry(at: folder), !backup.isVolume else { throw CocoaError(.fileReadCorruptFile) }
            let result = try await cli(["image", "load", "--input", backup.archive.path])
            let prefix = "Loaded image: "
            let tags = String(decoding: result.stdout, as: UTF8.self).split(whereSeparator: \.isNewline)
                .filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
            let repository = "macosdocker-container-backup:"
            guard tags.count == 1, let image = tags.first, image.hasPrefix(repository),
                  UUID(uuidString: String(image.dropFirst(repository.count))) != nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            config["Image"] = image
            config["HostConfig"] = host
            let body = try JSONSerialization.data(withJSONObject: config)
            let creation = try await runtime.api.request("POST", "/containers/create?name=" + name, body: body)
            try await runtime.refresh()
            if let oldID = item["Id"] as? String,
               (item["Name"] as? String) == "/" + name,
               !runtime.containers.contains(where: { $0.id == oldID }),
               let created = try? JSONSerialization.jsonObject(with: creation) as? [String: Any],
               let newID = created["Id"] as? String {
                moveContainerBackupPlan(from: oldID, to: newID, name: name)
            }
            status = String(localized: "Container importiert. Du kannst ihn jetzt starten.")
        }
    }

    func importVolume(from archive: URL, name: String) {
        launch { [self] in
            guard runtime.running else { throw AppFailure(message: String(localized: "Runtime ist beschäftigt oder gestoppt.")) }
            try VolumeMigration.validate(source: "", destination: name)
            let volumes = try await cli(["volume", "ls", "--format", "{{.Name}}"])
            guard !String(decoding: volumes.stdout, as: UTF8.self).split(separator: "\n").contains(Substring(name)) else { throw AppFailure(message: String(localized: "Der neue Volume-Name existiert bereits.")) }
            let helper = "macosdocker-import-" + UUID().uuidString.lowercased()
            status = String(localized: "Volume wird importiert …")
            let marker = UUID().uuidString
            _ = try await cli(["volume", "create", "--label", "com.macosdocker.import=" + marker, name])
            let inspection = try await cli(["volume", "inspect", name])
            guard let items = try JSONSerialization.jsonObject(with: inspection.stdout) as? [[String: Any]],
                  (items.first?["Labels"] as? [String: String])?["com.macosdocker.import"] == marker else { throw AppFailure(message: String(localized: "Der neue Volume-Name existiert bereits.")) }
            do {
                _ = try await cli(["create", "--name", helper, "--network", "none", "--mount", "type=volume,source=" + name + ",target=/destination,volume-nocopy", VolumeMigration.image, "bash", "-c", "set -e; test -z \"$(ls -A /destination)\"; tar --extract --numeric-owner --same-owner --acls --xattrs --xattrs-include='*' -f /backup.tar -C /destination; sync"])
                _ = try await cli(["cp", archive.path, helper + ":/backup.tar"])
                _ = try await cli(["start", "--attach", helper])
                let result = try await cli(["inspect", "--format", "{{.State.ExitCode}}", helper])
                guard String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "0" else { throw CocoaError(.fileReadCorruptFile) }
            } catch {
                _ = try? await cli(["rm", "-f", helper])
                throw AppFailure(message: error.localizedDescription + "\n" + String(localized: "Das neue Volume bleibt zur Prüfung erhalten: ") + name)
            }
            _ = try await cli(["rm", helper])
            try await runtime.refresh()
            status = String(localized: "Volume erfolgreich importiert. Container können jetzt damit verbunden werden.")
        }
    }
}
