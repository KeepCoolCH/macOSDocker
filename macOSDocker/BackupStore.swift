import Foundation
import CryptoKit
import Darwin

enum SharedBackupResource: String, Codable, CaseIterable {
    case containers, images, volumes, networks
}

struct BackupPreferences: Codable {
    var folder = ""
    var enabled = false
    var sharedPlan: Bool?
    var usesSharedPlan: Bool { sharedPlan ?? enabled }
    var hours = 24
    var intervalUnit: String?
    var volumesOnly: Bool?
    var sharedFullBackup: Bool?
    var sharedResources: Set<SharedBackupResource>?
    var usesFullBackup: Bool { sharedFullBackup ?? (volumesOnly != true) }
    var selectedResources: Set<SharedBackupResource> {
        if let sharedResources { return sharedResources }
        if sharedFullBackup == nil && volumesOnly == true { return [.volumes] }
        return Set(SharedBackupResource.allCases)
    }
    var hasSharedSelection: Bool { usesFullBackup || !selectedResources.isEmpty }
    var keep = 7
    var lastAutomatic: Date?
    var enabledAt = Date()
    var individualPlans: [String: IndividualBackupPlan]?
    var next: Date {
        Self.nextDate(interval: hours, unit: intervalUnit ?? "hours", since: lastAutomatic ?? enabledAt)
    }

    static func nextDate(interval: Int, unit: String, since: Date) -> Date {
        let component: Calendar.Component
        switch unit {
        case "days": component = .day
        case "weeks": component = .weekOfYear
        case "months": component = .month
        default: component = .hour
        }
        return Calendar.current.date(byAdding: component, value: max(1, interval), to: since) ?? .distantFuture
    }
    func isDue(at date: Date) -> Bool { enabled && !folder.isEmpty && next <= date }
}

struct IndividualBackupTarget: Identifiable {
    enum Kind: String, Codable {
        case container
        case volume
    }

    let kind: Kind
    let reference: String
    let name: String
    var id: String { kind.rawValue + ":" + reference }
}

struct IndividualBackupPlan: Codable {
    var kind: IndividualBackupTarget.Kind
    var reference: String
    var name: String
    var folder = ""
    var enabled = false
    var interval = 24
    var unit = "hours"
    var enabledAt = Date()
    var lastBackup: Date?
    var retentionID: UUID? = UUID()
    var keep: Int? = 7

    var target: IndividualBackupTarget {
        IndividualBackupTarget(kind: kind, reference: reference, name: name)
    }

    var next: Date {
        BackupPreferences.nextDate(interval: interval, unit: unit, since: lastBackup ?? enabledAt)
    }
}

struct BackupManifest: Codable {
    var kind: String?
    var format = 1
    var id = UUID()
    var created = Date()
    var automatic: Bool
    var containers: [String]
    var settings: RuntimeSettings
    var hashes: [String: String]
    var imageNames: [String: String]?
    var retentionKey: String?
}
enum BackupRestoreCategory: CaseIterable, Sendable {
    case full, container, volume, images, networks
}

struct BackupRestoreChoice: Identifiable, Sendable {
    let url: URL
    let name: String
    let created: Date
    var id: URL { url }
}

struct IndividualBackupEntry {
    let url: URL
    let archive: URL
    let isVolume: Bool
}

struct BackupEntry: Identifiable {
    let url: URL
    let manifest: BackupManifest
    var id: UUID { manifest.id }
}

