import AppKit
import Combine
import Foundation
import QuickLookThumbnailing
import ServiceManagement
import UserNotifications
import IOKit.ps

@MainActor
final class AppModel: ObservableObject {
    @Published var language: Language = .system { didSet { persist() } }
    @Published var sources: [BackupSource] = [] { didSet { persist() } }
    @Published var destinations: [BackupDestination] = [] {
        didSet {
            if initialized { updateScheduleAnchors(previous: oldValue, previousPlan: plan) }
            persist()
        }
    }
    @Published var plan = BackupPlan() {
        didSet {
            if initialized { updateScheduleAnchors(previous: destinations, previousPlan: oldValue) }
            persist()
        }
    }
    @Published private(set) var runs: [BackupRun] = [] { didSet { persist() } }
    @Published private(set) var operation: OperationState?
    @Published private(set) var browserRequested = false
    @Published private(set) var backupRequested = false
    private(set) var requestedDestinationID: UUID?
    @Published var message: String?
    @Published private(set) var runsAtLogin = false
    @Published private(set) var lastPreview: BackupPreview?
    @Published private(set) var lastPreviewDestinationName: String?
    @Published private(set) var restoreReport: RestoreReport?
    private var missingAlerts: [UUID: Date] = [:]
    private var monitoringSince = Date()
    private var lastProgressPublication = ContinuousClock.now

    private let root: URL
    private var initialized = false
    private var task: Task<Void, Never>?
    private var timer: AnyCancellable?
    private var lastTick = Date()
    private var retryAfter: [UUID: Date] = [:]
    private var scheduleAnchors: [UUID: Date] = [:]
    private var lastAlerts: [UUID: Date] = [:]
    private var snapshots: [UUID: Snapshot] = [:]
    private var previewFolders: [URL] = []

