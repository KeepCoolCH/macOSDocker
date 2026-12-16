import SwiftUI
import AppKit
import Virtualization
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var runtime: RuntimeManager
    @StateObject private var launcher = LaunchController()
    @State private var section = "Container"
    @State private var resourceSelection: Set<String> = []
    @State private var selectionAnchor: String?
    @State private var selectionCursor: String?
    @FocusState private var resourcesFocused: Bool
    @State private var containerBatchInProgress = false
    @State private var terminalSelection = ""
    @State private var creation: String?
    @State private var deletion: DeleteRequest?
    @State private var backupTarget: IndividualBackupTarget?
    @State private var renamingVolume: DockerVolume?
    @State private var renamingNetwork: DockerNetwork?
    private let resourceSections = ["Container", "Images", "Volumes", "Netzwerke"]
    private let toolSections = ["Builds", "Backups", "Mac-Freigaben", "Befehle", "Runtime"]

    private func sidebarItem(_ name: String) -> some View {
        Label {
            Text(AppText.sectionTitle(name))
        } icon: {
            if name == "Netzwerke" {
                NetworkSidebarIcon()
                    .stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: icon(name))
            }
        }.tag(name)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                Section(String(localized: "Ressourcen")) {
                    ForEach(resourceSections, id: \.self) { sidebarItem($0) }
                }
                Section(String(localized: "Werkzeuge")) {
                    ForEach(toolSections, id: \.self) { sidebarItem($0) }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("macOSDocker")
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    DashboardStatus(title: runtime.state, color: runtime.running ? .green : .secondary,
                                    working: runtime.busy || runtime.engineMaintenance || runtime.backupInProgress)
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text(verbatim: "Version " + version)
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(Self.developerCredit)
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    DashboardIcon(symbol: icon(section), color: sectionColor(section))
                    Text(AppText.sectionTitle(section)).font(.title2.weight(.semibold))
                    Spacer()
                    if runtime.running && resourceSections.contains(section) {
                        iconAction(String(localized: "Erstellen / herunterladen"), symbol: "plus") {
                            creation = section
                        }
                        iconAction(String(localized: "Aktualisieren"), symbol: "arrow.clockwise") {
                            runtime.perform { try await runtime.refresh() }
                        }
                    }
                }.padding(.horizontal, 20).padding(.vertical, 14)
                if !runtime.stopping && !runtime.forceStopping && !runtime.starting, let problem = runtime.synchronizationError {
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle")
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "Aktualisierung verzögert – automatischer Neuversuch läuft.")).font(.caption.bold())
                            Text(problem).font(.caption).textSelection(.enabled)
                        }
                    }.foregroundStyle(.orange).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.horizontal, 16).padding(.bottom, 10)
                }
                Divider()
                if section == "Runtime" { runtimeView }
                else if section == "Backups" { BackupView(controller: runtime.backups) }
                else if section == "Mac-Freigaben" { sharesView }
                else if section == "Befehle" { CommandEntryView(launcher: launcher) }
                else if !runtime.running {
                    emptyState(String(localized: "Runtime ist gestoppt"), systemImage: "server.rack", description: String(localized: "VM starten. Das mitgelieferte Linux-Image wird automatisch eingerichtet."))
                } else if section == "Builds" { BuildHistoryView() }
                else { resources }
            }
            .disabled(runtime.engineMaintenance && section != "Backups")
            .safeAreaInset(edge: .top, spacing: 0) { BackupActivityView(controller: runtime.backups) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle("macOSDocker")
            .navigationSplitViewColumnWidth(min: 480, ideal: 740, max: .infinity)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(String(localized: "Details / Ausgabe")).font(.headline)
                    Spacer()
                    Button(String(localized: "Ausgabe kopieren"), systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(section == "Befehle" ? launcher.output : runtime.details, forType: .string)
                    }
                    .labelStyle(.iconOnly)
                    .help(String(localized: "Ausgabe kopieren"))
                    .disabled((section == "Befehle" ? launcher.output : runtime.details).isEmpty)
                }.padding(.horizontal, 16).padding(.vertical, 13)
                Divider()
                if section != "Befehle", runtime.details.isEmpty, runtime.selectedContainerID == nil,
                   runtime.inventorySummary == nil, runtime.guestSummary == nil {
                    emptyState(String(localized: "Details / Ausgabe"), systemImage: "sidebar.right",
                               description: String(localized: "Objekt auswählen, um Details zu sehen."))
                } else {
                    GeometryReader { geometry in
                        let width = max(0, geometry.size.width - 32)
                        ScrollView(.vertical) {
                            VStack(alignment: .leading, spacing: 12) {
                                if section != "Befehle", let id = runtime.selectedContainerID {
                                    if runtime.containerDetailMode == .resources {
                                        ContainerMetricsView(containerID: id).id(id)
                                            .frame(width: width)
                                    } else if runtime.containerDetailMode == .summary {
                                        ContainerSummaryView(data: runtime.containerSummary)
                                            .frame(width: width)
                                    }
                                }
                                if section != "Befehle", let summary = runtime.inventorySummary {
                                    InventorySummaryView(summary: summary, containers: runtime.containers).frame(width: width)
                                }
                                if section != "Befehle", let data = runtime.guestSummary {
                                    GuestSummaryView(data: data).frame(width: width)
                                }
                                Text(section == "Befehle" ? launcher.output : runtime.details)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(12)
                                    .frame(width: width, alignment: .leading)
                                    .dashboardCard()
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .navigationSplitViewColumnWidth(min: 280, ideal: 390, max: 520)
        }
        .frame(minWidth: 1050, minHeight: 650)
        .toolbar { dashboardToolbar }
        .sheet(isPresented: Binding(get: { creation != nil }, set: { if !$0 { creation = nil } })) {
            CreateResourceView(kind: creation ?? "Container").environmentObject(runtime)
        }
        .sheet(item: $renamingNetwork) { network in
            NetworkRenameView(network: network).environmentObject(runtime)
        }
        .sheet(item: $backupTarget) { target in
            let plan = runtime.backups.preferences.individualPlans?[target.id] ??
                IndividualBackupPlan(kind: target.kind, reference: target.reference, name: target.name)
            IndividualBackupEditor(plan: plan, target: target, controller: runtime.backups)
        }
        .sheet(item: $renamingVolume) { volume in
            VolumeRenameView(volume: volume).environmentObject(runtime)
        }
        .alert(String(localized: "Aktion fehlgeschlagen"), isPresented: Binding(get: { runtime.error != nil }, set: { if !$0 { runtime.error = nil } })) {
            Button(String(localized: "OK")) { runtime.error = nil }
        } message: { Text(runtime.error ?? "") }
        .confirmationDialog(deletion?.title ?? String(localized: "Löschen?"), isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), titleVisibility: .visible) {
            Button(String(localized: "Löschen"), systemImage: "trash", role: .destructive) {
                guard let request = deletion else { return }
                switch request.target {
                case .containers(let ids): performContainerBatch(.delete, ids: ids)
                case .resources(let items): deleteResources(items)
                case .endpoint(let endpoint): runtime.perform { try await runtime.mutate("DELETE", endpoint) }
                }
            }
        } message: {
            if let message = deletion?.message { Text(message) }
        }
    }
    @ToolbarContentBuilder private var dashboardToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button(runtime.running ? String(localized: "Stoppen") : String(localized: "Starten"), systemImage: runtime.running ? "stop.fill" : "play.fill") {
                runtime.perform { if runtime.running { try await runtime.stop() } else { try await runtime.start() } }
            }
            .buttonStyle(.automatic)
            .disabled(runtime.busy || runtime.commandRunning || runtime.engineMaintenance)
            Button(String(localized: "VM neu starten"), systemImage: "arrow.clockwise") {
                runtime.perform { try await runtime.restart() }
            }
            .buttonStyle(.automatic)
            .disabled(!runtime.running || runtime.busy || runtime.commandRunning || runtime.engineMaintenance)
            .help(String(localized: "VM neu starten"))
        }
        ToolbarItem {
            ActionButtons(spacing: 6) {
                Button {
                    runtime.perform { try runtime.terminal() }
                } label: {
                    terminalToolbarLabel("Docker")
                }
                .accessibilityLabel(String(localized: "Docker-Terminal öffnen"))
                .disabled(!runtime.running || runtime.engineMaintenance)
                .help(String(localized: "Docker-Terminal öffnen"))
                Button {
                    runtime.perform { try runtime.openVMTerminal() }
                } label: {
                    terminalToolbarLabel("Linux VM")
                }
                .accessibilityLabel(String(localized: "Linux-VM-Terminal öffnen"))
                .disabled(!runtime.canQueryDocker || !runtime.vmTerminalAvailable)
                .help(runtime.running && !runtime.vmTerminalAvailable
                      ? String(localized: "Für diese App-Version bitte unter Runtime das Basisimage aktualisieren.")
                      : String(localized: "Linux-VM-Terminal öffnen"))
            }
            .buttonStyle(.automatic)
        }
    }

    private func terminalToolbarLabel(_ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "terminal")
            Text(verbatim: title).font(.callout)
        }
        .fixedSize()
    }

    @ViewBuilder private func portLinks(_ ports: [DockerPort], running: Bool) -> some View {
        ForEach(ports) { port in
            if port.browserCapable {
                Button { runtime.perform { try await runtime.openPort(port) } } label: {
                    Label(port.label, systemImage: "arrow.up.right.square")
                }
                .buttonStyle(DashboardHoverButtonStyle(base: BorderedButtonStyle())).controlSize(.mini).font(.caption2).disabled(!running)
                .help(String(localized: "Veröffentlichten Port auf der VM im Browser öffnen. Der Dienst muss HTTP oder HTTPS anbieten."))
                .contextMenu {
                    Button(String(localized: "Mit HTTP öffnen")) { runtime.perform { try await runtime.openPort(port, scheme: "http") } }
                    Button(String(localized: "Mit HTTPS öffnen")) { runtime.perform { try await runtime.openPort(port, scheme: "https") } }
                }
            } else {
                Button(port.label, action: {})
                    .buttonStyle(DashboardHoverButtonStyle(base: BorderedButtonStyle())).controlSize(.mini).font(.caption2)
                    .disabled(true)
                    .help(String(localized: "Dieser Port ist nur an die Loopback-Adresse der VM gebunden."))
            }
        }
    }

    private func icon(_ name: String) -> String {
        ["Backups": "externaldrive.badge.timemachine", "Builds": "hammer", "Container": "shippingbox", "Images": "square.stack.3d.up", "Volumes": "externaldrive", "Netzwerke": "network", "Mac-Freigaben": "folder", "Runtime": "server.rack", "Befehle": "terminal"][name] ?? "circle"
    }
    private func sectionColor(_ name: String) -> Color {
        switch name {
        case "Container": .blue
        case "Images": .indigo
        case "Volumes": .teal
        case "Netzwerke": .cyan
        case "Builds": .orange
        case "Backups": .green
        case "Mac-Freigaben": .blue
        case "Befehle": .purple
        default: .accentColor
        }
    }

    @ViewBuilder private var resources: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                switch section {
                case "Container": containerCards
                case "Images": imageCards
                case "Volumes": volumeCards
                case "Netzwerke": networkCards
                default: EmptyView()
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .focusable()
        .focused($resourcesFocused)
        .focusEffectDisabled()
        .onKeyPress(characters: CharacterSet(charactersIn: "aA")) { key in
            guard key.modifiers.contains(.command) else { return .ignored }
            resourceSelection = Set(resourceIDs)
            selectionAnchor = resourceIDs.first
            return .handled
        }
        .onKeyPress(.upArrow) { moveResourceSelection(by: -1, extend: NSEvent.modifierFlags.contains(.shift)) }
        .onKeyPress(.downArrow) { moveResourceSelection(by: 1, extend: NSEvent.modifierFlags.contains(.shift)) }
        .onChange(of: section) { _, _ in
            resourceSelection = []
            selectionAnchor = nil
            selectionCursor = nil
        }
        .onChange(of: resourceIDs) { _, ids in
            resourceSelection.formIntersection(ids)
        }
        .onChange(of: resourceSelection) { _, ids in
            if ids.count == 1, let id = ids.first { inspectResource(id) }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .topLeading) {
            if (section == "Container" && runtime.containers.isEmpty) || (section == "Images" && runtime.images.isEmpty) || (section == "Volumes" && runtime.volumes.isEmpty) {
                emptyState(String(localized: "Noch keine Objekte"), systemImage: icon(section), description: String(localized: "Über + erstellen oder Docker CLI / Compose verwenden."))
            }
        }
    }
    private var containerCards: some View {
        ForEach(runtime.containers) { item in
            let activity = runtime.containerActivities[item.id]
            let ports = DockerPort.publishedTCP(item.Ports ?? [])
            ContainerCardLayout {
                VStack(alignment: .leading, spacing: 4) {
                    resourceTitle(item.name, section: "Container")
                    Text(item.Image).font(.caption).foregroundStyle(.secondary)
                    if activity == nil { Text(item.Status).font(.caption) }
                }
                .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .trailing, spacing: 4) {
                    DashboardStatus(title: activity ?? AppText.containerState(item.State),
                                    color: activity != nil ? .accentColor : item.State == "running" ? .green : .secondary,
                                    working: activity != nil)
                    if !ports.isEmpty {
                        VStack(alignment: .trailing, spacing: 2) {
                            portLinks(ports, running: item.State == "running")
                        }
                    }
                }

                ActionButtons(spacing: 5) {
                    let running = item.State == "running"
                    iconAction(running ? String(localized: "Stop") : String(localized: "Start"),
                                    symbol: running ? "stop.fill" : "play.fill",
                                    tint: running ? .orange : .green) {
                        runtime.perform { try await runtime.mutate("POST", "/containers/\(item.id)/\(running ? "stop" : "start")") }
                    }
                    iconAction(String(localized: "Restart"), symbol: "arrow.clockwise") {
                        runtime.perform { try await runtime.mutate("POST", "/containers/\(item.id)/restart") }
                    }
                    iconAction(String(localized: "Logs"), symbol: "text.alignleft") {
                        runtime.perform { try await runtime.logs(item.id) }
                    }
                    iconAction(String(localized: "Terminal"), symbol: "terminal") {
                        runtime.perform { try runtime.terminal(item) }
                    }.disabled(!running)
                    iconAction(String(localized: "Details, Ports und Mounts"), symbol: "info.circle") {
                        runtime.perform { try await runtime.inspect("/containers/\(item.id)/json") }
                    }
                    iconAction(String(localized: "Ressourcenverbrauch"), symbol: "chart.xyaxis.line") {
                        runtime.perform { try await runtime.inspect("/containers/\(item.id)/stats?stream=false&one-shot=true") }
                    }
                    let target = IndividualBackupTarget(kind: .container, reference: item.id, name: item.name)
                    IndividualBackupButton(controller: runtime.backups, target: target) {
                        backupTarget = target
                    }
                    iconAction(String(localized: "Löschen …"), symbol: "trash", role: .destructive) {
                        confirmContainerDeletion([item.id])
                    }.disabled(runtime.busy)
                }.controlSize(.small).disabled(containerBatchInProgress || runtime.containerActivities[item.id] != nil)
            }
            .inventoryCard(selected: resourceSelection.contains(item.id), select: { selectResource(item.id, modifiers: $0) }) {
                containerSelectionMenu(contextIDs(for: item.id))
            }
        }
    }

    private var imageCards: some View {
        ForEach(runtime.images) { item in
            CompactInventoryRow {
                VStack(alignment: .leading, spacing: 2) {
                    resourceTitle(item.name, section: "Images")
                    let size = ByteCountFormatter.string(fromByteCount: item.Size, countStyle: .file)
                    containerUsage(runtime.containers.filter { $0.ImageID == item.id }, metadata: size)
                }
            } actions: {
                ActionButtons {
                    Button(String(localized: "Details"), systemImage: "info.circle") {
                        runtime.perform { try await runtime.inspect("/images/\(item.id)/json") }
                    }
                    .labelStyle(.iconOnly)
                    .help(String(localized: "Details"))
                    Button(role: .destructive) { deletion = DeleteRequest(title: String(localized: "Image \(item.name) löschen?"), endpoint: "/images/\(item.id)") } label: { DashboardTrashIcon() }.accessibilityLabel(String(localized: "Löschen …"))
                }.controlSize(.small)
            }
            .inventoryCard(selected: resourceSelection.contains(item.id), select: { selectResource(item.id, modifiers: $0) }) {
                resourceSelectionMenu(contextIDs(for: item.id))
            }
        }
    }

    private var volumeCards: some View {
        ForEach(runtime.volumes) { item in
            CompactInventoryRow {
                VStack(alignment: .leading, spacing: 2) {
                    resourceTitle(item.Name, section: "Volumes")
                    containerUsage(runtime.containers.filter { $0.usesVolume(item.Name) }, metadata: item.Driver)
                }
            } actions: {
                ActionButtons {
                    Button(String(localized: "Details / Nutzung"), systemImage: "info.circle") {
                        showVolumeDetails(item.Name)
                    }
                    .labelStyle(.iconOnly)
                    .help(String(localized: "Details / Nutzung"))
                    Button { renamingVolume = item } label: { Image(systemName: "pencil") }
                        .help(String(localized: "Volume umbenennen"))
                        .accessibilityLabel(String(localized: "Volume umbenennen"))
                        .disabled(runtime.busy || runtime.commandRunning || item.Driver != "local")
                    Button(String(localized: "Im Finder öffnen"), systemImage: "folder") {
                        runtime.perform { try await runtime.openVolumeInFinder(item.Name) }
                    }
                    .labelStyle(.iconOnly)
                    .help(String(localized: "Im Finder öffnen"))
                    .disabled(!runtime.running || runtime.volumeMountBusy || item.Driver != "local")
                    Button { runtime.toggleAutomaticVolume(item.Name) } label: {
                        Image(systemName: runtime.automaticallyMountsVolume(item.Name) ? "externaldrive.badge.checkmark" : "externaldrive.badge.plus")
                            .foregroundStyle(runtime.automaticallyMountsVolume(item.Name) ? Color.accentColor : Color.secondary)
                    }
                    .help(runtime.automaticVolumeErrors[item.Name] ?? String(localized: "Nach dem VM-Start automatisch per SMB einbinden"))
                    .accessibilityLabel(String(localized: "Nach dem VM-Start automatisch per SMB einbinden"))
                    .accessibilityValue(runtime.automaticallyMountsVolume(item.Name) ? String(localized: "Ein") : String(localized: "Aus"))
                    .disabled(runtime.busy || runtime.volumeMountBusy || item.Driver != "local")
                    let target = IndividualBackupTarget(kind: .volume, reference: item.Name, name: item.Name)
                    IndividualBackupButton(controller: runtime.backups, target: target) {
                        backupTarget = target
                    }
                    Button(role: .destructive) { deletion = DeleteRequest(title: String(localized: "Volume \(item.Name) und seine Daten endgültig löschen?"), endpoint: "/volumes/\(item.Name)") } label: { DashboardTrashIcon() }.accessibilityLabel(String(localized: "Löschen …"))
                }.controlSize(.small)
            }
            .inventoryCard(selected: resourceSelection.contains(item.id), select: { selectResource(item.id, modifiers: $0) }) {
                resourceSelectionMenu(contextIDs(for: item.id))
            }
        }
    }

    private var orderedNetworks: [DockerNetwork] {
        DockerNetwork.builtInNames.compactMap { name in runtime.networks.first { $0.Name == name } }
            + runtime.networks.filter { !$0.isBuiltIn }
    }

    private var networkCards: some View {
        ForEach(orderedNetworks) { item in
            CompactInventoryRow {
                VStack(alignment: .leading, spacing: 2) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            resourceTitle(item.Name, section: "Netzwerke")
                            Text(item.Driver).font(.caption).foregroundStyle(.secondary)
                        }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 2) {
                            resourceTitle(item.Name, section: "Netzwerke")
                            Text(item.Driver).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if item.Driver == "macvlan" && !runtime.networkAvailable(item) {
                        Text(runtime.macvlanUnavailableReason).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(runtime.networkAvailable(item) ? Color.primary : Color.secondary)
            } actions: {
                ActionButtons {
                    Button(String(localized: "Subnetze / Container"), systemImage: "info.circle") {
                        runtime.perform { try await runtime.inspect("/networks/\(item.id)") }
                    }
                    .labelStyle(.iconOnly)
                    .help(String(localized: "Subnetze / Container"))
                    Button { renamingNetwork = item } label: { Image(systemName: "pencil") }
                        .help(String(localized: "Netzwerk umbenennen"))
                        .accessibilityLabel(String(localized: "Netzwerk umbenennen"))
                        .disabled(!runtime.networkAvailable(item) || runtime.busy || runtime.commandRunning || item.isBuiltIn || !["bridge", "macvlan", "ipvlan"].contains(item.Driver))
                    Button(role: .destructive) { deletion = DeleteRequest(title: String(localized: "Netzwerk \(item.Name) löschen?"), endpoint: "/networks/\(item.id)") } label: { DashboardTrashIcon() }.accessibilityLabel(String(localized: "Löschen …"))
                        .disabled(item.isBuiltIn)
                        .help(item.isBuiltIn ? String(localized: "Docker-Standardnetzwerke können nicht gelöscht werden.") : String(localized: "Löschen …"))
                }.controlSize(.small)
            }
            .inventoryCard(selected: resourceSelection.contains(item.id), select: { selectResource(item.id, modifiers: $0) }) {
                resourceSelectionMenu(contextIDs(for: item.id))
            }
        }
    }

    private var resourceIDs: [String] {
        switch section {
        case "Container": runtime.containers.map(\.id)
        case "Images": runtime.images.map(\.id)
        case "Volumes": runtime.volumes.map(\.id)
        case "Netzwerke": orderedNetworks.map(\.id)
        default: []
        }
    }

    private func selectResource(_ id: String, modifiers: EventModifiers) {
        resourcesFocused = true
        if modifiers.contains(.shift), let range = resourceRange(to: id) {
            if modifiers.contains(.command) { resourceSelection.formUnion(range) }
            else { resourceSelection = range }
        } else {
            if modifiers.contains(.command) {
                if resourceSelection.remove(id) == nil { resourceSelection.insert(id) }
            } else {
                resourceSelection = [id]
            }
            selectionAnchor = id
        }
        selectionCursor = id
    }

    private func resourceRange(to id: String) -> Set<String>? {
        let ids = resourceIDs
        guard let anchor = selectionAnchor, let start = ids.firstIndex(of: anchor),
              let end = ids.firstIndex(of: id) else { return nil }
        return Set(ids[min(start, end)...max(start, end)])
    }

    private func moveResourceSelection(by offset: Int, extend: Bool) -> KeyPress.Result {
        let ids = resourceIDs
        guard !ids.isEmpty else { return .ignored }
        let index = selectionCursor.flatMap { ids.firstIndex(of: $0) }
        let next = ids[index.map { min(max($0 + offset, 0), ids.count - 1) } ?? (offset > 0 ? 0 : ids.count - 1)]
        if extend, let range = resourceRange(to: next) {
            resourceSelection = range
        } else {
            resourceSelection = [next]
            selectionAnchor = next
        }
        selectionCursor = next
        return .handled
    }

    private func contextIDs(for id: String) -> Set<String> {
        resourceSelection.contains(id) ? resourceSelection : [id]
    }

    private func inspectResource(_ id: String) {
        guard resourceIDs.contains(id) else { return }
        switch section {
        case "Container": runtime.perform { try await runtime.inspect("/containers/\(id)/json") }
        case "Images": runtime.perform { try await runtime.inspect("/images/\(id)/json") }
        case "Volumes": showVolumeDetails(id)
        case "Netzwerke": runtime.perform { try await runtime.inspect("/networks/\(id)") }
        default: break
        }
    }

    @ViewBuilder private func resourceSelectionMenu(_ ids: Set<String>) -> some View {
        if ids.count == 1, let id = ids.first {
            Button(String(localized: "Details"), systemImage: "info.circle") { inspectResource(id) }
            if section == "Volumes", let volume = runtime.volumes.first(where: { $0.id == id }), volume.Driver == "local" {
                Button(String(localized: "Im Finder öffnen"), systemImage: "folder") {
                    runtime.perform { try await runtime.openVolumeInFinder(volume.Name) }
                }.disabled(runtime.volumeMountBusy)
                Button(String(localized: "Volume umbenennen"), systemImage: "pencil") { renamingVolume = volume }
                    .disabled(runtime.busy || runtime.commandRunning)
            }
            if section == "Netzwerke", let network = runtime.networks.first(where: { $0.id == id }),
               !network.isBuiltIn, ["bridge", "macvlan", "ipvlan"].contains(network.Driver) {
                Button(String(localized: "Netzwerk umbenennen"), systemImage: "pencil") { renamingNetwork = network }
                    .disabled(!runtime.networkAvailable(network) || runtime.busy || runtime.commandRunning)
            }
            Divider()
        }
        Button(String(localized: "Löschen …"), systemImage: "trash", role: .destructive) {
            confirmResourceDeletion(ids)
        }.disabled(!runtime.canQueryDocker || runtime.busy || containerBatchInProgress || deletableResources(ids).isEmpty)
    }

    private func deletableResources(_ ids: Set<String>) -> [ResourceDeletion] {
        switch section {
        case "Images":
            runtime.images.filter { ids.contains($0.id) }
                .map { ResourceDeletion(name: $0.name, endpoint: "/images/\($0.id)") }
        case "Volumes":
            runtime.volumes.filter { ids.contains($0.id) }
                .map { ResourceDeletion(name: $0.Name, endpoint: "/volumes/\($0.id)") }
        case "Netzwerke":
            runtime.networks.filter { ids.contains($0.id) && !$0.isBuiltIn }
                .map { ResourceDeletion(name: $0.Name, endpoint: "/networks/\($0.id)") }
        default: []
        }
    }

    private func confirmResourceDeletion(_ ids: Set<String>) {
        let items = deletableResources(ids)
        guard !items.isEmpty else { return }
        let title = section == "Volumes" ? String(localized: "Ausgewählte Volumes und ihre Daten endgültig löschen?") :
            String(localized: "Ausgewählte Objekte löschen?")
        deletion = DeleteRequest(title: title, target: .resources(items), message: items.map(\.name).joined(separator: "\n"))
    }

    private func deleteResources(_ items: [ResourceDeletion]) {
        guard runtime.canQueryDocker, !runtime.busy, !containerBatchInProgress else { return }
        containerBatchInProgress = true
        runtime.perform {
            defer { containerBatchInProgress = false }
            var failures: [String] = []
            for item in items {
                do { try await runtime.mutate("DELETE", item.endpoint) }
                catch is CancellationError { throw CancellationError() }
                catch { failures.append(item.name + ": " + error.localizedDescription) }
            }
            if !failures.isEmpty { throw AppFailure(message: failures.joined(separator: "\n")) }
        }
    }

    private func resourceTitle(_ title: String, section: String) -> some View {
        Label {
            Text(verbatim: title.map(String.init).joined(separator: "\u{200B}"))
                .font(.headline)
                .accessibilityLabel(Text(verbatim: title))
        } icon: {
            Image(systemName: icon(section)).foregroundStyle(sectionColor(section))
        }
    }

    private func iconAction(_ title: String, symbol: String, tint: Color? = nil, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .foregroundStyle(tint ?? (role == .destructive ? .red : .primary))
                .frame(width: 22, height: 17)
        }
        .help(title)
        .accessibilityLabel(title)
    }

    private func batchTargets(_ action: ContainerBatchAction, ids: Set<String>) -> [DockerContainer] {
        guard runtime.canQueryDocker, !runtime.busy, !containerBatchInProgress else { return [] }
        return runtime.containers.filter { item in
            ids.contains(item.id) && runtime.containerActivities[item.id] == nil && action.applies(to: item.State)
        }
    }

    @ViewBuilder private func containerSelectionMenu(_ ids: Set<String>) -> some View {
        Button(String(localized: "Start"), systemImage: "play.fill") { performContainerBatch(.start, ids: ids) }
            .disabled(batchTargets(.start, ids: ids).isEmpty)
        Button(String(localized: "Stop"), systemImage: "stop.fill") { performContainerBatch(.stop, ids: ids) }
            .disabled(batchTargets(.stop, ids: ids).isEmpty)
        Button(String(localized: "Restart"), systemImage: "arrow.clockwise") { performContainerBatch(.restart, ids: ids) }
            .disabled(batchTargets(.restart, ids: ids).isEmpty)
        Divider()
        Button(String(localized: "Löschen …"), systemImage: "trash", role: .destructive) { confirmContainerDeletion(ids) }
            .disabled(batchTargets(.delete, ids: ids).isEmpty)
    }

    private func confirmContainerDeletion(_ ids: Set<String>) {
        let targets = batchTargets(.delete, ids: ids)
        guard !targets.isEmpty else { return }
        if targets.count == 1, let item = targets.first {
            deletion = DeleteRequest(title: String(localized: "Container \(item.name) löschen? Falls er läuft, wird er zuerst gestoppt."),
                                     target: .containers([item.id]))
        } else {
            deletion = DeleteRequest(title: String(localized: "Ausgewählte Container löschen?"),
                                     target: .containers(Set(targets.map(\.id))),
                                     message: String(localized: "Laufende Container werden zuerst gestoppt.") + "\n\n" + targets.map(\.name).joined(separator: "\n"))
        }
    }

    private func performContainerBatch(_ action: ContainerBatchAction, ids: Set<String>) {
        let targets = batchTargets(action, ids: ids)
        guard !targets.isEmpty else { return }
        containerBatchInProgress = true
        runtime.perform {
            defer { containerBatchInProgress = false }
            var failures: [String] = []
            for item in targets {
                do {
                    if action == .delete {
                        try await runtime.deleteContainer(item.id)
                    } else {
                        if item.State == "paused" {
                            try await runtime.mutate("POST", "/containers/\(item.id)/unpause")
                        }
                        try await runtime.mutate("POST", "/containers/\(item.id)/\(action.rawValue)")
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if targets.count == 1 { throw error }
                    failures.append(item.name + ": " + error.localizedDescription)
                }
            }
            if !failures.isEmpty { throw AppFailure(message: failures.joined(separator: "\n")) }
        }
    }

    private func containerUsage(_ containers: [DockerContainer], metadata: String) -> some View {
        let names = containers.map(\.name).sorted().joined(separator: ", ")
        let title = String(localized: "Verwendende Container")
        let label = metadata + " · " + title + ": " + (names.isEmpty ? "—" : names)
        return Text(label).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).help(label)
    }

    private func showVolumeDetails(_ name: String) {
        runtime.perform {
            let volume = try await runtime.api.request("GET", "/volumes/\(name)")
            let filter = try JSONSerialization.data(withJSONObject: ["volume": [name]])
            let encoded = String(decoding: filter, as: UTF8.self).addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            let users = try await runtime.api.request("GET", "/containers/json?all=1&filters=\(encoded)")
            runtime.details = prettyJSON(volume) + String(localized: "\n\nVerwendende Container:\n") + prettyJSON(users)
            runtime.inventorySummary = InventorySummary(section: "Volumes", data: volume)
        }
    }
    private func emptyState(_ title: String, systemImage: String, description: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(description)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sharesView: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    Text(String(localized: "Freigegebene Mac-Ordner verwenden freie Pfade im VM-Verzeichnisbaum. Konfliktpfade liegen unter /macos. Der tatsächliche VM-Pfad wird nach dem Start angezeigt. Änderungen an bestehenden Freigaben bitte bei gestoppter VM vornehmen."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Group {
                        Toggle(String(localized: "/Users automatisch freigeben"), isOn: Binding(get: { runtime.settings.automaticallyShareUsersPaths }, set: { runtime.setAutomaticMacPaths($0, root: "/Users") }))
                        Toggle(String(localized: "/Volumes automatisch freigeben"), isOn: Binding(get: { runtime.settings.automaticallyShareVolumesPaths }, set: { runtime.setAutomaticMacPaths($0, root: "/Volumes") }))
                    }
                    .toggleStyle(.switch)
                    .disabled(runtime.running || runtime.busy || runtime.engineMaintenance)
                    Text(String(localized: "Die Automatik gilt getrennt für /Users und /Volumes. Im jeweils deaktivierten Bereich sind nur manuelle Freigaben erlaubt. Automatisch hinzugefügte Freigaben dieses Bereichs werden beim Deaktivieren entfernt. Zum Umschalten die VM stoppen. Vorhandene Freigaben aus älteren Versionen bleiben als manuelle Freigaben erhalten.") + " " + String(localized: "Freie Pfade werden direkt im VM-Root eingebunden. Bei Konflikten mit Linux-Systemordnern oder vorhandenen VM-Pfaden wird /macos vorangestellt, zum Beispiel /macos/var."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if runtime.running && !runtime.automaticMacBindsAvailable {
                        Text(String(localized: "Für automatische Mac-Bind-Mounts aus allen Docker-Tools bitte unter Runtime das Basisimage aktualisieren."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button(String(localized: "Mac-Ordner hinzufügen …"), systemImage: "folder.badge.plus") { runtime.addShare() }
                        .disabled(runtime.busy)
                }
                ForEach($runtime.settings.shares) { $share in
                    Section {
                        VStack(alignment: .leading) {
                            Text(share.path).textSelection(.enabled)
                            if let mount = runtime.shareMounts[share.path] { Text(String(localized: "VM-Pfad: ") + mount).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                            if !runtime.shareExists(share) { Text(String(localized: "Ordner fehlt")).font(.caption).foregroundStyle(.orange) }
                            if share.automatic == true { Text(String(localized: "Automatisch hinzugefügt")).font(.caption).foregroundStyle(.secondary) }
                            HStack {
                                Toggle(String(localized: "Nur lesen"), isOn: $share.readOnly).disabled(runtime.running || runtime.busy).onChange(of: share.readOnly) { runtime.applyShares() }
                                Spacer()
                                ActionButtons {
                                    Button(String(localized: "Im Finder öffnen"), systemImage: "folder") {
                                        NSWorkspace.shared.open(URL(fileURLWithPath: share.path))
                                    }
                                    .labelStyle(.iconOnly)
                                    .help(String(localized: "Im Finder öffnen"))
                                    Button(role: .destructive) {
                                        runtime.settings.shares.removeAll { $0.id == share.id }
                                        runtime.applyShares()
                                    } label: { DashboardTrashIcon() }
                                    .help(String(localized: "Entfernen"))
                                    .accessibilityLabel(String(localized: "Entfernen"))
                                    .disabled(runtime.running || runtime.busy)
                                }
                            }
                        }.padding(.vertical, 6)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
    private func engineConfirmation(_ title: String, _ message: String, action: @escaping @MainActor () async throws -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "Abbrechen"))
        alert.addButton(withTitle: String(localized: "Fortfahren"))
        if alert.runModal() == .alertSecondButtonReturn { runtime.perform(action) }
    }

    private static var developerCredit: AttributedString {
        var credit = AttributedString("Developed by Kevin Tobler - ")
        var website = AttributedString("www.kevintobler.ch")
        website.link = URL(string: "https://kevintobler.ch")
        credit.append(website)
        return credit
    }

    private var runtimeView: some View {
        Form {
            Section(String(localized: "App")) {
                LaunchAtLoginSettings()
                AppUpdateSettings()
                Button(String(localized: "App-Datenordner im Finder öffnen")) {
                    do {
                        try FileManager.default.createDirectory(at: RuntimeSettings.directory, withIntermediateDirectories: true)
                        guard NSWorkspace.shared.open(RuntimeSettings.directory) else { throw AppFailure(message: String(localized: "Der App-Datenordner konnte nicht geöffnet werden.")) }
                    } catch { runtime.error = error.localizedDescription }
                }
            }
            Section(String(localized: "Linux-VM")) {
                LabeledContent(String(localized: "Status"), value: runtime.state)
                Stepper(String(localized: "CPU-Kerne: \(runtime.settings.cpus)"), value: $runtime.settings.cpus, in: 1...runtime.maximumCPUCount).disabled(runtime.running || runtime.busy)
                Stepper(String(localized: "Arbeitsspeicher: \(runtime.settings.memoryGiB) GiB"), value: $runtime.settings.memoryGiB, in: 1...runtime.maximumMemoryGiB).disabled(runtime.running || runtime.busy)
                Stepper(String(localized: "Datendisk bei Ersterstellung: \(runtime.settings.dataGiB) GiB"), value: $runtime.settings.dataGiB, in: 8...1024, step: 8).disabled(runtime.running || runtime.busy)
                Button(String(localized: "Basisimage aktualisieren …")) {
                    engineConfirmation(
                        String(localized: "Basisimage aktualisieren?"),
                        String(localized: "Übernimmt das Basisimage aus dieser App. Die VM wird bei Bedarf gestoppt und vorher gesichert. Container, Images, Docker-Volumes und Mac-Freigaben bleiben erhalten. Eigene Änderungen am Linux-System werden ersetzt. Eine zuvor laufende VM wird danach wieder gestartet. Nach einem Docker-Upgrade können ältere Engine-Versionen die Docker-Daten möglicherweise nicht lesen; dafür die vollständige Sicherung vor dem Update verwenden.")) {
                            try await runtime.updateBaseImage()
                        }
                }.disabled(runtime.busy || runtime.commandRunning || runtime.engineMaintenance || runtime.starting || runtime.forceStopping)
                if runtime.baseImageUpdating { ProgressView() }
                if !runtime.baseImageStatus.isEmpty {
                    Text(runtime.baseImageStatus).font(.caption).textSelection(.enabled)
                }
                Text(String(localized: "Das Basisimage wird bei der Ersteinrichtung und bei jeder neuen App-Version vor dem VM-Start übernommen. Vorhandene VM-Daten werden vorher gesichert. Dabei wird auch die enthaltene Docker-Version übernommen. Eigene Änderungen am Linux-System werden ersetzt.")).font(.caption).foregroundStyle(.secondary)
                Button(String(localized: "Hart stoppen …"), role: .destructive) {
                    let alert = NSAlert(); alert.messageText = String(localized: "VM hart stoppen?"); alert.informativeText = String(localized: "Ungespeicherte Daten können verloren gehen."); alert.addButton(withTitle: String(localized: "Abbrechen")); alert.addButton(withTitle: String(localized: "Hart stoppen"))
                    if alert.runModal() == .alertSecondButtonReturn { runtime.perform { try await runtime.forceStop() } }
                }.disabled(!runtime.canForceStop)
            }
            Section(String(localized: "Docker Engine")) {
                LabeledContent(String(localized: "Installierte Version"), value: runtime.engineVersion)
                Button(String(localized: "Nach Docker-Updates suchen")) {
                    runtime.perform { try await runtime.checkEngineUpdate() }
                }.disabled(!runtime.running || runtime.busy || runtime.commandRunning)
                Button(String(localized: "Docker Engine aktualisieren …")) {
                    engineConfirmation(
                        String(localized: "Docker Engine aktualisieren?"),
                        String(localized: "Die VM wird für eine Sicherung beider Datenträger gestoppt. Danach werden Docker-Pakete aus dem Alpine-Repository aktualisiert und zuvor laufende Container gestartet. Die Sicherung benötigt zusätzlichen Speicher, sobald Daten verändert werden.")) {
                            try await runtime.updateEngine()
                        }
                }.disabled(!runtime.running || runtime.busy || runtime.commandRunning || !runtime.engineUpdateAvailable)
                Button(String(localized: "Auf den Stand vor dem Update zurücksetzen …")) {
                    engineConfirmation(
                        String(localized: "System und Docker-Daten zurücksetzen?"),
                        String(localized: "Die VM wird gestoppt. Systemdisk und Docker-Datendisk werden auf den Sicherungsstand zurückgesetzt. Spätere Änderungen an Containern, Images und Volumes sind danach nicht im aktiven Stand enthalten. Mac-Freigaben werden nicht zurückgesetzt.")) {
                            try await runtime.restoreEngineBackup()
                        }
                }.disabled(runtime.busy || runtime.commandRunning || !runtime.engineRecoveryAvailable)
                if runtime.engineMaintenance && !runtime.baseImageUpdating { ProgressView() }
                if !runtime.engineUpdateStatus.isEmpty {
                    Text(runtime.engineUpdateStatus).font(.caption).textSelection(.enabled)
                }
            }
            Section(String(localized: "Netzwerk")) {
                if runtime.nativeBridgeEnabled {
                Picker(String(localized: "Anbindung"), selection: $runtime.settings.bridgeID) {
                    Text(String(localized: "NAT – VM-Netzwerk mit Portweiterleitung")).tag("")
                    ForEach(runtime.interfaces, id: \.identifier) { interface in Text(String(localized: "Bridge: \(interface.localizedDisplayName ?? interface.identifier)")).tag(interface.identifier) }
                }.disabled(runtime.running || runtime.busy)
                Picker(String(localized: "IPv4-Konfiguration"), selection: Binding(
                    get: { runtime.effectiveNetworkConfiguration.ipv4ConfigurationMode },
                    set: { mode in
                        guard !runtime.effectiveBridgeID.isEmpty, !runtime.running, !runtime.busy else { return }
                        runtime.settings.networkConfiguration.ipv4ConfigurationMode = mode
                    }
                )) {
                    ForEach(VMIPv4Mode.allCases) { mode in Text(mode.title).tag(mode) }
                }.disabled(runtime.effectiveBridgeID.isEmpty || runtime.running || runtime.busy)
                .onChange(of: runtime.settings.networkConfiguration.ipv4ConfigurationMode) { _, _ in
                    if !runtime.running && !runtime.busy { runtime.settings.networkConfiguration.suggestIPv4Gateway() }
                }
                if !runtime.effectiveNetworkConfiguration.automatic {
                    TextField(String(localized: "IPv4-Adresse"), text: $runtime.settings.networkConfiguration.address, prompt: Text(String(localized: "z. B. 192.168.1.50")))
                        .disabled(runtime.running || runtime.busy)
                        .onChange(of: runtime.settings.networkConfiguration.address) { _, _ in
                            if !runtime.running && !runtime.busy { runtime.settings.networkConfiguration.suggestIPv4Gateway() }
                        }
                    Stepper(String(localized: "IPv4-Präfix: /\(runtime.settings.networkConfiguration.prefix)"), value: $runtime.settings.networkConfiguration.prefix, in: 1...30).disabled(runtime.running || runtime.busy)
                    TextField(String(localized: "IPv4-Gateway (optional)"), text: $runtime.settings.networkConfiguration.gateway, prompt: Text(String(localized: "z. B. 192.168.1.1"))).disabled(runtime.running || runtime.busy)
                    TextField(String(localized: "IPv4-DNS (optional)"), text: $runtime.settings.networkConfiguration.dns, prompt: Text(String(localized: "IPv4-Adressen, durch Komma getrennt"))).disabled(runtime.running || runtime.busy)
                    Text(String(localized: "Eine freie Adresse im Netz des Adapters wählen. Ein Gateway wird für IPv4-Ziele außerhalb des Subnetzes benötigt. Leeres DNS übernimmt die beim Start erhaltenen DNS-Server.")).font(.caption).foregroundStyle(.secondary)
                }
                } else {
                    LabeledContent(String(localized: "Anbindung")) {
                        Text(String(localized: "NAT – VM-Netzwerk mit Portweiterleitung"))
                    }
                    Text(String(localized: "Bridge ist bis zur Freigabe der Apple-Netzwerkberechtigung deaktiviert. Die VM verwendet NAT und DHCP.")).font(.caption).foregroundStyle(.secondary)
                }
                Toggle(String(localized: "IPv6 für neue Container und Netzwerke"), isOn: Binding(
                    get: { runtime.settings.createsIPv6Containers },
                    set: { enabled in
                        runtime.settings.createsIPv6Containers = enabled
                        if enabled && runtime.settings.networkConfiguration.ipv6Configuration.mode == .disabled {
                            runtime.settings.networkConfiguration.ipv6Configuration.mode = .automatic
                        }
                    }
                )).toggleStyle(.switch).controlSize(.small).disabled(runtime.running || runtime.busy)
                if runtime.settings.createsIPv6Containers {
                    Picker(String(localized: "IPv6-Konfiguration"), selection: Binding(
                        get: { runtime.effectiveNetworkConfiguration.ipv6Configuration.mode },
                        set: { runtime.settings.networkConfiguration.ipv6Configuration.mode = $0 }
                    )) {
                        ForEach([VMIPv6Mode.automatic, .manual]) { mode in Text(mode.title).tag(mode) }
                    }.disabled(runtime.running || runtime.busy || runtime.effectiveBridgeID.isEmpty)
                    if !runtime.effectiveBridgeID.isEmpty && runtime.settings.networkConfiguration.ipv6Configuration.mode == .manual {
                        TextField(String(localized: "IPv6-Adresse"), text: $runtime.settings.networkConfiguration.ipv6Configuration.address).disabled(runtime.running || runtime.busy)
                        Stepper(String(localized: "IPv6-Präfix: /\(runtime.settings.networkConfiguration.ipv6Configuration.prefix)"), value: $runtime.settings.networkConfiguration.ipv6Configuration.prefix, in: 1...128).disabled(runtime.running || runtime.busy)
                        TextField(String(localized: "IPv6-Gateway (optional)"), text: $runtime.settings.networkConfiguration.ipv6Configuration.gateway).disabled(runtime.running || runtime.busy)
                        TextField(String(localized: "IPv6-DNS (optional)"), text: $runtime.settings.networkConfiguration.ipv6Configuration.dns).disabled(runtime.running || runtime.busy)
                    }
                    Text(String(localized: "IPv6 kann bei manchen Containern Verbindungsprobleme verursachen.")).font(.caption).foregroundStyle(.orange)
                }
                Text(String(localized: "Die Auswahl gilt nur für neue Container und Netzwerke. Bestehende werden nicht umgestellt. IPv6 benötigt ein geeignetes Netzwerk; Host-Netzwerke teilen die VM-Anbindung. Beim Deaktivieren bleiben bestehende IPv6-Verbindungen erhalten.")).font(.caption).foregroundStyle(.secondary)
                if runtime.effectiveBridgeID.isEmpty {
                    LabeledContent(String(localized: "Mac-IPv4")) { Text(runtime.macIPAddress ?? String(localized: "Nicht verfügbar")).textSelection(.enabled) }
                    if !runtime.macIPv6Addresses.isEmpty { LabeledContent(String(localized: "Mac-IPv6")) { Text(runtime.macIPv6Addresses.joined(separator: ", ")).textSelection(.enabled) } }
                }
                TextField(String(localized: "VM-MAC-Adresse"), text: Binding(
                    get: { runtime.settings.customVMMACAddress ?? "" },
                    set: { runtime.settings.customVMMACAddress = $0.isEmpty ? nil : $0 }
                ), prompt: Text(runtime.automaticMACAddress ?? String(localized: "Automatisch")))
                .disabled(runtime.running || runtime.busy)
                Text(String(localized: "Leer lassen für die automatische MAC-Adresse. Änderungen gelten ab dem nächsten VM-Start.")).font(.caption).foregroundStyle(.secondary)
                LabeledContent(String(localized: "Zugewiesene VM-IP")) { Text(runtime.assignedIP).textSelection(.enabled) }
                if runtime.running { Text(String(localized: "VM stoppen, um die Anbindung zu ändern.")).font(.caption).foregroundStyle(.secondary) }
                Text(runtime.effectiveBridgeID.isEmpty
                    ? String(localized: "Privates VM-Netzwerk über Virtualization.framework. Veröffentlichte TCP-Ports sind über die verfügbaren IPv4-Adressen des Macs erreichbar, sofern die Ports dort frei sind. Die VM-IP bleibt direkt erreichbar. Die ursprüngliche Client-IP bleibt bei der TCP-Weiterleitung nicht erhalten.")
                    : String(localized: "Direkte Bridge über Virtualization.framework. Die VM erhält eine eigene LAN-IP. Veröffentlichte Ports sind über die VM-IP erreichbar. Für diese Verbindung ist kein Netzwerkhelfer erforderlich.")).font(.caption).foregroundStyle(.secondary)
            }
            Section(String(localized: "Werkzeuge")) {
                if let last = runtime.lastSynchronization {
                    LabeledContent(String(localized: "Letzte vollständige Aktualisierung")) { Text(last, style: .time) }
                }
                LabeledContent(String(localized: "Docker-Socket")) { Text(runtime.dockerPath).font(.caption).textSelection(.enabled) }
                Button(String(localized: "Gaststatus und IP-Adressen")) { runtime.perform { try await runtime.inspectGuest() } }.disabled(!runtime.running)
                Button(String(localized: "VM-Konsole anzeigen")) { runtime.details = (try? String(contentsOf: RuntimeSettings.directory.appendingPathComponent("console.log"), encoding: .utf8)) ?? String(localized: "Noch keine Konsole vorhanden.") }
                Picker(String(localized: "Terminal-Standard"), selection: $terminalSelection) {
                    Text("—").tag("")
                    ForEach(runtime.terminalContexts, id: \.self) { name in
                        Text(name == "desktop-linux" ? "Docker Desktop" : (name == "orbstack" ? "OrbStack" : (name == "macosdocker" ? "macOSDocker" : name))).tag(name)
                    }
                }
                ActionButtons {
                    Button(String(localized: "Als Terminal-Standard verwenden")) {
                        runtime.perform { try await runtime.selectTerminalContext(terminalSelection) }
                    }.disabled(terminalSelection.isEmpty || runtime.commandRunning || runtime.busy)
                    Button(String(localized: "Aktualisieren")) {
                        runtime.perform { try await runtime.loadTerminalContexts(); terminalSelection = runtime.terminalContext }
                    }
                }
                Text(runtime.terminalStatus).font(.caption).foregroundStyle(.secondary)
                Text(String(localized: "Installierte Docker-Contexts werden angeboten. Die gewählte Runtime muss laufen. Neue Terminals verwenden die Auswahl; DOCKER_HOST, DOCKER_CONTEXT oder DOCKER_CONFIG können sie überschreiben. Die App verwaltet weiterhin ihre eigene VM.")).font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
            .task {
                do { try await runtime.loadTerminalContexts(); terminalSelection = runtime.terminalContext }
                catch { runtime.terminalStatus = error.localizedDescription }
            }
    }
}

private enum ContainerBatchAction: String {
    case start, stop, restart, delete

    func applies(to state: String) -> Bool {
        switch self {
        case .start: ["created", "exited"].contains(state)
        case .stop: ["running", "paused", "restarting"].contains(state)
        case .restart: ["created", "exited", "running", "paused", "restarting"].contains(state)
        case .delete: state != "removing"
        }
    }
}

private struct ResourceDeletion {
    let name: String
    let endpoint: String
}

private struct DeleteRequest {
    enum Target {
        case containers(Set<String>)
        case resources([ResourceDeletion])
        case endpoint(String)
    }

    let title: String
    let target: Target
    var message: String? = nil

    init(title: String, target: Target, message: String? = nil) {
        self.title = title
        self.target = target
        self.message = message
    }

    init(title: String, endpoint: String) {
        self.init(title: title, target: .endpoint(endpoint))
    }
}

struct CreateResourceView: View {
    let kind: String
    @EnvironmentObject var runtime: RuntimeManager
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var image = "nginx:alpine"
    @State private var hostPort = "8080"
    @State private var containerPort = "80"
    @State private var network = "bridge"
    @State private var shareID = ""
    @State private var volumeName = ""
    @State private var networkCreation = NetworkCreation()
    @State private var target = "/usr/share/nginx/html"
    @State private var readOnly = true
    @State private var working = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(AppText.creationTitle(kind)).font(.title2.bold())
            Form {
                if kind != "Images" { TextField(String(localized: "Name"), text: $name) }
                if kind == "Images" || kind == "Container" { TextField(String(localized: "Image"), text: $image) }
                if kind == "Container" {
                    TextField(String(localized: "VM-Port (leer = keiner)"), text: $hostPort)
                    TextField(String(localized: "Container-Port TCP"), text: $containerPort)
                    Picker(String(localized: "Netzwerk"), selection: $network) { ForEach(runtime.networks) { item in Text(item.Name).tag(item.Name).disabled(!runtime.networkAvailable(item)) } }
                    Picker(String(localized: "Mac-Ordner"), selection: $shareID) { Text(String(localized: "Keiner")).tag(""); ForEach(runtime.settings.shares) { Text($0.path).tag($0.id.uuidString) } }.disabled(!volumeName.isEmpty)
                    Picker(String(localized: "Docker-Volume"), selection: $volumeName) { Text(String(localized: "Keines")).tag(""); ForEach(runtime.volumes) { Text($0.Name).tag($0.Name) } }.disabled(!shareID.isEmpty)
                    if !shareID.isEmpty || !volumeName.isEmpty { TextField(String(localized: "Pfad im Container"), text: $target); Toggle(String(localized: "Nur lesen"), isOn: $readOnly) }
                }
                if kind == "Netzwerke" {
                    Picker(String(localized: "Netzwerktreiber"), selection: $networkCreation.driver) {
                        ForEach(NetworkDriver.allCases) { driver in Text(verbatim: driver.rawValue).tag(driver).disabled(driver == .macvlan && !runtime.macvlanAvailable) }
                    }
                    if !runtime.macvlanAvailable {
                        Text(runtime.macvlanUnavailableReason)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle(String(localized: "IPv6 aktivieren"), isOn: $networkCreation.ipv6Enabled).toggleStyle(.switch).controlSize(.small).disabled(!runtime.settings.createsIPv6Containers)
                    if networkCreation.ipv6Enabled && runtime.settings.createsIPv6Containers {
                        TextField(String(localized: "IPv6-Subnetz (CIDR, optional bei Bridge)"), text: $networkCreation.ipv6Subnet)
                        TextField(String(localized: "IPv6-Gateway (optional)"), text: $networkCreation.ipv6Gateway)
                        TextField(String(localized: "IPv6-IP-Bereich (optional)"), text: $networkCreation.ipv6Range)
                    }
                    TextField(String(localized: "IPv4-Subnetz (CIDR)"), text: $networkCreation.subnet, prompt: Text(verbatim: "192.168.111.0/24"))
                    TextField(String(localized: "Gateway (optional)"), text: $networkCreation.gateway)
                        .disabled(networkCreation.driver == .ipvlan && networkCreation.ipvlanMode != "l2")
                    TextField(String(localized: "IP-Bereich (CIDR, optional)"), text: $networkCreation.ipRange)
                    if networkCreation.driver == .bridge {
                        Text(String(localized: "Ohne Subnetz wählt Docker automatisch einen freien Bereich.")).font(.caption).foregroundStyle(.secondary)
                        Toggle(String(localized: "Internes Netzwerk ohne externen Zugriff"), isOn: $networkCreation.internalOnly)
                    } else {
                        TextField(String(localized: "Linux-Schnittstelle (Parent)"), text: $networkCreation.parent)
                        if networkCreation.driver == .ipvlan {
                            Picker(String(localized: "IPvlan-Modus"), selection: $networkCreation.ipvlanMode) {
                                Text(verbatim: "L2").tag("l2")
                                Text(verbatim: "L3").tag("l3")
                                Text(verbatim: "L3S").tag("l3s")
                            }
                        }
                        Text(String(localized: "eth0 ist der VM-Adapter. Für LAN-Adressen Ethernet-Bridge verwenden und einen reservierten IP-Bereich außerhalb des DHCP-Pools wählen.")).font(.caption).foregroundStyle(.secondary)
                        if networkCreation.driver == .ipvlan && networkCreation.ipvlanMode != "l2" {
                            Text(String(localized: "L3/L3S benötigt passende Routen im übergeordneten Netzwerk.")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                ActionButtons {
                    Button(String(localized: "Abbrechen")) { dismiss() }.disabled(working)
                    Button(working ? String(localized: "Bitte warten …") : String(localized: "Erstellen")) {
                        working = true
                        Task {
                            do { try await create(); dismiss() }
                            catch { self.error = error.localizedDescription }
                            working = false
                        }
                    }.buttonStyle(DashboardHoverButtonStyle(base: BorderedProminentButtonStyle())).disabled(working || (kind == "Netzwerke" && networkCreation.driver == .macvlan && !runtime.macvlanAvailable))
                }
            }
        }.padding(24).frame(width: 560).onAppear { networkCreation.ipv6Enabled = runtime.settings.createsIPv6Containers }
    }
    private func create() async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind != "Images" {
            guard trimmed.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_.-]*$", options: .regularExpression) != nil else { throw AppFailure(message: String(localized: "Name: Buchstaben, Ziffern, Punkt, Unterstrich und Bindestrich verwenden.")) }
        }
        switch kind {
        case "Images": try await runtime.pull(image)
        case "Volumes": try await runtime.mutate("POST", "/volumes/create", object: ["Name": trimmed])
        case "Netzwerke":
            guard networkCreation.driver != .macvlan || runtime.macvlanAvailable else { throw AppFailure(message: String(localized: "Macvlan ist nur mit Bridge-Anbindung verfügbar.")) }
            try await runtime.mutate("POST", "/networks/create", object: try networkCreation.payload(name: trimmed))
        default:
            guard !runtime.networks.contains(where: { $0.Name == network && !runtime.networkAvailable($0) }) else { throw AppFailure(message: runtime.macvlanUnavailableReason) }
            var host: [String: Any] = ["NetworkMode": network]
            var exposed: [String: Any] = [:]
            if !hostPort.isEmpty {
                guard let external = Int(hostPort), let internalPort = Int(containerPort), (1...65535).contains(external), (1...65535).contains(internalPort) else { throw AppFailure(message: String(localized: "Ports müssen zwischen 1 und 65535 liegen.")) }
                host["PortBindings"] = ["\(internalPort)/tcp": [["HostPort": String(external), "HostIp": runtime.settings.createsIPv6Containers ? "" : "0.0.0.0"]]]
                exposed["\(internalPort)/tcp"] = [:] as [String: String]
            }
            if !shareID.isEmpty || !volumeName.isEmpty {
                guard target.hasPrefix("/"), target != "/" else { throw AppFailure(message: String(localized: "Container-Mount benötigt einen absoluten Pfad unterhalb von /.")) }
                if let share = runtime.settings.shares.first(where: { $0.id.uuidString == shareID }) {
                    try await runtime.synchronizeShares()
                    host["Mounts"] = [["Type": "bind", "Source": runtime.shareMounts[share.path] ?? share.path, "Target": target, "ReadOnly": readOnly || share.readOnly]]
                } else if !volumeName.isEmpty { host["Mounts"] = [["Type": "volume", "Source": volumeName, "Target": target, "ReadOnly": readOnly]] }
            }
            let body = try JSONSerialization.data(withJSONObject: ["Image": image, "HostConfig": host, "ExposedPorts": exposed])
            let response = try await runtime.api.request("POST", "/containers/create?name=\(trimmed)", body: body)
            guard let object = try JSONSerialization.jsonObject(with: response) as? [String: Any], let id = object["Id"] as? String else { throw AppFailure(message: String(localized: "Container-ID fehlt.")) }
            try await runtime.mutate("POST", "/containers/\(id)/start")
        }
    }
}