enum BackupStore {
    static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func files(_ directory: URL) throws -> [String] {
        let root = directory.resolvingSymlinksInPath()
        let fm = FileManager.default
        guard let iterator = fm.enumerator(atPath: root.path) else { throw CocoaError(.fileReadUnknown) }
        var result: [String] = []
        for case let name as String in iterator {
            let url = root.appendingPathComponent(name)
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isSymbolicLink != true else { throw AppFailure(message: String(localized: "Backup enthält unerlaubte symbolische Links.")) }
            if url.lastPathComponent == ".DS_Store" { continue }
            if info.isRegularFile == true { result.append(name) }
        }
        return result.sorted()
    }
    static func read(_ url: URL, verify: Bool = false) throws -> BackupManifest {
        let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard info.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
        let manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: url.appendingPathComponent("backup.json")))
        guard manifest.format == 1 else { throw CocoaError(.fileReadCorruptFile) }
        let valid: Bool
        switch manifest.kind {
        case nil:
            valid = manifest.hashes["data.raw"] != nil && manifest.hashes.keys.contains { $0.hasPrefix("image/") }
        case "volumes":
            valid = manifest.hashes.keys.allSatisfy { name in
                guard name.hasSuffix(".tar") else { return false }
                let components = name.split(separator: "/", omittingEmptySubsequences: false)
                return components.count == 1 || (components.count == 2 && components[0] == "volumes")
            }
        case "resources", "individual":
            valid = manifest.hashes.keys.allSatisfy { name in
                let components = name.split(separator: "/", omittingEmptySubsequences: false)
                return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." } &&
                    (["images.tar", "networks.json", "networks/networks.json"].contains(name) ||
                     (components.count == 2 && ["volumes", "images"].contains(String(components[0])) && components[1].hasSuffix(".tar")) ||
                     (components.count == 3 && components[0] == "containers" && (components[2] == "container.json" || components[2].hasSuffix(".tar"))) ||
                     (components.count == 3 && components[0] == "volumes" && (components[2] == "volume-name.txt" || components[2].hasSuffix(".tar"))))
            }
        default:
            valid = false
        }
        guard valid else { throw CocoaError(.fileReadCorruptFile) }
        if verify {
            let names = try files(url).filter { $0 != "backup.json" }
            let expected = Set(manifest.hashes.keys.filter { URL(fileURLWithPath: $0).lastPathComponent != ".DS_Store" })
            let missing = expected.subtracting(names).sorted()
            let extra = Set(names).subtracting(expected).sorted()
            guard missing.isEmpty && extra.isEmpty else {
                throw AppFailure(message: String(localized: "Backup-Dateiliste stimmt nicht überein. Fehlende Dateien: ") + missing.joined(separator: ", ")
                    + String(localized: "; zusätzliche Dateien: ") + extra.joined(separator: ", "))
            }
            for name in names {
                guard try digest(url.appendingPathComponent(name)) == manifest.hashes[name] else { throw AppFailure(message: String(localized: "Backup-Prüfsumme stimmt nicht überein: ") + name) }
            }
        }
        return manifest
    }
    static func list(_ folder: URL) throws -> [BackupEntry] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "macosdockerbackup" }
            .compactMap { url in (try? read(url)).map { BackupEntry(url: url, manifest: $0) } }
            .sorted { $0.manifest.created > $1.manifest.created }
    }
    struct Snapshot {
        fileprivate let directory: URL
        func discard() throws {
            do { try FileManager.default.removeItem(at: directory) }
            catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError { }
        }
    }
    static func validateDestination(_ folder: URL) throws {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &directory), directory.boolValue else { throw CocoaError(.fileNoSuchFile) }
        let source = RuntimeSettings.directory.resolvingSymlinksInPath().path
        let target = folder.resolvingSymlinksInPath().path
        guard target != source, !target.hasPrefix(source + "/") else { throw AppFailure(message: String(localized: "Backup-Ziel muss ausserhalb des Runtime-Ordners liegen.")) }
    }
    static func snapshot(at destination: URL? = nil, clone: (URL, URL) throws -> Void = cloneFile) throws -> Snapshot? {
        try EngineRecovery.locked {
            let fm = FileManager.default
            var parent = RuntimeSettings.directory
            if let destination {
                try validateDestination(destination)
                var sourceInfo = stat(), targetInfo = stat()
                guard stat(RuntimeSettings.directory.path, &sourceInfo) == 0, stat(destination.path, &targetInfo) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                if sourceInfo.st_dev == targetInfo.st_dev { parent = destination }
            }
            let directory = parent.appendingPathComponent(".backup-snapshot-" + UUID().uuidString)
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            func copy(_ source: URL, _ target: URL) throws {
                let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
                if values.isDirectory == true {
                    try fm.createDirectory(at: target, withIntermediateDirectories: false)
                    for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                        try copy(child, target.appendingPathComponent(child.lastPathComponent))
                    }
                } else { try clone(source, target) }
            }
            do {
                for name in ["image", "data.raw"] { try copy(RuntimeSettings.directory.appendingPathComponent(name), directory.appendingPathComponent(name)) }
                return Snapshot(directory: directory)
            } catch {
                try fm.removeItem(at: directory)
                let failure = error as NSError
                if failure.domain == NSPOSIXErrorDomain && [Int(ENOTSUP), Int(EXDEV), Int(ENOSYS)].contains(failure.code) { return nil }
                throw error
            }
        }
    }
    private static func cloneFile(_ source: URL, _ target: URL) throws {
        guard clonefile(source.path, target.path, 0) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
    static func create(at folder: URL, automatic: Bool, ids: [String], settings: RuntimeSettings) throws -> URL {
        try EngineRecovery.locked {
            try writeBackup(from: RuntimeSettings.directory, at: folder, automatic: automatic, ids: ids, settings: settings)
        }
    }
    static func create(from snapshot: Snapshot, at folder: URL, automatic: Bool, ids: [String], settings: RuntimeSettings) throws -> URL {
        try validateDestination(folder)
        if snapshot.directory.deletingLastPathComponent().resolvingSymlinksInPath() == folder.resolvingSymlinksInPath() {
            return try finishBackup(staging: snapshot.directory, at: folder, automatic: automatic, ids: ids, settings: settings)
        }
        return try writeBackup(from: snapshot.directory, at: folder, automatic: automatic, ids: ids, settings: settings)
    }
    private static func writeBackup(from source: URL, at folder: URL, automatic: Bool, ids: [String], settings: RuntimeSettings) throws -> URL {
        try validateDestination(folder)
        let fm = FileManager.default
        let staging = folder.appendingPathComponent(".backup-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        for name in ["image", "data.raw"] {
            try fm.copyItem(at: source.appendingPathComponent(name), to: staging.appendingPathComponent(name))
        }
        return try finishBackup(staging: staging, at: folder, automatic: automatic, ids: ids, settings: settings)
    }
    private static func finishBackup(staging: URL, at folder: URL, automatic: Bool, ids: [String], settings: RuntimeSettings) throws -> URL {
        let manifest = BackupManifest(automatic: automatic, containers: ids, settings: settings, hashes: [:])
        return try finishBackup(staging: staging, at: folder, manifest: manifest)
    }

    static func finishBackup(staging: URL, at folder: URL, manifest: BackupManifest, name: String? = nil) throws -> URL {
        let fm = FileManager.default
        var manifest = manifest
        manifest.created = Date()
        for file in try files(staging) { manifest.hashes[file] = try digest(staging.appendingPathComponent(file)) }
        try JSONEncoder().encode(manifest).write(to: staging.appendingPathComponent("backup.json"), options: .atomic)
        _ = try read(staging, verify: true)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timestamp = formatter.string(from: manifest.created).replacingOccurrences(of: ":", with: "-")
        let basename = name.map { $0 + "-" + timestamp } ?? timestamp
        var destination = folder.appendingPathComponent(basename + ".macosdockerbackup", isDirectory: true)
        if fm.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent(basename + "-" + manifest.id.uuidString + ".macosdockerbackup", isDirectory: true)
        }
        try fm.moveItem(at: staging, to: destination)
        return destination
    }
    static func prune(_ folder: URL, keep: Int, kind: String? = nil) throws {
        for entry in try list(folder).filter({ $0.manifest.kind == kind }).dropFirst(max(1, keep)) {
            try FileManager.default.removeItem(at: entry.url)
        }
    }
    static func restoreChoices(in folders: Set<String>) -> [BackupRestoreCategory: [BackupRestoreChoice]] {
        let fm = FileManager.default
        var grouped: [BackupRestoreCategory: [BackupRestoreChoice]] = [:]
        var seen: Set<URL> = []
        let directories = Set(folders.map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath() })
        func append(_ url: URL, name: String, created: Date, category: BackupRestoreCategory) {
            guard fm.fileExists(atPath: url.path), seen.insert(url.resolvingSymlinksInPath()).inserted else { return }
            grouped[category, default: []].append(BackupRestoreChoice(url: url, name: name, created: created))
        }
        func appendIndividual(_ url: URL, created: Date) {
            guard let entry = individualEntry(at: url) else { return }
            let original = originalName(for: entry, knownVolumes: [])
            append(url, name: original.isEmpty ? url.lastPathComponent : original, created: created,
                   category: entry.isVolume ? .volume : .container)
        }

        for directory in directories {
            let children = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)) ?? []
            for child in children {
                if child.pathExtension != "macosdockerbackup" {
                    let created = (try? child.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                    appendIndividual(child, created: created)
                    continue
                }
                guard let manifest = try? read(child) else { continue }
                let date = manifest.created
                if manifest.kind == nil {
                    append(child, name: "", created: date, category: .full)
                    continue
                }
                for name in manifest.hashes.keys {
                    let url = child.appendingPathComponent(name)
                    switch name {
                    case "images.tar":
                        append(url, name: "", created: date, category: .images)
                    case _ where name.hasPrefix("images/") && name.hasSuffix(".tar"):
                        append(url, name: manifest.imageNames?[name] ?? url.deletingPathExtension().lastPathComponent,
                               created: date, category: .images)
                    case "networks.json", "networks/networks.json":
                        append(url, name: "", created: date, category: .networks)
                    case _ where name.hasPrefix("containers/") && name.hasSuffix("/container.json"):
                        appendIndividual(url.deletingLastPathComponent(), created: date)
                    case _ where name.hasPrefix("volumes/") && name.hasSuffix("/volume-name.txt"):
                        appendIndividual(url.deletingLastPathComponent(), created: date)
                    case _ where name.hasSuffix(".tar") && (manifest.kind == "volumes" || (name.hasPrefix("volumes/") && name.split(separator: "/").count == 2)):
                        append(url, name: url.deletingPathExtension().lastPathComponent, created: date, category: .volume)
                    default:
                        break
                    }
                }
            }
        }
        return grouped.mapValues { choices in
            choices.sorted {
                if $0.created != $1.created { return $0.created > $1.created }
                if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                return $0.url.path < $1.url.path
            }
        }
    }

    static func individualEntry(at url: URL) -> IndividualBackupEntry? {
        if url.pathExtension == "macosdockerbackup" {
            guard let manifest = try? read(url), manifest.kind == "individual" else { return nil }
            let entries = manifest.hashes.keys.filter { $0.hasSuffix("/container.json") || $0.hasSuffix("/volume-name.txt") }
            guard entries.count == 1, let entry = entries.first else { return nil }
            return individualEntry(at: url.appendingPathComponent(entry).deletingLastPathComponent())
        }

        let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        let pickedArchive = isFile && url.pathExtension.lowercased() == "tar" ? url : nil
        let directory = pickedArchive == nil ? url : url.deletingLastPathComponent()
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        let archives = files.filter { file in
            guard file.pathExtension.lowercased() == "tar",
                  let values = try? file.resourceValues(forKeys: keys) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true
        }
        guard archives.count == 1, let archive = archives.first,
              pickedArchive == nil || pickedArchive?.lastPathComponent == archive.lastPathComponent else { return nil }
        let container = fm.fileExists(atPath: directory.appendingPathComponent("container.json").path)
        let volume = fm.fileExists(atPath: directory.appendingPathComponent("volume-name.txt").path) ||
            (!container && archive.lastPathComponent == "volume.tar")
        guard container != volume else { return nil }
        return IndividualBackupEntry(url: directory, archive: archive, isVolume: volume)
    }

    static func originalName(for entry: IndividualBackupEntry, knownVolumes: [String]) -> String {
        if !entry.isVolume {
            let config = entry.url.appendingPathComponent("container.json")
            guard let data = try? Data(contentsOf: config),
                  let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  let name = items.first?["Name"] as? String else { return "" }
            return String(name.drop(while: { $0 == "/" }))
        }

        let metadata = entry.url.appendingPathComponent("volume-name.txt")
        if let name = try? String(contentsOf: metadata, encoding: .utf8), !name.isEmpty {
            return name
        }

        let folderName = entry.url.lastPathComponent
        guard UUID(uuidString: String(folderName.suffix(36))) != nil else { return "" }
        let withoutID = String(folderName.dropLast(37))
        let timestamp = #"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}Z"#
        let pattern = withoutID.hasPrefix("volume-")
            ? "^volume-(.+)-" + timestamp + "$"
            : "^(?:manual|automatic-[0-9a-fA-F-]{36})-" + timestamp + "-volume-(.+)$"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: withoutID, range: NSRange(withoutID.startIndex..., in: withoutID)),
              let range = Range(match.range(at: 1), in: withoutID) else { return "" }
        let name = String(withoutID[range])
        if name.count < 60 { return name }
        let matches = Set(knownVolumes.filter { String($0.prefix(60)) == name })
        return matches.count == 1 ? matches.first ?? "" : ""
    }

    static func individualRetentionKey(for target: IndividualBackupTarget, planID: UUID?) -> String {
        if let planID { return planID.uuidString.lowercased() }
        return SHA256.hash(data: Data(target.id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func pruneIndividual(_ folder: URL, retentionKey: String, keep: Int, keeping latest: URL) throws {
        let fm = FileManager.default
        let legacyPrefix = "automatic-" + retentionKey + "-"
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey]
        let archives = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            .compactMap { url -> (url: URL, created: Date)? in
                guard url.lastPathComponent != latest.lastPathComponent,
                      let values = try? url.resourceValues(forKeys: keys),
                      values.isDirectory == true, values.isSymbolicLink != true,
                      individualEntry(at: url) != nil else { return nil }
                let storedKey: String?
                if url.pathExtension == "macosdockerbackup" {
                    storedKey = (try? read(url))?.retentionKey
                } else {
                    storedKey = try? String(contentsOf: url.appendingPathComponent(".backup-plan"), encoding: .utf8)
                }
                guard storedKey == retentionKey || (storedKey == nil && url.lastPathComponent.hasPrefix(legacyPrefix)) else { return nil }
                return (url, values.creationDate ?? .distantPast)
            }
            .sorted { $0.created > $1.created }
        for archive in archives.dropFirst(max(0, keep - 1)) {
            try fm.removeItem(at: archive.url)
        }
    }
    static func restore(_ source: URL) throws -> BackupManifest {
        try EngineRecovery.locked {
            let manifest = try read(source, verify: true)
            guard manifest.kind == nil else { throw AppFailure(message: String(localized: "Diese Sicherung enthält Volume-Archive. Bitte die TAR-Dateien über Volume importieren öffnen.")) }
            let fm = FileManager.default
            let staging = RuntimeSettings.directory.appendingPathComponent("backup-restore-" + UUID().uuidString)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for name in ["image", "data.raw"] { try fm.copyItem(at: source.appendingPathComponent(name), to: staging.appendingPathComponent(name)) }
            for (name, expected) in manifest.hashes where URL(fileURLWithPath: name).lastPathComponent != ".DS_Store" {
                guard try digest(staging.appendingPathComponent(name)) == expected else { throw CocoaError(.fileReadCorruptFile) }
            }
            var moved: [String] = []
            do {
                for name in ["image", "data.raw"] {
                    let current = RuntimeSettings.directory.appendingPathComponent(name)
                    if fm.fileExists(atPath: current.path) { try fm.moveItem(at: current, to: staging.appendingPathComponent("previous-" + name)) }
                    moved.append(name)
                    try fm.moveItem(at: staging.appendingPathComponent(name), to: current)
                }
            } catch {
                for name in moved.reversed() {
                    let current = RuntimeSettings.directory.appendingPathComponent(name)
                    try? fm.removeItem(at: current)
                    let previous = staging.appendingPathComponent("previous-" + name)
                    if fm.fileExists(atPath: previous.path) { try fm.moveItem(at: previous, to: current) }
                }
                throw error
            }
            return manifest
        }
    }
}
