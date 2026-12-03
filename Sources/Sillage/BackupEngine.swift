import CryptoKit
import Darwin
import Foundation
import UniformTypeIdentifiers

enum BackupEngine {
    typealias Progress = (String, Int, Int) async throws -> Void
    typealias PhaseProgress = (OperationPhase, String, String, Int, Int) async -> Void

    private typealias Input = InventoryItem

    private struct PhotoMetadata: Decodable {
        struct Resource: Decodable {
            var file: String
            var contentType: String
            var originalFilename: String?
            var photoKitResourceType: Int?
        }

        struct Photo: Decodable {
            var creationDate: Date?
            var resources: [Resource]?
            var identity: PhotoIdentityRecord?
            var albumIDs: [UUID]?
            var albumNames: [String]?
            var albumPaths: [String]?
            var favorite: Bool?
        }

        var photo: Photo
    }

    private static let fm = FileManager.default
    private static let namespace = "Sauvilo"
    private static let privateFolder = ".sauvilo"
    private static let archiveMarker = ".sauvilo-version"
    private static let fileKeys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        .fileSizeKey, .creationDateKey, .contentModificationDateKey, .contentTypeKey,
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]

    static func run(destination: BackupDestination, sources: [BackupSource],
                    plan: BackupPlan, previous: Snapshot?, retry: BackupRun? = nil, disappearanceApproval: BackupDisappearanceApproval? = nil,
                    refreshStagedSources: Bool = false,
                    progress: @escaping Progress, activity: @escaping (String) -> Void,
                    phaseProgress: @escaping PhaseProgress = { _, _, _, _, _ in }) async -> Snapshot {
        await phaseProgress(.preparing, destination.name, "", 0, 0)
        var run = BackupRun(destinationID: destination.id, destinationName: destination.name, mode: plan.mode)
        if !destination.encrypted && sources.contains(where: { $0.enabled && $0.requiresEncryptedDestination == true }) {
            run.finished = Date()
            run.issues = [SillageError("Cette sélection contient des données sensibles. Activez le chiffrement de la destination avant de sauvegarder.",
                "This selection contains sensitive data. Enable destination encryption before backing up.").localizedDescription]
            return Snapshot(run: run, entries: [])
        }
        let stage: URL
        let localFolder: String?
        let transaction: BackupTransaction
        do {
            let parent: URL
            if destination.cloud == nil {
                parent = try safeURL("\(privateFolder)/Transactions/\(destination.id.uuidString)", in: localRoot(destination))
            } else {
                parent = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Sauvilo/Transactions/\(destination.id.uuidString)", isDirectory: true)
            }
            transaction = try BackupTransaction(parent: parent,
                signature: BackupTransaction.signature(destination: destination, sources: sources, plan: plan), run: run,
                localFolder: destination.cloud == nil ? try newLocalFolder(destination: destination, date: run.started) : nil)
            stage = transaction.folder
            localFolder = transaction.state.localFolder
            run = transaction.state.run
            run.total = 0
            run.scopeNotes = sources.filter { $0.enabled && $0.exportedAt != nil }.map { source in
                let date = ISO8601DateFormatter().string(from: source.exportedAt!)
                let old = Date().timeIntervalSince(source.exportedAt!) > Double(max(1, plan.notifyAfterDays)) * 86_400
                return SauviloLocale.french
                    ? "\(source.name) : export déclaré du \(date). Il doit être actualisé dans l’app d’origine.\(old ? " Cet export est ancien." : "")"
                    : "\(source.name): declared export date \(date). Refresh it in its original app.\(old ? " This export is old." : "")"
            }
            if destination.cloud == nil, let existing = try? await readCatalogs(destination: destination).first(where: { $0.run.id == run.id }) {
                try? transaction.finish()
                return existing
            }
        } catch {
            run.finished = Date()
            run.issues = [error.localizedDescription]
            return Snapshot(run: run, entries: [])
        }
        let version = localFolder ?? run.id.uuidString
        let folders = sourceFolderNames(sources)
        let stagedFiles = stage.appendingPathComponent("Files", isDirectory: true)
        let outbound = stage.appendingPathComponent("Outbound", isDirectory: true)
        let restoreCache = stage.appendingPathComponent("Verify", isDirectory: true)
        var entries: [BackupEntry] = transaction.state.entries
        var failures: [BackupFailure] = []
        var count = 0
        var metrics = BackupMetrics()
        var committed = false
        do {
            let password = try encryptionPassword(destination)
            let salt = try destination.encrypted ? (transaction.state.salt ?? ArchiveCrypto.randomSalt()) : nil
            transaction.state.salt = salt
            try transaction.save()
            let key = try (destination.encrypted ? salt : nil).flatMap { value in try password.map { try ArchiveCrypto.key(password: $0, salt: value) } }
            var keys: [Data: SymmetricKey] = [:]
            if let salt, let key { keys[salt] = key }

            for source in sources where source.enabled {
                let folderName = destination.cloud == nil
                    ? folders[source.id] ?? clean(source.name) : cloudSourceFolder(source)
                try await progress(source.name, count, max(run.total, count))
                await phaseProgress(.preparing, source.name, "", 0, 0)
                let prior = (previous?.entries ?? []).filter { $0.sourceID == source.id }
                let previousByPath = Dictionary(prior.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
                let retryFailures = retry?.failures?.filter { $0.sourceID == source.id }
                let onlyRetry = retryFailures.map { !$0.contains(where: { $0.path == nil }) } ?? false
                let failedPaths = Set(retryFailures?.compactMap(\.path) ?? [])
                if onlyRetry && failedPaths.isEmpty {
                    entries += try carry(prior, destination: destination, version: version, to: stagedFiles, source: source, folderName: folderName)
                    continue
                }
                do {
                    try validateCloudSeparation(source: source, destination: destination)
                    let scanStarted = Date()
                    let inputs: [Input]
                    let readIssues: [String]
                    let sourceStageFolder = try safeURL("Sources/\(source.id.uuidString)", in: stage)
                    let sourceStage = sourceStageFolder.standardizedFileURL.path + "/"
                    let cachedInventory = transaction.state.sourceInventories[source.id]
                    // An empty cache also marks an inventory rejected by the disappearance guard.
                    let refreshInventory = refreshStagedSources || cachedInventory?.isEmpty == true
                    if refreshInventory && fm.fileExists(atPath: sourceStageFolder.path) {
                        transaction.state.sourceInventories[source.id] = []
                        transaction.state.sourceIssues.removeValue(forKey: source.id)
                        try transaction.save()
                        try discardStagedSource(at: sourceStageFolder)
                    }
                    if !refreshInventory, let cached = cachedInventory, !cached.isEmpty,
                       cached.allSatisfy({ $0.url.standardizedFileURL.path.hasPrefix(sourceStage) && fm.fileExists(atPath: $0.url.path) }) {
                        inputs = cached
                        readIssues = transaction.state.sourceIssues[source.id] ?? []
                    } else {
                        (inputs, readIssues) = try await inventory(source: source, stage: stage,
                            previous: prior, destination: destination, activity: activity, assetProgress: { detail, done, total in
                                try await progress(detail, done, total)
                                await phaseProgress(.preparing, source.name, detail, done, total)
                            })
                        if inputs.allSatisfy({ $0.url.standardizedFileURL.path.hasPrefix(sourceStage) }) {
                            transaction.state.sourceInventories[source.id] = inputs
                            transaction.state.sourceIssues[source.id] = readIssues
                            try transaction.save()
                        }
                    }
                    if !onlyRetry && readIssues.isEmpty {
                        let comparison = DisappearanceGuard.compare(previous: prior, current: inputs, photos: source.kind == .photos)
                        let missing = comparison.missing.count
                        if DisappearanceGuard.requiresApproval(saved: comparison.saved, missing: missing),
                           disappearanceApproval?.covers(destinationID: destination.id, previousRunID: previous?.run.id,
                                                         sourceID: source.id, missing: comparison.missing.keys) != true {
                            transaction.state.sourceInventories[source.id] = []
                            transaction.state.sourceIssues.removeValue(forKey: source.id)
                            throw PendingBackupError(french: "\(source.name) : \(missing) éléments ont disparu. Analysez les changements puis confirmez la sauvegarde.",
                                english: "\(source.name): \(missing) items disappeared. Review changes and confirm the backup.")
                        }
                    }
                    // A completed journal entry is reused only if both its source fingerprint and payload still match.
                    let sourceJournal = entries.filter { $0.sourceID == source.id }
                    entries.removeAll { $0.sourceID == source.id }
                    let journalByPath = Dictionary(sourceJournal.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
                    metrics.scanTime += Date().timeIntervalSince(scanStarted)
                    if source.kind == .photos {
                        let photos = inputs.filter { !$0.directory && $0.url.lastPathComponent == "metadata.json" }
                        let dates = photos.compactMap(\.created)
                        metrics.oldestPhoto = ([metrics.oldestPhoto].compactMap { $0 } + dates).min()
                        metrics.sourceCounts[source.id] = photos.count
                    }
                    if !readIssues.isEmpty {
                        failures.append(BackupFailure(sourceID: source.id, path: nil))
                        run.issues += readIssues.map { "\(source.name): \($0)" }
                    }
                    let selected = onlyRetry ? inputs.filter { failedPaths.contains($0.path) } : inputs
                    let selectedPaths = Set(selected.map(\.path))
                    run.total += selected.count
                    for (index, input) in selected.enumerated() {
                        try await progress(input.path, count, run.total)
                        await phaseProgress(.copying, source.name, input.path, index, selected.count)
                        count += 1
                        defer {
                            transaction.state.entries = entries
                            transaction.state.run = run
                            try? transaction.checkpoint()
                        }
                        try transaction.checkpoint()
                        if let saved = journalByPath[input.path], saved.modified == input.modified,
                           saved.size == input.size, saved.isDirectory == input.directory {
                            if saved.isDirectory { entries.append(saved); continue }
                            let prefix = "Versions/\(version)/"
                            if saved.storedPath.hasPrefix(prefix),
                               let payload = try? safeURL(destination.cloud == nil ? String(saved.storedPath.dropFirst(prefix.count)) : "\(namespace)/\(saved.storedPath)",
                                                         in: destination.cloud == nil ? stagedFiles : outbound),
                               (try? verify(saved, at: payload, password: password, keys: &keys)) != nil {
                                entries.append(saved)
                                continue
                            }
                        }
                        let old = previousByPath[input.path]
                        let keepOld = plan.mode != .full && old?.size == input.size &&
                            old?.modified == input.modified && old?.isDirectory == input.directory &&
                            (old?.salt != nil) == destination.encrypted
                        var downloaded = false
                        let copyStarted = Date()
                        defer { metrics.copyTime += Date().timeIntervalSince(copyStarted) }
                        do {
                            if keepOld, let old {
                                let matches = try (!plan.verify || input.directory || sourceStillMatches(input, old: old))
                                if matches {
                                    do {
                                        var carried = try carry([old], destination: destination, version: version, to: stagedFiles,
                                                                source: source, folderName: folderName)[0]
                                        carried.created = input.created ?? carried.created
                                        carried.mimeType = input.mimeType ?? carried.mimeType
                                        carried.sourceKind = source.kind
                                        carried.photoID = input.photoID ?? carried.photoID
                                        carried.albumIDs = input.albumIDs ?? carried.albumIDs
                                        carried.albumNames = input.albumNames ?? carried.albumNames
                                        carried.albumPaths = input.albumPaths ?? carried.albumPaths
                                        carried.favorite = input.favorite ?? carried.favorite
                                        if plan.verify, !old.isDirectory, destination.cloud == nil {
                                            let target = try safeURL(localName(carried.storedPath), in: stagedFiles)
                                            do { try verify(carried, at: target, password: password, keys: &keys) }
                                            catch { try? fm.removeItem(at: target); throw error }
                                        }
                                        entries.append(carried)
                                        continue
                                    } catch is CancellationError { throw CancellationError() }
                                    catch { /* The source can repair a missing or corrupt prior copy. */ }
                                }
                            }
                            let storedName = destination.encrypted ? UUID().uuidString :
                                "\(folderName)/\(input.path)"
                            let stored = "Versions/\(version)/\(storedName)"
                            if input.directory {
                                if destination.cloud == nil && !destination.encrypted {
                                    try fm.createDirectory(at: safeURL(storedName, in: stagedFiles), withIntermediateDirectories: true)
                                }
                                entries.append(BackupEntry(sourceID: source.id, sourceName: source.name, path: input.path,
                                    size: 0, modified: input.modified, checksum: "", storedPath: stored, salt: nil, isDirectory: true,
                                    created: input.created, sourceKind: source.kind, photoID: input.photoID, albumIDs: input.albumIDs, albumNames: input.albumNames, albumPaths: input.albumPaths, favorite: input.favorite, exportCategory: source.exportCategory, exportedAt: source.exportedAt))
                                continue
                            }
                            downloaded = try await materialize(input.url)
                            let target = try safeURL(destination.cloud == nil ? storedName : "\(namespace)/\(stored)", in:
                                destination.cloud == nil ? stagedFiles : outbound)
                            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                            do {
                                let ready = try self.input(URL(fileURLWithPath: input.url.path), path: input.path)
                                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                                let digest: String
                                if let key { digest = try ArchiveCrypto.copy(input.url, to: target, key: key) }
                                else {
                                    digest = try await TransferPolicy.$bytesPerSecond.withValue(Int64(max(0, plan.bandwidthMBps ?? 0)) * 1_048_576) {
                                        try await FileTransfer.copy(input.url, to: target) {
                                            try await progress(input.path, count, run.total)
                                        }
                                    }
                                }
                                let current = try self.input(URL(fileURLWithPath: input.url.path), path: input.path)
                                if current.modified != ready.modified || current.size != ready.size {
                                    throw SillageError("Le fichier a été modifié pendant la copie.", "The file changed during copying.")
                                }
                                if downloaded && plan.offload { try? fm.evictUbiquitousItem(at: input.url) }
                                entries.append(BackupEntry(sourceID: source.id, sourceName: source.name, path: input.path,
                                    size: ready.size, modified: ready.modified, checksum: digest, storedPath: stored, salt: salt,
                                    created: input.created, mimeType: input.mimeType, sourceKind: source.kind, photoID: input.photoID, albumIDs: input.albumIDs, albumNames: input.albumNames, albumPaths: input.albumPaths, favorite: input.favorite, exportCategory: source.exportCategory, exportedAt: source.exportedAt))
                                run.copied += 1
                                metrics.transferredBytes += ready.size
                                metrics.largestFile = max(metrics.largestFile, ready.size)
                            } catch {
                                try? fm.removeItem(at: target)
                                throw error
                            }
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            if downloaded && plan.offload { try? fm.evictUbiquitousItem(at: input.url) }
                            run.issues.append("\(source.name)/\(input.path): \(error.localizedDescription)")
                            failures.append(BackupFailure(sourceID: source.id, path: input.path))
                            if let old { entries += (try? carry([old], destination: destination, version: version, to: stagedFiles, source: source, folderName: folderName)) ?? [] }
                        }
                    }
                    if !selected.isEmpty {
                        await phaseProgress(.copying, source.name, "", selected.count, selected.count)
                    }
                    if onlyRetry || !readIssues.isEmpty {
                        let retained = prior.filter { !selectedPaths.contains($0.path) }
                        entries += try carry(retained, destination: destination, version: version, to: stagedFiles, source: source, folderName: folderName)
                        if onlyRetry {
                            for path in failedPaths.subtracting(selectedPaths) {
                                failures.append(BackupFailure(sourceID: source.id, path: path))
                                run.issues.append("\(source.name)/\(path): " + SillageError(
                                    "Élément introuvable à la source.", "Item missing from source.").english)
                            }
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch let guardError as PendingBackupError { throw guardError }
                catch {
                    run.issues.append("\(source.name): \(error.localizedDescription)")
                    failures.append(BackupFailure(sourceID: source.id, path: nil))
                    let alreadyAdded = Set(entries.filter { $0.sourceID == source.id }.map(\.path))
                    entries += (try? carry(prior.filter { !alreadyAdded.contains($0.path) },
                                           destination: destination, version: version, to: stagedFiles,
                                           source: source, folderName: folderName)) ?? []
                }
            }
            if var cloud = destination.cloud, fm.fileExists(atPath: outbound.path) {
                let declared = Set(entries.filter { !$0.isDirectory }.map { namespace + "/" + $0.storedPath })
                if let pending = fm.enumerator(at: outbound, includingPropertiesForKeys: nil) {
                    for case let url as URL in pending where url.lastPathComponent.range(of: #"^\.transfer-[0-9a-f]{64}(\.json)?$"#, options: .regularExpression) != nil {
                        if !declared.contains(String(url.path.dropFirst(outbound.path.count + 1))) { try fm.removeItem(at: url) }
                    }
                }
                cloud.bandwidthBytesPerSecond = Int64(max(0, plan.bandwidthMBps ?? 0)) * 1_048_576
                try await progress(destination.name, count, run.total)
                await phaseProgress(.uploading, destination.name, "", 0, 0)
                let uploadStarted = Date()
                let issues = try await CloudProviders.publish(cloud, from: outbound, progress: activity)
                metrics.copyTime += Date().timeIntervalSince(uploadStarted)
                guard issues.isEmpty else {
                    run.issues += issues
                    throw SillageError("Téléversement incomplet.", "Upload was incomplete.")
                }
            }
            if plan.verify {
                let verificationStarted = Date()
                let candidates = entries.filter { entry in
                    !entry.isDirectory && (destination.cloud == nil || previous?.run.status != .verified ||
                        entry.storedPath.hasPrefix("Versions/\(version)/"))
                }
                for (index, entry) in candidates.enumerated() {
                    try await progress(entry.path, index, candidates.count)
                    await phaseProgress(.verifying, destination.name, entry.path, index, candidates.count)
                    let stored: URL
                    if let cloud = destination.cloud {
                        stored = restoreCache.appendingPathComponent(UUID().uuidString)
                        try fm.createDirectory(at: restoreCache, withIntermediateDirectories: true)
                        try await CloudProviders.fetchFile(cloud, relativePath: "\(namespace)/\(entry.storedPath)", to: stored)
                    } else {
                        stored = try safeURL(localName(entry.storedPath), in: stagedFiles)
                    }
                    defer { if destination.cloud != nil { try? fm.removeItem(at: stored) } }
                    do {
                        try verify(entry, at: stored, password: password, keys: &keys)
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        run.issues.append("\(entry.path): \(error.localizedDescription)")
                        failures.append(BackupFailure(sourceID: entry.sourceID, path: entry.path))
                        if destination.cloud == nil { try? fm.removeItem(at: stored) }
                    }
                }
                if !candidates.isEmpty {
                    await phaseProgress(.verifying, destination.name, "", candidates.count, candidates.count)
                }
                metrics.verifyTime = Date().timeIntervalSince(verificationStarted)
                let corrupted = Set(failures.compactMap { failure in failure.path.map { failure.sourceID.uuidString + "/" + $0 } })
                // A failed source copy may have preserved a verified previous file.
                if !corrupted.isEmpty && destination.cloud == nil {
                    entries = entries.filter { entry in
                        guard !entry.isDirectory, corrupted.contains(entry.item.id),
                              let url = try? safeURL(localName(entry.storedPath), in: stagedFiles) else { return true }
                        return fm.fileExists(atPath: url.path)
                    }
                }
            }
            for (sourceID, records) in Dictionary(grouping: entries.filter { !$0.isDirectory }, by: \.sourceID)
                where metrics.sourceCounts[sourceID] == nil {
                metrics.sourceCounts[sourceID] = records.count
            }
            run.bytes = entries.reduce(0) { $0 + $1.size }
            run.metrics = metrics
            run.failures = failures
            run.finished = Date()
            run.status = run.issues.isEmpty ? (plan.verify ? .verified : .completed) : .partial
            guard !entries.isEmpty || run.issues.isEmpty else {
                run.status = .failed
                return Snapshot(run: run, entries: [])
            }
            try await progress(destination.name, count, run.total)
            await phaseProgress(.finalizing, destination.name, "", 0, 0)
            let snapshot = Snapshot(run: run, entries: entries, localFolder: localFolder)
            try await commit(snapshot, destination: destination, stage: stage, files: stagedFiles,
                             salt: salt, key: key, activity: activity)
            committed = true
            // The new version is independently readable before any prior source removal is archived.
            if let previous {
                let failedSources = Set(failures.map(\.sourceID))
                let successful = Set(sources.filter { $0.enabled && !failedSources.contains($0.id) }.map(\.id))
                let current = Set(entries.map { $0.item.id })
                let removed = previous.entries.filter { successful.contains($0.sourceID) && !current.contains($0.item.id) }
                if !removed.isEmpty {
                    do { try await archiveRemoved(removed, previous: previous, destination: destination,
                                                 salt: salt, key: key, stage: stage, activity: activity) }
                    catch {
                        run.status = .partial
                        run.issues.append(error.localizedDescription)
                    }
                }
            }
            if plan.mode == .mirror && run.issues.isEmpty {
                do { try await updateMirror(snapshot, destination: destination, stage: stage,
                                            salt: salt, key: key, activity: activity) }
                catch {
                    run.status = .partial
                    run.issues.append(error.localizedDescription)
                    run.failures = nil
                }
            }
            if run != snapshot.run {
                try await saveCatalog(Snapshot(run: run, entries: entries, localFolder: localFolder),
                                      destination: destination, stage: stage, salt: salt, key: key, activity: activity)
            }
            try? transaction.finish()
        } catch is CancellationError {
            run.status = committed ? .partial : .stopped
            if committed { run.issues.append(SillageError("Finalisation interrompue après publication.", "Finalization interrupted after publication.").localizedDescription) }
        } catch {
            run.status = committed ? .partial : .failed
            run.issues.append(error.localizedDescription)
        }
        if run.finished == nil { run.finished = Date() }
        if !committed {
            run.failures = failures
            transaction.state.run = run
            transaction.state.entries = entries
            try? transaction.save()
        }
        return Snapshot(run: run, entries: committed ? entries : [], localFolder: committed ? localFolder : nil)
    }

    static func preflight(destination: BackupDestination, sources: [BackupSource], previous: Snapshot?,
                          activity: @escaping (String) -> Void = { _ in }) async throws -> BackupPreview {
        let stage = try workspace(destination: nil, name: UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        var summaries: [SourcePreview] = []
        var changes: [PreviewChange] = []
        var bytes: Int64 = 0
        for source in sources where source.enabled {
            try Task.checkCancellation()
            activity(source.name)
            let saved = (previous?.entries ?? []).filter { $0.sourceID == source.id && !$0.isDirectory }
            let photos = source.kind == .photos
            func logical(_ entry: BackupEntry) -> String {
                entry.photoID?.uuidString ?? entry.path
            }
            let prior = Dictionary(grouping: saved, by: logical)
            do {
                if source.requiresEncryptedDestination == true && !destination.encrypted {
                    throw SillageError("Une destination chiffrée est nécessaire pour cette source.", "This source requires an encrypted destination.")
                }
                try validateCloudSeparation(source: source, destination: destination)
                let live: [InspectionItem]
                if photos {
                    let hasLegacyPhotos = saved.contains { $0.photoID == nil && $0.path.contains("/") }
                    live = try await AppleSources.inspectPhotos(source, includeArchivePaths: hasLegacyPhotos)
                } else {
                    let (items, issues) = try await inventory(source: source, stage: stage, previous: saved,
                                                             destination: destination, activity: activity)
                    guard issues.isEmpty else { throw SillageError(issues.joined(separator: "\n"), issues.joined(separator: "\n")) }
                    live = items.filter { !$0.directory }.map {
                        InspectionItem(id: $0.path, path: $0.path, size: $0.size, modified: $0.modified, photoID: $0.photoID)
                    }
                }
                let current = Dictionary(grouping: live, by: { $0.photoID?.uuidString ?? $0.id })
                // Photo collection manifests describe the library, rather than a logical media item.
                let meaningfulPrior = prior.filter { !photos || $0.value.first?.photoID != nil }
                let legacyPrior = photos ? Dictionary(grouping: saved.filter { $0.photoID == nil }, by: \.path) : [:]
                let comparison = DisappearanceGuard.compare(previous: saved,
                    paths: Set(live.flatMap { $0.archivePaths ?? [$0.path] }), photoIDs: Set(live.compactMap(\.photoID)), photos: photos)
                let size = live.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
                bytes += size
                summaries.append(SourcePreview(sourceID: source.id, sourceName: source.name,
                    available: current.count, saved: comparison.saved, bytes: size, missing: comparison.missing.count, issues: []))
                for (id, values) in current.sorted(by: { $0.key < $1.key }) {
                    let item = values[0]
                    let legacyMatch = item.archivePaths?.flatMap { legacyPrior[$0] ?? [] } ?? []
                    let kind: ChangeKind
                    if let previous = meaningfulPrior[id] ?? (legacyMatch.isEmpty ? nil : legacyMatch) {
                        let matches = item.photoID != nil
                            ? previous.contains { $0.modified == item.modified }
                            : previous.contains { $0.size == item.size && $0.modified == item.modified }
                        kind = matches ? .unchanged : .modified
                    } else { kind = .added }
                    changes.append(PreviewChange(id: source.id.uuidString + "/current/" + id, sourceName: source.name,
                                                 path: item.path, kind: kind, size: item.size ?? 0))
                }
                for (id, items) in comparison.missing.sorted(by: { $0.key < $1.key }) {
                    let item = items[0]
                    changes.append(PreviewChange(id: DisappearanceGuard.changeID(sourceID: source.id, group: id), sourceName: source.name,
                                                 path: item.path, kind: .removed, size: item.size))
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                let savedCount = DisappearanceGuard.counts(previous: saved, current: [], photos: photos).saved
                summaries.append(SourcePreview(sourceID: source.id, sourceName: source.name, available: 0,
                    saved: savedCount, bytes: 0, missing: 0, issues: [error.localizedDescription]))
            }
        }
        return BackupPreview(sources: summaries, totalBytes: bytes, changes: changes)
    }

    static func differences(destination: BackupDestination, sources: [BackupSource],
                            previous: Snapshot?, activity: @escaping (String) -> Void) async throws -> [String] {
        let result = try await preflight(destination: destination, sources: sources, previous: previous, activity: activity)
        let issues = result.sources.flatMap(\.issues)
        guard issues.isEmpty else { throw SillageError(issues.joined(separator: "\n"), issues.joined(separator: "\n")) }
        return result.changes.filter { $0.kind == .removed }.map { "\($0.sourceName)/\($0.path)" }
    }

    static func estimate(sources: [BackupSource], destinations: [BackupDestination]) throws -> (Int64, [String]) {
        var size: Int64 = 0
        var omitted: [String] = []
        let ignored = destinations.filter { $0.cloud == nil && !$0.path.isEmpty }.compactMap { try? localRoot($0) }
        for source in sources where source.enabled {
            guard !source.path.isEmpty else { omitted.append(source.name); continue }
            do { size += try scan(URL(fileURLWithPath: source.path), excluding: source.exclusions, ignoring: ignored).reduce(0) { $0 + $1.size } }
            catch { omitted.append(source.name) }
        }
        return (size, omitted)
    }

    static func restore(_ snapshot: Snapshot, items: Set<String>, destination: BackupDestination, to folder: URL,
                        progress: @escaping Progress) async throws -> [String] {
        try await restoreWithReport(snapshot, items: items, destination: destination, to: folder,
                                    writeReport: false, progress: progress).issues
    }

    static func restoreWithReport(_ snapshot: Snapshot, items: Set<String>, destination: BackupDestination, to folder: URL,
                                  writeReport: Bool = true, includeDescendants: Bool = true,
                                  progress: @escaping Progress) async throws -> RestoreReport {
        let stage = try workspace(destination: nil, name: UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        let password = try ArchiveCrypto.password(for: destination.id)
        var keys: [Data: SymmetricKey] = [:]
        let selected = snapshot.entries.filter { entry in
            items.contains(entry.itemID) || (includeDescendants && items.contains(where: { entry.itemID.hasPrefix($0 + "/") }))
        }
        var issues: [String] = []
        var restored = 0
        var bytes: Int64 = 0
        var sourceFolders: [UUID: URL] = [:]
        var restoredDirectories: [(URL, BackupEntry)] = []
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, entry) in selected.enumerated() {
            try await progress(entry.path, index, selected.count)
            do {
                let base: URL
                if let existing = sourceFolders[entry.sourceID] { base = existing }
                else {
                    base = availableName(try safeURL(clean(entry.sourceName), in: folder))
                    try fm.createDirectory(at: base, withIntermediateDirectories: false)
                    sourceFolders[entry.sourceID] = base
                }
                let output = try safeURL(entry.path, in: base)
                if entry.isDirectory {
                    try fm.createDirectory(at: output, withIntermediateDirectories: true)
                    restoredDirectories.append((output, entry))
                    continue
                }
                let file = try await storedFile(entry, destination: destination, stage: stage)
                defer { if destination.cloud != nil { try? fm.removeItem(at: file) } }
                try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                let scratch = output.deletingLastPathComponent().appendingPathComponent(".restore-\(UUID().uuidString)")
                defer { try? fm.removeItem(at: scratch) }
                let digest: String
                if let salt = entry.salt {
                    digest = try ArchiveCrypto.readEncrypted(file, to: scratch,
                        key: existingKey(salt, password: password, keys: &keys))
                } else {
                    try fm.copyItem(at: file, to: scratch)
                    digest = try ArchiveCrypto.checksum(scratch)
                }
                guard digest == entry.checksum else { throw integrityError }
                try fm.setAttributes([.modificationDate: entry.modified], ofItemAtPath: scratch.path)
                if let created = entry.created {
                    try? fm.setAttributes([.creationDate: created], ofItemAtPath: scratch.path)
                }
                try fm.moveItem(at: scratch, to: availableName(output))
                restored += 1
                bytes += entry.size
            } catch is CancellationError { throw CancellationError() }
            catch { issues.append("\(entry.path): \(error.localizedDescription)") }
        }
        for (url, entry) in restoredDirectories.reversed() {
            try? fm.setAttributes([.modificationDate: entry.modified], ofItemAtPath: url.path)
            if let created = entry.created { try? fm.setAttributes([.creationDate: created], ofItemAtPath: url.path) }
        }
        let report = RestoreReport(folderURL: folder, requested: selected.filter { !$0.isDirectory }.count,
                                   restored: restored, bytes: bytes, issues: issues, finished: Date())
        if writeReport {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: availableName(folder.appendingPathComponent("Sauvilo-Restore-Report.json")), options: .atomic)
        }
        return report
    }

    static func verifySnapshot(_ snapshot: Snapshot, destination: BackupDestination, mode: VerificationMode = .full,
                               progress: @escaping Progress) async throws -> [String] {
        let stage = try workspace(destination: nil, name: UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        let password = try ArchiveCrypto.password(for: destination.id)
        var keys: [Data: SymmetricKey] = [:]
        let all = snapshot.entries.filter { !$0.isDirectory }
        if mode == .sample {
            // Evenly distributed, deterministic sample includes first and last payloads.
            let count = min(20, all.count)
            let sample = count == 0 ? [] : (0..<count).map { all[count == 1 ? 0 : $0 * (all.count - 1) / (count - 1)] }
            let report = try await restoreWithReport(snapshot, items: Set(sample.map { $0.item.id }),
                destination: destination, to: stage.appendingPathComponent("Restore-Test"), writeReport: false, progress: progress)
            return report.issues
        }
        let entries = all
        var issues: [String] = []
        for (index, entry) in entries.enumerated() {
            try await progress(entry.path, index, entries.count)
            do {
                if mode == .quick {
                    try validateStoredPath(entry.storedPath, cloud: destination.cloud != nil)
                    let size: Int64
                    if let cloud = destination.cloud {
                        size = try await CloudProviders.fileSize(cloud, relativePath: "\(namespace)/\(entry.storedPath)")
                    } else {
                        let file = try await storedFile(entry, destination: destination, stage: stage)
                        let attrs = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                        guard attrs.isRegularFile == true && attrs.isSymbolicLink != true else { throw integrityError }
                        size = Int64(attrs.fileSize ?? -1)
                    }
                    let expected = entry.salt == nil ? entry.size : encryptedSize(entry.size)
                    guard size == expected else { throw integrityError }
                } else {
                    let file = try await storedFile(entry, destination: destination, stage: stage)
                    defer { if destination.cloud != nil { try? fm.removeItem(at: file) } }
                    try verify(entry, at: file, password: password, keys: &keys)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { issues.append("\(entry.path): \(error.localizedDescription)") }
        }
        return issues
    }

    static func readCatalogs(destination: BackupDestination) async throws -> [Snapshot] {
        let password = try ArchiveCrypto.password(for: destination.id)
        let decoder = JSONDecoder()
        let stage = try workspace(destination: nil, name: UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        var payloads: [Data] = []
        if let cloud = destination.cloud {
            let paths = try await CloudProviders.listFiles(cloud, under: "\(namespace)/Catalog")
            for path in paths where path.hasSuffix(".json") {
                let file = stage.appendingPathComponent(UUID().uuidString)
                try await CloudProviders.fetchFile(cloud, relativePath: path, to: file)
                payloads.append(try Data(contentsOf: file))
            }
        } else {
            let root = try localRoot(destination)
            var manifests: [String: URL] = [:]
            for relative in ["Catalog", "\(privateFolder)/Catalog"] {
                let catalog = try safeURL(relative, in: root)
                if fm.fileExists(atPath: catalog.path) {
                    for file in try fm.contentsOfDirectory(at: catalog, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                        where file.pathExtension == "json" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
                        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                        if values.isRegularFile == true && values.isSymbolicLink != true {
                            manifests[file.lastPathComponent.lowercased()] = file
                        }
                    }
                }
            }
            payloads = try manifests.values.map { try Data(contentsOf: $0) }
        }
        return try payloads.map { data in
            var snapshot: Snapshot
            if let sealed = try? decoder.decode(StoredCatalog.self, from: data) {
                guard let password else { throw passwordError }
                let key = try ArchiveCrypto.key(password: password, salt: sealed.salt)
                snapshot = try decoder.decode(Snapshot.self,
                    from: AES.GCM.open(AES.GCM.SealedBox(combined: sealed.payload), using: key))
            } else { snapshot = try decoder.decode(Snapshot.self, from: data) }
            snapshot.run.destinationID = destination.id
            snapshot.run.destinationName = destination.name
            return snapshot
        }
    }

    @discardableResult
    static func expire(_ snapshots: [Snapshot], keeping kept: [Snapshot],
                       destination: BackupDestination) async throws -> [Snapshot] {
        var archived: [Snapshot] = []
        let password = try encryptionPassword(destination)
        for original in snapshots where original.run.isTrash != true {
            try Task.checkCancellation()
            var snapshot = original
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let prefix = "Trash/Versions/\(snapshot.run.id.uuidString)/\(formatter.string(from: Date()))"
            snapshot.run.isTrash = true
            snapshot.trashFolder = prefix
            for index in snapshot.entries.indices {
                let old = snapshot.entries[index].storedPath
                let relative = old.split(separator: "/").dropFirst(2).joined(separator: "/")
                snapshot.entries[index].storedPath = prefix + "/" + relative
            }
            let salt = destination.encrypted ? try ArchiveCrypto.randomSalt() : nil
            let key = try salt.flatMap { s in try password.map { try ArchiveCrypto.key(password: $0, salt: s) } }
            if let cloud = destination.cloud {
                for (old, new) in zip(original.entries, snapshot.entries) where !old.isDirectory {
                    try await CloudProviders.copyFile(cloud, fromRelativePath: "\(namespace)/\(old.storedPath)",
                                                       toRelativePath: "\(namespace)/\(new.storedPath)")
                }
                let stage = try workspace(destination: nil, name: UUID().uuidString)
                defer { try? fm.removeItem(at: stage) }
                try await commit(snapshot, destination: destination, stage: stage, files: stage, salt: salt, key: key, activity: { _ in })
            } else {
                let root = try localRoot(destination)
                let old = try snapshotFolder(original, in: root)
                try confirmSnapshotOwnership(original, folder: old)
                let target = try snapshotFolder(snapshot, in: root)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: old, to: target)
                do {
                    let payload = try catalogData(snapshot, salt: salt, key: key)
                    try payload.write(to: safeURL("\(privateFolder)/Catalog/\(snapshot.run.id.uuidString).json", in: root), options: .atomic)
                } catch {
                    try? fm.moveItem(at: target, to: old)
                    throw error
                }
                // The old portable file describes its original paths; rewrite it for the dated trash location.
                for name in ["manifest.jsonl", "manifest.jsonl.encrypted.json", "SHA256SUMS", "README-Recovery.txt"] {
                    try? fm.removeItem(at: target.appendingPathComponent(name))
                }
                try PortableManifest.write(snapshot, into: target, salt: salt, key: key)
            }
            archived.append(snapshot)
        }
        return archived
    }

    private static func archiveRemoved(_ removed: [BackupEntry], previous: Snapshot, destination: BackupDestination,
                                       salt: Data?, key: SymmetricKey?, stage: URL, activity: @escaping (String) -> Void) async throws {
        var run = BackupRun(destinationID: destination.id, destinationName: destination.name, mode: .incremental)
        run.isTrash = true
        run.status = .verified
        run.finished = Date()
        run.total = removed.count
        run.bytes = removed.reduce(0) { $0 + $1.size }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let prefix = "Trash/Removed/\(run.id.uuidString)/\(formatter.string(from: run.started))"
        let files = stage.appendingPathComponent("RemovedFiles")
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        var entries: [BackupEntry] = []
        var keys: [Data: SymmetricKey] = [:]
        let password = try encryptionPassword(destination)
        for entry in removed {
            var copy = entry
            // Source UUID namespace prevents collisions between identical source labels.
            let relative = entry.salt == nil ? "\(clean(entry.sourceName)) \(entry.sourceID.uuidString)/\(entry.path)" : UUID().uuidString
            copy.storedPath = prefix + "/" + relative
            if let cloud = destination.cloud {
                if !entry.isDirectory {
                    try await CloudProviders.copyFile(cloud, fromRelativePath: "\(namespace)/\(entry.storedPath)",
                                                       toRelativePath: "\(namespace)/\(copy.storedPath)")
                }
            } else if !entry.isDirectory {
                let origin = try safeURL(entry.storedPath, in: localRoot(destination))
                let target = try safeURL(relative, in: files)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try verify(entry, at: origin, password: password, keys: &keys)
                if clonefile(origin.path, target.path, 0) != 0 { try fm.copyItem(at: origin, to: target) }
            } else if entry.salt == nil {
                try fm.createDirectory(at: safeURL(relative, in: files), withIntermediateDirectories: true)
            }
            entries.append(copy)
        }
        let trash = Snapshot(run: run, entries: entries, localFolder: formatter.string(from: run.started), trashFolder: prefix)
        try await commit(trash, destination: destination, stage: stage.appendingPathComponent("TrashCommit"),
                         files: files, salt: salt, key: key, activity: activity)
    }

    private static func encryptedSize(_ plain: Int64) -> Int64 {
        let blocks = (plain + 1_048_575) / 1_048_576
        return 8 + plain + blocks * 32 + 32
    }

    private static func inventory(source: BackupSource, stage: URL, previous: [BackupEntry],
                                  destination: BackupDestination, activity: @escaping (String) -> Void,
                                  assetProgress: @escaping (String, Int, Int) async throws -> Void = { _, _, _ in }) async throws -> ([Input], [String]) {
        var origin = URL(fileURLWithPath: source.path)
        var issues: [String] = []
        if let cloud = source.cloud {
            origin = try prepareSource(source, in: stage)
            if source.kind == .gmail {
                issues = try await CloudProviders.stageGmail(cloud, into: origin, progress: activity)
            } else {
                issues = try await CloudProviders.download(cloud, into: origin, progress: activity)
            }
        } else {
            switch source.kind {
            case .photos:
                origin = try prepareSource(source, in: stage)
                let plain = previous.first { !$0.isDirectory && $0.salt == nil }
                let cache = destination.cloud == nil ? plain.flatMap { item in
                    try? safeURL(item.storedPath.split(separator: "/").prefix(3).joined(separator: "/"),
                                 in: localRoot(destination))
                } : nil
                issues = try await AppleSources.stagePhotos(into: origin, includeEdits: source.includeEdits,
                    includeShared: source.includeShared, includeHidden: source.includeHidden,
                    includeImages: source.includeImages, includeVideos: source.includeVideos,
                    albumFilter: source.albumFilter, progress: activity, cacheRoot: cache, assetProgress: assetProgress)
            case .contacts:
                origin = try prepareSource(source, in: stage)
                try await AppleSources.stageContacts(into: origin, icloudOnly: source.appleAccountOnly == true, containerIDs: source.appleContainerIDs)
            case .calendars:
                origin = try prepareSource(source, in: stage)
                try await AppleSources.stageCalendars(into: origin, icloudOnly: source.appleAccountOnly == true, containerIDs: source.appleContainerIDs)
            case .reminders:
                origin = try prepareSource(source, in: stage)
                issues = try await RemindersSources.stage(into: origin, icloudOnly: source.appleAccountOnly == true,
                    containerIDs: source.appleContainerIDs, progress: { detail in
                        try await assetProgress(detail, 0, 0)
                        activity(detail)
                    })
            case .notes:
                origin = try prepareSource(source, in: stage)
                issues = try await NotesSources.stage(into: origin, icloudOnly: source.appleAccountOnly == true,
                    containerIDs: source.appleContainerIDs, progress: { detail in
                        try await assetProgress(detail, 0, 0)
                        activity(detail)
                    })
            case .mail:
                origin = try prepareSource(source, in: stage)
                issues = try await MailSources.stage(into: origin, icloudOnly: source.appleAccountOnly == true,
                    containerIDs: source.appleContainerIDs, progress: { detail in
                        try await assetProgress(detail, 0, 0)
                        activity(detail)
                    })
            case .safariBookmarks:
                origin = try prepareSource(source, in: stage)
                try SafariBookmarksSource.stage(from: URL(fileURLWithPath: source.path), into: origin)
            case .folder, .icloudDrive, .icloudMail, .exportArchive, .googleDrive, .gmail, .amazonS3:
                guard !source.path.isEmpty else {
                    throw SillageError("La source n’est pas configurée.", "Source is not configured.")
                }
            }
        }
        let isStaged = origin.path.hasPrefix(stage.path + "/")
        let ignored = destination.cloud == nil && !isStaged ? [try localRoot(destination)] : []
        var exclusions = source.exclusions
        if isStaged && source.kind == .photos {
            exclusions += [".sillage-photo-*", ".sauvilo-photo-old-*"]
        }
        var inputs = try scan(origin, excluding: exclusions, ignoring: ignored)
        if isStaged {
            // The birth time of a staging file is not the creation date of the source data.
            for index in inputs.indices { inputs[index].created = nil }
        }
        if source.kind == .photos { applyPhotoMetadata(to: &inputs) }
        return (inputs, issues)
    }

    private static func scan(_ root: URL, excluding patterns: [String], ignoring roots: [URL]) throws -> [Input] {
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let ignored = roots.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        guard !ignored.contains(where: { root.path == $0 || root.path.hasPrefix($0 + "/") }) else {
            throw SillageError("La source se trouve dans l’archive de sauvegarde.", "Source is inside the backup archive.")
        }
        let values = try root.resourceValues(forKeys: fileKeys)
        if values.isDirectory != true { return [try input(root, path: root.lastPathComponent)] }
        var enumerationError: Error?
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(fileKeys), errorHandler: { _, error in
            enumerationError = error
            return false
        }) else {
            throw SillageError("Impossible de parcourir le dossier.", "Unable to enumerate the folder.")
        }
        var inputs: [Input] = []
        let prefix = root.path == "/" ? "/" : root.path + "/"
        for case let url as URL in files {
            try Task.checkCancellation()
            let metadata = try url.resourceValues(forKeys: fileKeys)
            if metadata.isSymbolicLink == true { files.skipDescendants(); continue }
            let normalized = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard normalized.hasPrefix(prefix) else { throw unsafePath }
            let path = String(normalized.dropFirst(prefix.count))
            if ignored.contains(where: { normalized == $0 || normalized.hasPrefix($0 + "/") }) || excluded(path, by: patterns) {
                files.skipDescendants()
                continue
            }
            if metadata.isDirectory == true || metadata.isRegularFile == true || metadata.isUbiquitousItem == true {
                inputs.append(try input(url, path: path, values: metadata))
            }
        }
        if let enumerationError { throw enumerationError }
        // Parents precede their children when restoring selected directory trees.
        return inputs.sorted { $0.path < $1.path }
    }

    private static func input(_ url: URL, path: String, values: URLResourceValues? = nil) throws -> Input {
        let values = try values ?? url.resourceValues(forKeys: fileKeys)
        let directory = values.isDirectory == true
        return Input(url: url, path: path, size: directory ? 0 : Int64(values.fileSize ?? 0),
                     modified: values.contentModificationDate ?? Date(timeIntervalSince1970: 0), directory: directory,
                     created: values.creationDate,
                     mimeType: directory ? nil : (values.contentType?.preferredMIMEType ?? mimeType(for: path)))
    }

    private static func mimeType(for path: String) -> String? {
        let ext = (path as NSString).pathExtension
        if ext.caseInsensitiveCompare("eml") == .orderedSame { return "message/rfc822" }
        guard !ext.isEmpty else { return nil }
        return UTType(filenameExtension: ext)?.preferredMIMEType
    }

    private static func photoMetadata(at url: URL) -> PhotoMetadata.Photo? {
        let metadataKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: metadataKeys), values.isRegularFile == true,
              values.isSymbolicLink != true, let size = values.fileSize, (1...524_288).contains(size),
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode(PhotoMetadata.self, from: data))?.photo
    }

    private static func applyPhotoMetadata(to inputs: inout [Input]) {
        var photoByFolder: [String: PhotoMetadata.Photo] = [:]
        for input in inputs where !input.directory && input.url.lastPathComponent == "metadata.json" {
            photoByFolder[(input.path as NSString).deletingLastPathComponent] = photoMetadata(at: input.url)
        }
        for index in inputs.indices {
            let path = inputs[index].path as NSString
            let folder = inputs[index].directory ? path as String : path.deletingLastPathComponent
            guard let photo = photoByFolder[folder] else { continue }
            inputs[index].created = photo.creationDate
            inputs[index].photoID = photo.identity?.id
            inputs[index].albumIDs = photo.albumIDs
            inputs[index].albumNames = photo.albumNames
            inputs[index].albumPaths = photo.albumPaths
            inputs[index].favorite = photo.favorite
            if let format = photo.resources?.first(where: { $0.file == path.lastPathComponent })?.contentType,
               let recognized = UTType(format)?.preferredMIMEType {
                inputs[index].mimeType = recognized
            }
        }
    }

    static func browserItems(in snapshot: Snapshot, localDestination: BackupDestination?,
                             sourceKinds: [UUID: SourceKind], includesPhotoPresentation: Bool = false) -> [RestoreItem] {
        let root = localDestination.flatMap { try? localRoot($0) }
        var archivedPhotoMetadata: [String: PhotoMetadata.Photo] = [:]
        if let root {
            for entry in snapshot.entries {
                guard !Task.isCancelled else { return [] }
                let kind = entry.sourceKind ?? sourceKinds[entry.sourceID]
                guard includesPhotoPresentation || entry.created == nil, entry.salt == nil, !entry.isDirectory,
                      kind == .photos || kind == nil,
                      (entry.path as NSString).lastPathComponent == "metadata.json",
                      let url = try? safeURL(entry.storedPath, in: root)
                else { continue }
                let key = entry.sourceID.uuidString + "/" + (entry.path as NSString).deletingLastPathComponent
                archivedPhotoMetadata[key] = photoMetadata(at: url)
            }
        }
        var items: [RestoreItem] = []
        items.reserveCapacity(snapshot.entries.count)
        for entry in snapshot.entries {
            guard !Task.isCancelled else { return [] }
            var item = entry.item
            item.sourceKind = item.sourceKind ?? sourceKinds[entry.sourceID]
            item.mimeType = item.isDirectory ? nil : (item.mimeType ?? mimeType(for: item.path))
            if includesPhotoPresentation || item.created == nil, item.sourceKind == nil || item.sourceKind == .photos {
                let path = entry.path as NSString
                let key = entry.sourceID.uuidString + "/" + (entry.isDirectory ? entry.path : path.deletingLastPathComponent)
                if let photo = archivedPhotoMetadata[key] {
                    item.created = item.created ?? photo.creationDate
                    item.sourceKind = .photos
                    item.photoID = item.photoID ?? photo.identity?.id
                    item.albumIDs = item.albumIDs ?? photo.albumIDs
                    item.albumNames = item.albumNames ?? photo.albumNames
                    item.albumPaths = item.albumPaths ?? photo.albumPaths
                    item.favorite = item.favorite ?? photo.favorite
                    if let resource = photo.resources?.first(where: { $0.file == path.lastPathComponent }) {
                        item.photoOriginalFilename = resource.originalFilename
                        item.photoResourceType = resource.photoKitResourceType
                        item.mimeType = UTType(resource.contentType)?.preferredMIMEType ?? item.mimeType
                    }
                }
            }
            items.append(item)
        }
        return items
    }

    static func localPreviewFile(_ entry: BackupEntry, destination: BackupDestination) throws -> URL? {
        guard destination.cloud == nil, !entry.isDirectory, entry.salt == nil else { return nil }
        try validateStoredPath(entry.storedPath)
        let url = try safeURL(entry.storedPath, in: localRoot(destination))
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values.isRegularFile == true && values.isSymbolicLink != true ? url : nil
    }

    private static func excluded(_ path: String, by patterns: [String]) -> Bool {
        patterns.contains { pattern in
            !pattern.isEmpty && (path == pattern || path.hasPrefix(pattern + "/") ||
            fnmatch(pattern, path, FNM_PATHNAME) == 0 ||
            (!pattern.contains("/") && fnmatch(pattern, (path as NSString).lastPathComponent, 0) == 0))
        }
    }

    private static func sourceStillMatches(_ input: Input, old: BackupEntry) throws -> Bool {
        let origin = try input.url.resourceValues(forKeys: fileKeys)
        if origin.isUbiquitousItem == true && origin.ubiquitousItemDownloadingStatus == .notDownloaded { return true }
        return try ArchiveCrypto.checksum(input.url) == old.checksum
    }

    private static func validateCloudSeparation(source: BackupSource, destination: BackupDestination) throws {
        if source.kind != .gmail, let cloud = source.cloud, let target = destination.cloud, overlaps(cloud, target) {
            throw SillageError("Choisissez une destination cloud différente de la source.",
                               "Choose a cloud destination different from the source.")
        }
    }

    private static func overlaps(_ source: CloudProviders.Configuration, _ target: CloudProviders.Configuration) -> Bool {
        guard source.kind == target.kind else { return false }
        if source.kind == .amazonS3 {
            func service(_ config: CloudProviders.Configuration) -> String {
                guard let text = config.endpoint, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let url = URLComponents(string: text) else { return "aws" }
                let host = (url.host ?? "").lowercased()
                if (host == "s3.amazonaws.com" || host.range(of: #"^s3[.-][a-z0-9-]+\.amazonaws\.com$"#, options: .regularExpression) != nil),
                   url.path.isEmpty || url.path == "/" { return "aws" }
                return (url.scheme ?? "https").lowercased() + "://" + host + (url.port.map { ":\($0)" } ?? "") + url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
            guard service(source) == service(target) else { return false }
        }
        func location(_ config: CloudProviders.Configuration) -> String {
            let trimmed = config.location.trimmingCharacters(in: .whitespacesAndNewlines)
            return config.kind == .googleDrive && trimmed.isEmpty ? "root" : trimmed
        }
        guard location(source) == location(target) else { return false }
        let slashes = CharacterSet(charactersIn: "/")
        let origin = source.prefix.trimmingCharacters(in: slashes)
        let destination = target.prefix.trimmingCharacters(in: slashes)
        return origin.isEmpty || origin == destination || destination.hasPrefix(origin + "/")
    }

    private static func materialize(_ url: URL) async throws -> Bool {
        let initial = try url.resourceValues(forKeys: fileKeys)
        guard initial.isUbiquitousItem == true, initial.ubiquitousItemDownloadingStatus == .notDownloaded else {
            return false
        }
        try fm.startDownloadingUbiquitousItem(at: url)
        let deadline = Date().addingTimeInterval(30 * 60)
        while Date() < deadline {
            try Task.checkCancellation()
            let status = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [
                .ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey
            ])
            if let error = status.ubiquitousItemDownloadingError { throw error }
            if status.ubiquitousItemDownloadingStatus == .current { return true }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw SillageError("Le téléchargement iCloud n’a pas abouti.", "The iCloud download did not complete.")
    }

    private static func carry(_ prior: [BackupEntry], destination: BackupDestination, version: String,
                              to folder: URL, source: BackupSource, folderName: String) throws -> [BackupEntry] {
        guard destination.cloud == nil else { return prior }
        return try prior.map { entry in
            var item = entry
            try validateStoredPath(item.storedPath)
            let relative = item.salt == nil
                ? "\(folderName)/\(item.path)" : (item.storedPath as NSString).lastPathComponent
            item.storedPath = "Versions/\(version)/\(relative)"
            item.sourceName = source.name
            item.exportCategory = source.exportCategory
            item.exportedAt = source.exportedAt
            let new = try safeURL(relative, in: folder)
            if item.isDirectory {
                if item.salt == nil && !destination.encrypted {
                    try fm.createDirectory(at: new, withIntermediateDirectories: true)
                }
            } else {
                let old = try safeURL(entry.storedPath, in: localRoot(destination))
                try fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !fm.fileExists(atPath: new.path) {
                    if clonefile(old.path, new.path, 0) != 0 {
                        try fm.copyItem(at: old, to: new)
                    }
                }
            }
            return item
        }
    }

    private static func commit(_ snapshot: Snapshot, destination: BackupDestination, stage: URL, files: URL,
                               salt: Data?, key: SymmetricKey?, activity: @escaping (String) -> Void) async throws {
        let payload = try catalogData(snapshot, salt: salt, key: key)
        let version = snapshot.run.id.uuidString
        if let cloud = destination.cloud {
            let manifestStage = stage.appendingPathComponent("Manifest")
            let portable = manifestStage.appendingPathComponent("\(namespace)/Manifests/\(version)")
            try fm.createDirectory(at: portable, withIntermediateDirectories: true)
            try PortableManifest.writeRemote(snapshot, into: portable, salt: salt, key: key)
            let container = manifestStage.appendingPathComponent("\(namespace)/Catalog")
            try fm.createDirectory(at: container, withIntermediateDirectories: true)
            try payload.write(to: container.appendingPathComponent("\(version).json"), options: .atomic)
            let errors = try await CloudProviders.publish(cloud, from: manifestStage, progress: activity)
            if !errors.isEmpty { throw SillageError(errors.joined(separator: "\n"), errors.joined(separator: "\n")) }
            return
        }
        let root = try localRoot(destination)
        let catalog = try safeURL("\(privateFolder)/Catalog", in: root)
        let committed = try snapshotFolder(snapshot, in: root)
        try fm.createDirectory(at: committed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: catalog, withIntermediateDirectories: true)
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        // Failed transfers never become undeclared payloads in a published partial version.
        let declaredPayloads = Set(snapshot.entries.compactMap { try? localName($0.storedPath) })
        if let pending = fm.enumerator(at: files, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in pending where url.lastPathComponent.range(of: #"^\.transfer-[0-9a-f]{64}(\.json)?$"#, options: .regularExpression) != nil {
                let path = String(url.path.dropFirst(files.path.count + 1))
                if !declaredPayloads.contains(path) { try fm.removeItem(at: url) }
            }
        }
        try PortableManifest.write(snapshot, into: files, salt: salt, key: key)
        try Data(version.utf8).write(to: files.appendingPathComponent(archiveMarker), options: .atomic)
        var orphan: URL?
        if fm.fileExists(atPath: committed.path) {
            // An earlier process may have stopped between atomic folder publication and catalogue publication.
            // Only our own version marker authorizes quarantining this unpublished folder.
            try confirmSnapshotOwnership(snapshot, folder: committed)
            let pending = try safeURL("\(privateFolder)/Interrupted/\(version)-\(UUID().uuidString)", in: root)
            try fm.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: committed, to: pending)
            orphan = pending
        }
        do { try fm.moveItem(at: files, to: committed) }
        catch {
            if let orphan { try? fm.moveItem(at: orphan, to: committed) }
            throw error
        }
        do {
            try payload.write(to: catalog.appendingPathComponent("\(version).json"), options: .atomic)
        } catch {
            try? fm.removeItem(at: committed)
            throw error
        }
        if let orphan { try? fm.removeItem(at: orphan) }
        concealLegacyMetadata(in: root)
        if snapshot.run.isTrash != true { updateLatestLink(for: snapshot, root: root) }
    }

    private static func saveCatalog(_ snapshot: Snapshot, destination: BackupDestination, stage: URL,
                                    salt: Data?, key: SymmetricKey?, activity: @escaping (String) -> Void) async throws {
        let payload = try catalogData(snapshot, salt: salt, key: key)
        if let cloud = destination.cloud {
            let folder = stage.appendingPathComponent("FinalCatalog")
            let target = folder.appendingPathComponent("\(namespace)/Catalog/\(snapshot.run.id.uuidString).json")
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: target, options: .atomic)
            let issues = try await CloudProviders.publish(cloud, from: folder, progress: activity)
            if !issues.isEmpty { throw SillageError(issues.joined(separator: "\n"), issues.joined(separator: "\n")) }
        } else {
            let root = try localRoot(destination)
            try payload.write(to: safeURL("\(privateFolder)/Catalog/\(snapshot.run.id.uuidString).json", in: root), options: .atomic)
        }
    }

    private static func catalogData(_ snapshot: Snapshot, salt: Data?, key: SymmetricKey?) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(snapshot)
        guard let salt, let key else { return payload }
        guard let combined = try AES.GCM.seal(payload, using: key).combined else { throw integrityError }
        return try encoder.encode(StoredCatalog(salt: salt, payload: combined))
    }

    private static func updateMirror(_ snapshot: Snapshot, destination: BackupDestination, stage: URL,
                                     salt: Data?, key: SymmetricKey?, activity: @escaping (String) -> Void) async throws {
        let payload = try catalogData(snapshot, salt: salt, key: key)
        if let cloud = destination.cloud {
            let mirrorStage = stage.appendingPathComponent("Mirror")
            let container = mirrorStage.appendingPathComponent(namespace)
            try fm.createDirectory(at: container, withIntermediateDirectories: true)
            try payload.write(to: container.appendingPathComponent("Mirror.json"), options: .atomic)
            let issues = try await CloudProviders.publish(cloud, from: mirrorStage, progress: activity)
            if !issues.isEmpty { throw SillageError(issues.joined(separator: "\n"), issues.joined(separator: "\n")) }
            return
        }

        let root = try localRoot(destination)
        let manifest = try safeURL("\(privateFolder)/Mirror.json", in: root)
        try payload.write(to: manifest, options: .atomic)
        try publishLink(named: "Mirror", pointingTo: snapshot, in: root)
    }

    private static func updateLatestLink(for snapshot: Snapshot, root: URL) {
        let labels = ["Dernière sauvegarde", "Latest Backup"]
        let existing = labels.first { label in
            let url = root.appendingPathComponent(label)
            return (try? fm.destinationOfSymbolicLink(atPath: url.path)).map(isVersionLink) == true
        }
        let label = existing ?? (SauviloLocale.french ? labels[0] : labels[1])
        try? publishLink(named: label, pointingTo: snapshot, in: root)
    }

    private static func isVersionLink(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0] == "Versions" &&
            (UUID(uuidString: String(parts[1])) != nil || isDatedFolder(String(parts[1])))
    }

    private static func publishLink(named label: String, pointingTo snapshot: Snapshot, in root: URL) throws {
        let target = "Versions/\(snapshot.localFolder ?? snapshot.run.id.uuidString)"
        guard isVersionLink(target) else { throw unsafePath }
        let link = root.appendingPathComponent(label)
        if let current = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            guard isVersionLink(current) else { return }
        } else if fm.fileExists(atPath: link.path) { return }

        let pending = root.appendingPathComponent(".link-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: pending) }
        guard (try? fm.createSymbolicLink(atPath: pending.path, withDestinationPath: target)) != nil else { return }
        if Darwin.rename(pending.path, link.path) != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private static func concealLegacyMetadata(in root: URL) {
        for name in ["Catalog", "Mirror.json"] {
            var url = root.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path), (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            else { continue }
            var values = URLResourceValues()
            values.isHidden = true
            try? url.setResourceValues(values)
        }
    }

    static func folderInFinder(for destination: BackupDestination, snapshot: Snapshot? = nil) throws -> URL {
        guard destination.cloud == nil else { throw unavailable }
        let root = try localRoot(destination)
        if let snapshot {
            let folder = try snapshotFolder(snapshot, in: root)
            guard fm.fileExists(atPath: folder.path) else { throw unavailable }
            try confirmSnapshotOwnership(snapshot, folder: folder)
            return folder
        }
        return fm.fileExists(atPath: root.path) ? root : root.deletingLastPathComponent()
    }

    private static func newLocalFolder(destination: BackupDestination, date: Date) throws -> String {
        let root = try localRoot(destination)
        let versions = try safeURL("Versions", in: root)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = formatter.string(from: date)
        var candidate = base
        var index = 2
        while fm.fileExists(atPath: versions.appendingPathComponent(candidate).path) {
            candidate = "\(base) (\(index))"
            index += 1
        }
        return candidate
    }

    private static func isDatedFolder(_ name: String) -> Bool {
        name.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}\.[0-9]{2}\.[0-9]{2}( \([0-9]+\))?$"#,
                   options: .regularExpression) != nil
    }

    private static func snapshotFolder(_ snapshot: Snapshot, in root: URL) throws -> URL {
        if let trash = snapshot.trashFolder {
            try validateStoredPath(trash + "/placeholder", cloud: false)
            guard snapshot.run.isTrash == true else { throw unsafePath }
            return try safeURL(trash, in: root)
        }
        if let folder = snapshot.localFolder {
            guard isDatedFolder(folder) else { throw unsafePath }
            return try safeURL("Versions/\(folder)", in: root)
        }
        return try safeURL("Versions/\(snapshot.run.id.uuidString)", in: root)
    }

    private static func confirmSnapshotOwnership(_ snapshot: Snapshot, folder: URL) throws {
        let metadata = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard metadata.isDirectory == true && metadata.isSymbolicLink != true else { throw unsafePath }
        guard snapshot.localFolder != nil else { return }
        let marker = try safeURL(archiveMarker, in: folder)
        let values = try marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true && values.isSymbolicLink != true && values.fileSize == 36,
              try Data(contentsOf: marker) == Data(snapshot.run.id.uuidString.utf8) else { throw unsafePath }
    }

    private static func storedFile(_ entry: BackupEntry, destination: BackupDestination, stage: URL) async throws -> URL {
        try validateStoredPath(entry.storedPath, cloud: destination.cloud != nil)
        if let cloud = destination.cloud {
            let file = stage.appendingPathComponent(UUID().uuidString)
            try await CloudProviders.fetchFile(cloud, relativePath: "\(namespace)/\(entry.storedPath)", to: file)
            return file
        }
        return try safeURL(entry.storedPath, in: localRoot(destination))
    }

    private static func verify(_ entry: BackupEntry, at file: URL, password: String?,
                               keys: inout [Data: SymmetricKey]) throws {
        let digest: String
        if let salt = entry.salt {
            digest = try ArchiveCrypto.readEncrypted(file, to: nil,
                key: existingKey(salt, password: password, keys: &keys))
        } else { digest = try ArchiveCrypto.checksum(file) }
        guard digest == entry.checksum else { throw integrityError }
    }

    private static func existingKey(_ salt: Data, password: String?,
                                    keys: inout [Data: SymmetricKey]) throws -> SymmetricKey {
        if let saved = keys[salt] { return saved }
        guard let password else { throw passwordError }
        let key = try ArchiveCrypto.key(password: password, salt: salt)
        keys[salt] = key
        return key
    }

    private static func encryptionPassword(_ destination: BackupDestination) throws -> String? {
        guard destination.encrypted else { return try ArchiveCrypto.password(for: destination.id) }
        guard let password = try ArchiveCrypto.password(for: destination.id) else { throw passwordError }
        return password
    }

    private static let unavailable = SillageError("Destination indisponible.", "Destination is unavailable.")
    private static let unsafePath = SillageError("Chemin de sauvegarde invalide.", "Invalid backup path.")
    private static let passwordError = SillageError("Définissez le mot de passe de cette archive.",
                                                   "Set the password for this archive.")
    private static let integrityError = SillageError("La vérification d’intégrité a échoué.",
                                                    "Integrity verification failed.")

    private static func localRoot(_ destination: BackupDestination) throws -> URL {
        var directory: ObjCBool = false
        guard !destination.path.isEmpty, fm.fileExists(atPath: destination.path, isDirectory: &directory),
              directory.boolValue else { throw unavailable }
        let root = URL(fileURLWithPath: destination.path, isDirectory: true).standardizedFileURL
            .resolvingSymlinksInPath().appendingPathComponent(namespace, isDirectory: true)
        if (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw unsafePath }
        return root
    }

    private static func workspace(destination: BackupDestination?, name: String) throws -> URL {
        let parent: URL
        if let destination, destination.cloud == nil {
            parent = try safeURL("\(privateFolder)/Staging", in: localRoot(destination))
        }
        else { parent = fm.temporaryDirectory.appendingPathComponent(namespace, isDirectory: true) }
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        return folder
    }

    private static func prepareSource(_ source: BackupSource, in stage: URL) throws -> URL {
        let folder = try safeURL("Sources/\(source.id.uuidString)", in: stage)
        guard (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { throw unsafePath }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func discardStagedSource(at folder: URL) throws {
        let parent = folder.deletingLastPathComponent()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let values = try folder.resourceValues(forKeys: keys)
        guard values.isDirectory == true, values.isSymbolicLink != true,
              try parent.resourceValues(forKeys: keys).isSymbolicLink != true else { throw unsafePath }
        try fm.removeItem(at: folder)
    }

    private static func clean(_ name: String) -> String {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\"\\*?<>|"))
        let result = name.components(separatedBy: forbidden).joined(separator: "–")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var shortened = ""
        var bytes = 0
        for character in result {
            let count = String(character).utf8.count
            guard bytes + count <= 180 else { break }
            shortened.append(character)
            bytes += count
        }
        return shortened.isEmpty ? "Source" : shortened
    }

    private static func cloudSourceFolder(_ source: BackupSource) -> String {
        clean(source.name) + " " + source.id.uuidString.prefix(8)
    }

    private static func sourceFolderNames(_ sources: [BackupSource]) -> [UUID: String] {
        var used: Set<String> = ["manifest.jsonl", "manifest.jsonl.encrypted.json", "sha256sums", "readme-recovery.txt"]
        var names: [UUID: String] = [:]
        let locale = Locale(identifier: "en_US_POSIX")
        for source in sources where source.enabled {
            let base = clean(source.name)
            var value = base
            var index = 2
            while !used.insert(value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)).inserted {
                value = "\(base) (\(index))"
                index += 1
            }
            names[source.id] = value
        }
        return names
    }

    private static func safeURL(_ path: String, in base: URL) throws -> URL {
        guard !path.hasPrefix("/"), !path.contains("\0") else { throw unsafePath }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw unsafePath }
        let dest = parts.reduce(base) { $0.appendingPathComponent(String($1)) }
        let parent = base.resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = dest.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolved.hasPrefix(parent == "/" ? "/" : parent + "/") else { throw unsafePath }
        return dest
    }

    private static func validateStoredPath(_ path: String, cloud: Bool = false) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let version = parts.count >= 3 && parts[0] == "Versions" &&
            (UUID(uuidString: String(parts[1])) != nil || (!cloud && isDatedFolder(String(parts[1]))))
        let trash = parts.count >= 5 && parts[0] == "Trash" && ["Removed", "Versions"].contains(String(parts[1])) &&
            UUID(uuidString: String(parts[2])) != nil && isDatedFolder(String(parts[3]))
        guard version || trash,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !path.contains("\0") else { throw unsafePath }
    }

    private static func localName(_ path: String) throws -> String {
        try validateStoredPath(path)
        return path.split(separator: "/").dropFirst(2).joined(separator: "/")
    }

    private static func availableName(_ url: URL) -> URL {
        if !fm.fileExists(atPath: url.path) { return url }
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
        var number = 2
        var candidate: URL
        repeat {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(name) \(number)\(ext)")
            number += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }
}