    init(root: URL? = nil, startsScheduler: Bool = true) {
        let defaultFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sauvilo", isDirectory: true)
        self.root = root ?? defaultFolder
        prepare()
        initialized = true
        if startsScheduler {
            runsAtLogin = SMAppService.mainApp.status == .enabled
            timer = Timer.publish(every: 15, on: .main, in: .common).autoconnect().sink { [weak self] _ in
                self?.schedule()
            }
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)
                .sink { [weak self] notice in self?.diskMounted(notice) }
                .store(in: &observations)
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)
                .sink { [weak self] _ in self?.checkDisconnectedDestinations() }
                .store(in: &observations)
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                .sink { [weak self] _ in self?.removePreviews() }
                .store(in: &observations)
        }
    }

    private var observations = Set<AnyCancellable>()

    var isFrench: Bool {
        switch language {
        case .system: Locale.preferredLanguages.first?.hasPrefix("fr") == true
        case .fr: true
        case .en: false
        }
    }

    var nextRun: Date? {
        destinations.filter(\.enabled).compactMap { ($0.planOverride ?? plan).next(after: Date()) }.min()
    }

    func t(_ fr: String, _ en: String) -> String { isFrench ? fr : en }

    func dismissMessage() { message = nil }

    func requestBrowser() { browserRequested = true }

    func consumeBrowserRequest() { browserRequested = false }

    var iCloudDriveRootPath: String? {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true).path
        return directoryExists(path) ? path : nil
    }

    var iCloudDrivePath: String? {
        if let configured = sources.first(where: { $0.kind == .icloudDrive && $0.enabled }),
           directoryExists(configured.path) {
            return configured.path
        }
        return iCloudDriveRootPath
    }

    func configureICloud(_ selected: Set<SourceKind>, drivePath: String?) {
        let kinds: [(kind: SourceKind, name: String)] = [
            (.photos, "Photos iCloud"),
            (.icloudDrive, "iCloud Drive"),
            (.contacts, t("Contacts iCloud", "iCloud Contacts")),
            (.calendars, t("Calendriers iCloud", "iCloud Calendars")),
            (.reminders, t("Rappels iCloud", "iCloud Reminders")),
            (.notes, "Notes iCloud"),
            (.mail, "Mail iCloud")
        ]
        if selected.contains(.icloudDrive), drivePath.map(directoryExists) != true {
            message = t("Sélectionnez iCloud Drive dans le Finder.",
                        "Select iCloud Drive in Finder.")
            return
        }
        var updated = sources
        for (kind, name) in kinds {
            let matching = updated.indices.filter {
                updated[$0].kind == kind && (kind == .photos || kind == .icloudDrive || updated[$0].appleAccountOnly == true)
            }
            let first = matching.first(where: { updated[$0].enabled }) ?? matching.first
            for index in matching {
                updated[index].enabled = selected.contains(kind) && index == first
                if updated[index].enabled && kind == .icloudDrive, let drivePath {
                    updated[index].path = drivePath
                }
            }
            if selected.contains(kind) && first == nil {
                var source = BackupSource(name: name, kind: kind,
                                          path: kind == .icloudDrive ? drivePath ?? "" : "")
                source.appleAccountOnly = true
                updated.append(source)
            }
        }
        sources = updated
    }

    private func directoryExists(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return !path.isEmpty && FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    func start(reviewed: [DestinationBackupPreview], approvedMissing: Set<UUID>) {
        guard task == nil else { return }
        var selected: [BackupDestination] = []
        var approvals: [UUID: BackupDisappearanceApproval] = [:]
        var reviewedIDs = Set<UUID>()
        for review in reviewed {
            guard reviewedIDs.insert(review.destinationID).inserted,
                  let destination = destinations.first(where: { $0.id == review.destinationID }),
                  let signature = try? BackupTransaction.signature(destination: destination, sources: sources, plan: destination.planOverride ?? plan),
                  signature == review.configurationSignature,
                  latest(destination.id)?.run.id == review.previousRunID else {
                message = t("La configuration ou la dernière copie de « \(review.destinationName) » a changé. Relancez l’aperçu.",
                            "The configuration or latest backup for “\(review.destinationName)” changed. Run the preview again.")
                return
            }
            if review.preview.requiresRemovalConfirmation {
                guard approvedMissing.contains(destination.id) else {
                    message = t("Confirmez les éléments absents pour « \(destination.name) ».",
                                "Confirm the missing items for “\(destination.name)”.")
                    return
                }
                approvals[destination.id] = review.disappearanceApproval
            }
            selected.append(destination)
        }
        begin(destinations: selected, retry: nil, disappearanceApprovals: approvals, refreshStagedSources: true)
    }

    func dismissRestoreReport() { restoreReport = nil }

    func previewBackups(destinationID: UUID? = nil) async throws -> [DestinationBackupPreview] {
        let selected = selectedDestinations(destinationID)
        guard !selected.isEmpty else {
            throw SillageError("Ajoutez une destination active.", "Add an enabled destination.")
        }
        let inputs = sources
        let defaultPlan = plan
        var reviews: [DestinationBackupPreview] = []
        for destination in selected {
            try Task.checkCancellation()
            let previous = latest(destination.id)
            let signature = try BackupTransaction.signature(destination: destination, sources: inputs, plan: destination.planOverride ?? defaultPlan)
            let preview = try await SauviloLocale.$french.withValue(isFrench) {
                try await BackupEngine.preflight(destination: destination, sources: inputs, previous: previous)
            }
            reviews.append(DestinationBackupPreview(destinationID: destination.id, destinationName: destination.name,
                preview: preview, configurationSignature: signature, previousRunID: previous?.run.id))
        }
        try Task.checkCancellation()
        lastPreviewDestinationName = reviews.first?.destinationName
        lastPreview = reviews.first?.preview
        return reviews
    }

    func scanSources() {
        launch(title: t("Analyse des sources", "Inspecting sources"), canPause: false) { [weak self] in
            guard let self else { return }
            _ = try await self.previewBackups(destinationID: self.selectedDestinations(nil).first?.id)
        }
    }

    func requestStart(destinationID: UUID? = nil) {
        requestedDestinationID = destinationID
        backupRequested = true
    }

    func consumeBackupRequest() { backupRequested = false }

    func needsMirrorConfirmation(destinationID: UUID? = nil) -> Bool {
        selectedDestinations(destinationID).contains { ($0.planOverride ?? plan).mode == .mirror }
    }

    func prepareMirror(destinationID: UUID? = nil) async throws -> [String] {
        let list = selectedDestinations(destinationID).filter { ($0.planOverride ?? plan).mode == .mirror }
        var deletions: [String] = []
        let inputs = sources
        for destination in list {
            let previous = latest(destination.id)
            let changes = try await BackupEngine.differences(destination: destination, sources: inputs,
                previous: previous, activity: { _ in })
            deletions += changes.map { "\(destination.name) · \($0)" }
        }
        return deletions
    }

    func pause() {
        guard operation?.canPause == true else { return }
        operation?.paused = true
    }

    func resume() { operation?.paused = false }

    func stop() {
        task?.cancel()
        operation?.paused = false
        operation?.canPause = false
        operation?.phase = nil
        operation?.phaseContext = nil
        operation?.detail = t("Arrêt en cours…", "Stopping…")
    }

    func retry(_ run: BackupRun) {
        guard let destination = destinations.first(where: { $0.id == run.destinationID }) else {
            message = t("Ajoutez de nouveau la destination.", "Add the destination again.")
            return
        }
        begin(destinations: [destination], retry: run.status == .partial && snapshot(run.id) != nil ? run : nil)
    }

    func restoreItems(for run: BackupRun) -> [RestoreItem] {
        snapshot(run.id)?.entries.map(\.item).sorted {
            ($0.sourceName + "/" + $0.path).localizedStandardCompare($1.sourceName + "/" + $1.path) == .orderedAscending
        } ?? []
    }

    func browserItems(for run: BackupRun, includesPhotoPresentation: Bool = false) async -> [RestoreItem] {
        guard let snapshot = snapshot(run.id) else { return [] }
        let local = destinations.first { $0.id == run.destinationID && $0.cloud == nil }
        let kinds = Dictionary(sources.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        let work = Task.detached(priority: .userInitiated) {
            BackupEngine.browserItems(in: snapshot, localDestination: local, sourceKinds: kinds,
                                      includesPhotoPresentation: includesPhotoPresentation)
        }
        return await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
    }

    func thumbnail(for item: RestoreItem, from run: BackupRun, size: CGSize = CGSize(width: 400, height: 250)) async -> NSImage? {
        guard !item.isDirectory,
              let destination = destinations.first(where: { $0.id == run.destinationID && $0.cloud == nil }),
              let entry = snapshot(run.id)?.entries.first(where: { $0.itemID == item.id }),
              let file = try? BackupEngine.localPreviewFile(entry, destination: destination),
              let values = try? file.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus != .notDownloaded
        else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: file, size: size,
                                                   scale: 2, representationTypes: .thumbnail)
        do {
            let generator = QLThumbnailGenerator.shared
            let thumbnail = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await generator.generateBestRepresentation(for: request)
            } onCancel: {
                generator.cancel(request)
            }
            return Task.isCancelled ? nil : thumbnail.nsImage
        } catch { return nil }
    }

    func restore(_ items: [RestoreItem], from run: BackupRun, to folder: URL, includeDescendants: Bool = true) {
        guard !items.isEmpty else { return }
        guard let snapshot = snapshot(run.id), let destination = destination(for: run) else { return }
        launch(title: t("Restauration", "Restoring"), canPause: true) { [weak self] in
            guard let self else { return }
            let report = try await BackupEngine.restoreWithReport(snapshot, items: Set(items.map(\.id)),
                                                        destination: destination, to: folder,
                                                        includeDescendants: includeDescendants, progress: self.progress)
            self.restoreReport = report
            let issues = report.issues
            if issues.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            } else {
                self.message = self.t("Restauration partielle", "Partial restore") + "\n" + issues.joined(separator: "\n")
            }
        }
    }

    func preview(_ item: RestoreItem, from run: BackupRun) {
        guard let snapshot = snapshot(run.id), let destination = destination(for: run) else { return }
        launch(title: t("Préparation de l’aperçu", "Preparing preview"), canPause: false) { [weak self] in
            guard let self else { return }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SauviloPreview-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            self.previewFolders.append(folder)
            let issues = try await BackupEngine.restore(snapshot, items: [item.id], destination: destination,
                to: folder, progress: self.progress)
            if let issue = issues.first { self.message = issue; return }
            let homes = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            let target = homes.first?.appendingPathComponent(item.path) ?? folder
            self.openPreview(target)
        }
    }

    func verify(_ run: BackupRun, mode: VerificationMode = .full) {
        guard let snapshot = snapshot(run.id), let destination = destination(for: run) else { return }
        launch(title: t("Vérification", "Verifying"), canPause: true) { [weak self] in
            guard let self else { return }
            let issues = try await BackupEngine.verifySnapshot(snapshot, destination: destination, mode: mode, progress: self.progress)
            if let index = self.runs.firstIndex(where: { $0.id == run.id }) {
                if !issues.isEmpty {
                    self.runs[index].status = .partial
                    self.runs[index].issues = Array(Set(self.runs[index].issues + issues)).sorted()
                    self.runs[index].failures = nil
                } else if mode == .full && self.runs[index].issues.isEmpty {
                    self.runs[index].status = .verified
                }
            }
            let success: String
            switch mode {
            case .quick: success = self.t("Contrôle rapide terminé : présence et taille conformes.", "Quick check complete: file presence and size match.")
            case .full: success = self.t("Vérification complète terminée : toutes les empreintes correspondent.", "Full verification complete: all hashes match.")
            case .sample: success = self.t("Test terminé : l’échantillon a été restauré et vérifié.", "Test complete: the sample was restored and verified.")
            }
            self.message = issues.isEmpty ? success : issues.joined(separator: "\n")
        }
    }

    func estimate() {
        let inputs = sources
        let targets = destinations
        launch(title: t("Estimation", "Estimating"), canPause: false) { [weak self] in
            guard let self else { return }
            let (bytes, omitted) = try await Task.detached(priority: .utility) {
                try BackupEngine.estimate(sources: inputs, destinations: targets)
            }.value
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            self.message = self.t("Taille des sources accessibles : \(size)", "Size of accessible sources: \(size)")
                + (omitted.isEmpty ? "" : "\n" + self.t("Sources calculées pendant l’exécution : ", "Sources measured when run: ")
                   + omitted.joined(separator: ", "))
        }
    }

    func setPassword(_ password: String, for destination: BackupDestination) throws {
        if let current = try ArchiveCrypto.password(for: destination.id), current != password,
           runs.contains(where: { $0.destinationID == destination.id && snapshot($0.id)?.entries.contains(where: { $0.salt != nil }) == true }) {
            throw SillageError("Ce mot de passe protège des versions existantes. Ajoutez une autre destination pour utiliser un nouveau mot de passe.",
                               "This password protects existing versions. Add another destination to use a new password.")
        }
        try ArchiveCrypto.savePassword(password, for: destination.id)
    }

    func revealDestination(_ destination: BackupDestination) {
        revealInFinder(destination: destination)
    }

    func revealBackup(_ run: BackupRun) {
        guard let destination = destination(for: run), let snapshot = snapshot(run.id) else {
            message = t("Cette version est indisponible.", "This backup version is unavailable.")
            return
        }
        revealInFinder(destination: destination, snapshot: snapshot)
    }

    private func revealInFinder(destination: BackupDestination, snapshot: Snapshot? = nil) {
        do {
            let folder = try BackupEngine.folderInFinder(for: destination, snapshot: snapshot)
            NSWorkspace.shared.open(folder)
        } catch {
            message = localized(error)
        }
    }

    func importCatalog(for destination: BackupDestination) {
        launch(title: t("Importation des sauvegardes", "Importing backups"), canPause: false) { [weak self] in
            guard let self else { return }
            let found = try await BackupEngine.readCatalogs(destination: destination)
            for copy in found { self.register(copy) }
            self.message = self.t("\(found.count) sauvegarde(s) importée(s).", "\(found.count) backup(s) imported.")
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            runsAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            message = localized(error)
        }
    }

    private func begin(destinations selected: [BackupDestination], retry: BackupRun?,
                       disappearanceApprovals: [UUID: BackupDisappearanceApproval] = [:],
                       refreshStagedSources: Bool = false, automatic: Bool = false) {
        guard task == nil else { return }
        guard !selected.isEmpty, sources.contains(where: \.enabled) else {
            message = t("Ajoutez une source et une destination actives.", "Add an enabled source and destination.")
            return
        }
        let inputs = sources
        let defaultPlan = plan
        launch(title: t("Sauvegarde", "Backing up"), canPause: true) { [weak self] in
            guard let self else { return }
            for (index, destination) in selected.enumerated() {
                try Task.checkCancellation()
                self.operation?.destinationName = destination.name
                self.operation?.destinationIndex = index + 1
                self.operation?.destinationCount = selected.count
                let configuration = destination.planOverride ?? defaultPlan
                if automatic && ((configuration.requireACPower == true && !Self.onACPower) ||
                    (destination.cloud == nil && !FileManager.default.fileExists(atPath: destination.path))) {
                    self.retryAfter[destination.id] = Date().addingTimeInterval(60)
                    continue
                }
                let previous = self.latest(destination.id)
                let snapshot = await BackupEngine.run(destination: destination, sources: inputs, plan: configuration,
                    previous: previous, retry: retry, disappearanceApproval: disappearanceApprovals[destination.id],
                    refreshStagedSources: refreshStagedSources,
                    progress: { _, _, _ in try await self.checkpoint() },
                    activity: { [weak self] detail in
                        Task { @MainActor in
                            guard let self, self.operation?.paused == false,
                                  self.operation?.destinationName == destination.name,
                                  self.operation?.canPause == true else { return }
                            guard self.lastProgressPublication.duration(to: .now) >= .milliseconds(150) else { return }
                            switch self.operation?.phase {
                            case .preparing, .uploading, .finalizing:
                                self.lastProgressPublication = .now
                                self.operation?.detail = detail
                            default: break
                            }
                        }
                    }, phaseProgress: self.reportBackupProgress)
                self.register(snapshot)
                // Dated trash entries are catalogues in their own right and remain recoverable.
                if snapshot.run.status == .verified || snapshot.run.status == .completed || snapshot.run.status == .partial {
                    for trash in (try? await BackupEngine.readCatalogs(destination: destination)) ?? [] where trash.run.isTrash == true {
                        self.register(trash)
                    }
                }
                self.lastPreview = nil
                self.lastPreviewDestinationName = nil
                self.notify(snapshot.run, plan: configuration)
                if snapshot.run.status == .failed || snapshot.run.status == .partial {
                    if configuration.frequency != .manual ||
                        (destination.cloud == nil && !FileManager.default.fileExists(atPath: destination.path)) {
                        self.retryAfter[destination.id] = Date().addingTimeInterval(300)
                    }
                } else {
                    self.retryAfter.removeValue(forKey: destination.id)
                }
                if snapshot.run.status == .verified || snapshot.run.status == .completed || snapshot.run.status == .partial {
                    try await self.applyRetention(destination: destination, plan: configuration, newest: snapshot.run.id)
                }
            }
        }
    }

    private func launch(title: String, canPause: Bool, action: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        operation = OperationState(title: title, detail: "", completed: 0, total: 0, canPause: canPause)
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.operation = nil; self.task = nil }
            do { try await SauviloLocale.$french.withValue(self.isFrench) { try await action() } }
            catch is CancellationError { }
            catch { self.message = self.localized(error) }
        }
    }

    private func checkpoint() async throws {
        try Task.checkCancellation()
        while operation?.paused == true { try await Task.sleep(for: .milliseconds(150)) }
    }

    private func progress(_ detail: String, _ complete: Int, _ total: Int) async throws {
        try await checkpoint()
        guard var state = operation else { return }
        guard complete == 0 || (total > 0 && complete >= total) ||
            lastProgressPublication.duration(to: .now) >= .milliseconds(150) else { return }
        lastProgressPublication = .now
        state.detail = detail
        state.completed = complete
        state.total = total
        operation = state
    }

    private func reportBackupProgress(_ phase: OperationPhase, _ context: String, _ detail: String,
                                      _ complete: Int, _ total: Int) async {
        guard !Task.isCancelled, var state = operation else { return }
        let boundary = state.phase != phase || state.phaseContext != context || (total > 0 && complete >= total)
        guard boundary || lastProgressPublication.duration(to: .now) >= .milliseconds(150) else { return }
        lastProgressPublication = .now
        state.phase = phase
        state.phaseContext = context
        state.detail = detail
        state.completed = complete
        state.total = total
        operation = state
    }

    private func selectedDestinations(_ id: UUID?) -> [BackupDestination] {
        destinations.filter { destination in id.map { destination.id == $0 } ?? destination.enabled }
    }

    private func destination(for run: BackupRun) -> BackupDestination? {
        if let result = destinations.first(where: { $0.id == run.destinationID }) { return result }
        message = t("La destination de cette sauvegarde est introuvable.", "The destination for this backup is unavailable.")
        return nil
    }

    private func latest(_ id: UUID) -> Snapshot? {
        runs.lazy.filter { $0.destinationID == id && $0.isTrash != true && ($0.status == .verified || $0.status == .completed || $0.status == .partial) }
            .compactMap { self.snapshot($0.id) }.first
    }

    private func snapshot(_ id: UUID) -> Snapshot? {
        if let result = snapshots[id] { return result }
        guard let data = try? Data(contentsOf: indexFolder.appendingPathComponent("\(id.uuidString).json")),
              let found = try? JSONDecoder().decode(Snapshot.self, from: data) else { return nil }
        snapshots[id] = found
        return found
    }

    private var indexFolder: URL { root.appendingPathComponent("Index", isDirectory: true) }
    private var settingsURL: URL { root.appendingPathComponent("Settings.json") }

    private func register(_ snapshot: Snapshot) {
        if snapshot.run.status == .partial || snapshot.run.status == .completed || snapshot.run.status == .verified {
            do {
                let payload = try JSONEncoder().encode(snapshot)
                try payload.write(to: indexFolder.appendingPathComponent("\(snapshot.run.id.uuidString).json"), options: .atomic)
                snapshots[snapshot.run.id] = snapshot
            } catch { message = localized(error) }
        }
        runs = ([snapshot.run] + runs.filter { $0.id != snapshot.run.id }).sorted { $0.started > $1.started }
    }

    private func applyRetention(destination: BackupDestination, plan: BackupPlan, newest: UUID) async throws {
        guard !plan.archivesAllVersions, plan.retentionDays > 0, let cutoff = Calendar.current.date(byAdding: .day,
                      value: -plan.retentionDays, to: Date()) else { return }
        let candidates = runs.filter { $0.destinationID == destination.id && $0.id != newest && $0.isTrash != true }
        let expired = candidates.filter { $0.started < cutoff }.compactMap { snapshot($0.id) }
        guard !expired.isEmpty else { return }
        let kept = (candidates.filter { $0.started >= cutoff }.compactMap { snapshot($0.id) }) + [snapshot(newest)].compactMap { $0 }
        let trashed = try await BackupEngine.expire(expired, keeping: kept, destination: destination)
        for snapshot in trashed { register(snapshot) }
    }

    private func prepare() {
        do {
            try FileManager.default.createDirectory(at: indexFolder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            if FileManager.default.fileExists(atPath: settingsURL.path) {
                let loaded = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: settingsURL))
                language = loaded.language
                sources = loaded.sources
                destinations = loaded.destinations
                plan = loaded.plan
                runs = loaded.runs
                scheduleAnchors = loaded.scheduleAnchors ?? [:]
                monitoringSince = loaded.monitoringSince ?? Date()
            }
        } catch {
            message = localized(error)
        }
    }

    private func persist() {
        guard initialized else { return }
        do {
            let settings = Settings(language: language, sources: sources, destinations: destinations,
                                    plan: plan, runs: runs, scheduleAnchors: scheduleAnchors, monitoringSince: monitoringSince)
            try JSONEncoder().encode(settings).write(to: settingsURL, options: .atomic)
        } catch { message = localized(error) }
    }

    private func updateScheduleAnchors(previous: [BackupDestination], previousPlan: BackupPlan) {
        let before = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Date()
        let enabled = Set(destinations.filter(\.enabled).map(\.id))
        scheduleAnchors = scheduleAnchors.filter { enabled.contains($0.key) }
        retryAfter = retryAfter.filter { enabled.contains($0.key) }
        for destination in destinations where destination.enabled {
            let timing = destination.planOverride ?? plan
            if let old = before[destination.id], old.enabled,
               timing.hasSameTiming(as: old.planOverride ?? previousPlan) { continue }
            if timing.frequency == .manual { scheduleAnchors.removeValue(forKey: destination.id) }
            else { scheduleAnchors[destination.id] = now }
            retryAfter.removeValue(forKey: destination.id)
        }
    }

    private func schedule() {
        guard task == nil else { return }
        let now = Date()
        checkDisconnectedDestinations()
        let missed = lastTick
        lastTick = now
        var due: [BackupDestination] = []
        for destination in destinations where destination.enabled {
            let config = destination.planOverride ?? plan
            if config.alerts {
                let previous = latest(destination.id)?.run.started ?? scheduleAnchors[destination.id] ?? monitoringSince
                if
               now.timeIntervalSince(previous) > Double(max(1, config.notifyAfterDays)) * 86_400,
               now.timeIntervalSince(lastAlerts[destination.id] ?? .distantPast) > 86_400 {
                lastAlerts[destination.id] = now
                postNotification(title: t("Sauvegarde en retard", "Backup overdue"), body: destination.name)
                }
            }
            guard config.frequency != .manual || retryAfter[destination.id] != nil else { continue }
            let last = runs.first { $0.destinationID == destination.id && $0.isTrash != true }
            let anchor: Date
            if let configured = scheduleAnchors[destination.id] {
                anchor = max(configured, last?.started ?? .distantPast)
            } else {
                anchor = last?.started ?? missed
            }
            let overdue = config.next(after: anchor).map { $0 <= now } == true
            let readyForRetry = retryAfter[destination.id].map { $0 <= now } ?? false
            if (overdue && retryAfter[destination.id] == nil) || readyForRetry {
                let connected = destination.cloud != nil || FileManager.default.fileExists(atPath: destination.path)
                if !connected {
                    retryAfter[destination.id] = now.addingTimeInterval(60)
                    if config.alerts, now.timeIntervalSince(missingAlerts[destination.id] ?? .distantPast) > 3_600 {
                        missingAlerts[destination.id] = now
                        postNotification(title: t("Disque de sauvegarde débranché", "Backup disk disconnected"), body: destination.name)
                    }
                } else if config.requireACPower == true && !Self.onACPower {
                    retryAfter[destination.id] = now.addingTimeInterval(60)
                } else {
                    missingAlerts.removeValue(forKey: destination.id)
                    due.append(destination)
                }
            }

        }
        if !due.isEmpty && sources.contains(where: \.enabled) { begin(destinations: due, retry: nil, automatic: true) }
    }

    private func diskMounted(_ notice: Notification) {
        guard let volume = notice.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
        let mount = volume.standardizedFileURL.path
        let selected = destinations.filter { destination in
            let configuration = destination.planOverride ?? plan
            let path = URL(fileURLWithPath: destination.path).standardizedFileURL.path
            return destination.enabled && destination.cloud == nil && configuration.onlyWhenConnected == true &&
                (path == mount || path.hasPrefix(mount + "/"))
        }
        for destination in selected {
            retryAfter[destination.id] = Date()
        }
        schedule()
    }

    private func checkDisconnectedDestinations() {
        let now = Date()
        for destination in destinations where destination.enabled && destination.cloud == nil {
            let configuration = destination.planOverride ?? plan
            let connected = FileManager.default.fileExists(atPath: destination.path)
            if connected { missingAlerts.removeValue(forKey: destination.id) }
            else if configuration.alerts, now.timeIntervalSince(missingAlerts[destination.id] ?? .distantPast) > 3_600 {
                missingAlerts[destination.id] = now
                postNotification(title: t("Disque de sauvegarde débranché", "Backup disk disconnected"), body: destination.name)
            }
        }
    }

    private static var onACPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSACPowerValue
    }

    private func notify(_ run: BackupRun, plan: BackupPlan) {
        guard plan.alerts, run.status == .failed || run.status == .partial else { return }
        let title = run.status == .failed ? t("Échec de la sauvegarde", "Backup failed")
            : t("Sauvegarde partielle", "Partial backup")
        postNotification(title: title, body: run.destinationName)
    }

    private func postNotification(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { authorized, _ in
            guard authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    private func localized(_ error: Error) -> String {
        guard let value = error as? SillageError else { return error.localizedDescription }
        return t(value.french, value.english)
    }

    private func removePreviews() {
        for folder in previewFolders { try? FileManager.default.removeItem(at: folder) }
    }

    private func openPreview(_ url: URL) {
        let qlmanage = URL(fileURLWithPath: "/usr/bin/qlmanage")
        let task = Process()
        task.executableURL = qlmanage
        task.arguments = ["-p", url.path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() }
        catch { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
