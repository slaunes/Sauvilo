import Foundation

@main
struct Smoke {
    private let files = FileManager.default
    private let progress: BackupEngine.Progress = { _, _, _ in }
    private let activity: (String) -> Void = { _ in }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func main() async {
        do { try await Smoke().run() }
        catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private func run() async throws {
        let root = files.temporaryDirectory.appendingPathComponent("Sauvilo-Smoke-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        try await accountSelection(in: root)
        try scheduleTimes()
        let sourceFolder = try directory("Input", in: root)
        let destinationFolder = try directory("Output", in: root)
        let previousOutput = try directory("Restore Earlier", in: root)
        let damagedOutput = try directory("Restore Damaged", in: root)
        let currentOutput = try directory("Restore Current", in: root)

        let nested = try directory("Nested", in: sourceFolder)
        let document = nested.appendingPathComponent("Devis échantillon.txt")
        let deleted = sourceFolder.appendingPathComponent("Supprimé.txt")
        let unchanged = sourceFolder.appendingPathComponent("Identique.txt")
        let ignored = nested.appendingPathComponent("ignore.tmp")
        let initialDate = Date(timeIntervalSince1970: 1_760_000_000)
        let original = "ancienne version"
        let newest = "nouvelle version vérifiée"
        try write(original, to: document, date: initialDate)
        let creation = initialDate.addingTimeInterval(-86_400)
        try files.setAttributes([.creationDate: creation], ofItemAtPath: document.path)
        try write("fichier supprimé", to: deleted, date: initialDate)
        try write("fichier inchangé", to: unchanged, date: initialDate)
        try write("fichier exclu", to: ignored, date: initialDate)

        var source = BackupSource(name: "Documents test", kind: .folder, path: sourceFolder.path)
        source.exclusions = ["*.tmp"]
        let destination = BackupDestination(name: "Destination test", path: destinationFolder.path)
        var plan = BackupPlan()
        plan.mode = .full
        plan.verify = true
        var progressEvents: [(phase: OperationPhase, context: String, done: Int, total: Int)] = []
        var baseline = await BackupEngine.run(destination: destination, sources: [source], plan: plan,
            previous: nil, progress: progress, activity: activity, phaseProgress: { phase, context, _, done, total in
                progressEvents.append((phase: phase, context: context, done: done, total: total))
            })
        let copies = progressEvents.filter { $0.phase == .copying }
        let checks = progressEvents.filter { $0.phase == .verifying }
        try expect(progressEvents.first?.phase == .preparing && progressEvents.last?.phase == .finalizing,
                   "Backup preparation or finalization was omitted.")
        try expect(copies.map(\.done) == [0, 1, 2, 3, 4] && copies.allSatisfy { $0.total == 4 && $0.context == source.name },
                   "Copy progress should report all source entries in order.")
        try expect(checks.map(\.done) == [0, 1, 2, 3] && checks.allSatisfy { $0.total == 3 },
                   "Verification progress should count files only.")
        print("PASS: progress reports preparation, a complete copy sequence, verification, and finalization")
        try expect(baseline.run.status == .verified, "First backup is not verified: \(baseline.run.issues)")
        try expect(baseline.run.copied == 3, "First run should copy three files; copied \(baseline.run.copied).")
        try expect(!baseline.entries.contains(where: { $0.path == "Nested/ignore.tmp" }), "An excluded temporary file was backed up.")

        let published = try BackupEngine.folderInFinder(for: destination, snapshot: baseline)
        let portableJSONL = try String(contentsOf: published.appendingPathComponent("manifest.jsonl"), encoding: .utf8)
        let lines = portableJSONL.split(separator: "\n")
        try expect(lines.count == baseline.entries.count + 1, "The portable manifest must contain a header and each entry.")
        let header = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any]
        try expect(header?["schema"] as? String == "com.sauvilo.portable-manifest",
                   "The portable manifest needs an explicit schema.")
        try expect(files.fileExists(atPath: published.appendingPathComponent("README-Recovery.txt").path),
                   "The archive did not contain recovery instructions.")
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        check.currentDirectoryURL = published
        check.arguments = ["-a", "256", "-c", "--strict", "SHA256SUMS"]
        check.standardOutput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        try check.run()
        check.waitUntilExit()
        try expect(check.terminationStatus == 0, "Portable checksums must be readable by shasum without Sauvilo.")
        var defaultPolicy = BackupPlan()
        try expect(defaultPolicy.archivesAllVersions && defaultPolicy.mode == .incremental,
                   "The default backup policy must be incremental with all versions archived.")
        defaultPolicy.keepAllVersions = false
        try expect(!defaultPolicy.archivesAllVersions, "An explicit retention policy must be respected.")
        let legacyPlan = try JSONEncoder().encode(BackupPlan())
        let migratedPlan = try JSONDecoder().decode(BackupPlan.self, from: legacyPlan)
        try expect(migratedPlan.archivesAllVersions, "A missing archive setting should default to preserving all versions.")
        print("PASS: portable JSONL catalogue, external SHA256SUMS verification and archive-by-default policy")

        let firstDocument = try entry("Nested/Devis échantillon.txt", in: baseline)
        try expect(firstDocument.created == creation && firstDocument.mimeType == "text/plain" &&
                   firstDocument.sourceKind == .folder, "The new catalogue did not store source metadata.")
        let indexed = BackupEngine.browserItems(in: baseline, localDestination: destination, sourceKinds: [:])
        let indexedDocument = indexed.first { $0.id == firstDocument.itemID }
        try expect(indexedDocument?.created == creation && indexedDocument?.modified == initialDate &&
                   indexedDocument?.size == Int64(original.utf8.count), "Incorrect browser metadata for this snapshot.")
        let archive = try BackupEngine.folderInFinder(for: destination)
        let firstFolder = try BackupEngine.folderInFinder(for: destination, snapshot: baseline)
        try expect(baseline.localFolder == firstFolder.lastPathComponent && UUID(uuidString: firstFolder.lastPathComponent) == nil,
                   "A completed folder should have a readable date as its name.")
        try expect(files.fileExists(atPath: firstFolder.appendingPathComponent("Documents test/Identique.txt").path),
                   "The Finder version should show a human-readable source folder.")
        let latestURL = try files.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil)
            .first { ["Dernière sauvegarde", "Latest Backup"].contains($0.lastPathComponent) }
        try expect(latestURL?.resolvingSymlinksInPath().path == firstFolder.resolvingSymlinksInPath().path,
                   "The latest backup link should target the published version.")

        // Convert the first test copy to the exact pre-update catalogue and payload layout.
        let oldSourceName = "Documents test " + source.id.uuidString.prefix(8)
        try files.moveItem(at: firstFolder.appendingPathComponent("Documents test"),
                           to: firstFolder.appendingPathComponent(oldSourceName))
        let legacyFolder = firstFolder.deletingLastPathComponent().appendingPathComponent(baseline.run.id.uuidString)
        try files.moveItem(at: firstFolder, to: legacyFolder)
        baseline.localFolder = nil
        for index in baseline.entries.indices {
            baseline.entries[index].storedPath =
                "Versions/\(baseline.run.id.uuidString)/\(oldSourceName)/\(baseline.entries[index].path)"
            baseline.entries[index].created = nil
            baseline.entries[index].mimeType = nil
            baseline.entries[index].sourceKind = nil
        }
        let legacyCatalog = archive.appendingPathComponent("Catalog")
        try files.createDirectory(at: legacyCatalog, withIntermediateDirectories: true)
        let manifest = "\(baseline.run.id.uuidString).json"
        try JSONEncoder().encode(baseline).write(to: legacyCatalog.appendingPathComponent(manifest))
        try files.removeItem(at: archive.appendingPathComponent(".sauvilo/Catalog/\(manifest)"))
        let revealedLegacy = try BackupEngine.folderInFinder(for: destination, snapshot: baseline)
        try expect(revealedLegacy.resolvingSymlinksInPath().path == legacyFolder.resolvingSymlinksInPath().path,
                   "Finder should still open a UUID-named legacy version.")

        plan.mode = .incremental
        let repeated = await BackupEngine.run(destination: destination, sources: [source], plan: plan,
            previous: baseline, progress: progress, activity: activity)
        try expect(repeated.run.status == .verified && repeated.run.copied == 0,
                   "A verified unchanged run should copy zero files: \(repeated.run.copied), \(repeated.run.issues)")
        try expect(repeated.entries.map(\.path) == baseline.entries.map(\.path), "Unchanged backup did not preserve the catalog.")
        try expect(repeated.entries.allSatisfy { $0.storedPath.contains("/Documents test/") },
                   "Reused files should move to the normal source name in the new point.")
        let fromLegacy = BackupEngine.browserItems(in: baseline, localDestination: destination, sourceKinds: [source.id: .folder])
        let legacyDocument = fromLegacy.first { $0.id == firstDocument.itemID }
        try expect(legacyDocument?.created == nil && legacyDocument?.mimeType == "text/plain",
                   "The browser should infer MIME and leave missing creation dates empty for old files.")
        let reusedDocument = try entry("Nested/Devis échantillon.txt", in: repeated)
        try expect(reusedDocument.created == creation && reusedDocument.mimeType == "text/plain",
                   "An unchanged source must gain its original metadata when saved into a new point.")
        try await browserPhotoMetadata(in: root)
        try restoreCatalogPresentation()
        print("PASS: snapshot-specific metadata, legacy MIME fallback, and original creation from local PhotoKit manifests")
        print("PASS: dated Finder folders, latest link, legacy import and unchanged reuse into human-readable folders")

        try write(newest, to: document, date: initialDate.addingTimeInterval(5))
        try files.removeItem(at: deleted)
        let removed = try await BackupEngine.differences(destination: destination, sources: [source],
            previous: repeated, activity: activity)
        try expect(removed == ["Documents test/Supprimé.txt"], "Mirror preview returned an unexpected list: \(removed)")
        plan.mode = .mirror
        let current = await BackupEngine.run(destination: destination, sources: [source], plan: plan,
            previous: repeated, progress: progress, activity: activity)
        try expect(current.run.status == .verified && current.run.copied == 1,
                   "Mirror after one edit should verify and copy one file: \(current.run.copied), \(current.run.issues)")
        try expect(!current.entries.contains(where: { $0.path == "Supprimé.txt" }), "Deleted file remains in latest mirror.")
        try expect(try String(contentsOf: document, encoding: .utf8) == newest, "Backup modified the source document.")

        let catalogs = try await BackupEngine.readCatalogs(destination: destination)
        try expect(Set(catalogs.filter { $0.run.isTrash != true }.map(\.run.id)) == Set([baseline.run.id, repeated.run.id, current.run.id]),
                   "Catalogs do not contain all three active restore points.")
        let removedTrash = catalogs.filter { $0.run.isTrash == true }
        try expect(removedTrash.count == 1 && removedTrash[0].entries.map(\.path) == ["Supprimé.txt"],
                   "Removed files must remain recoverable in dated Trash.")
        try expect(removedTrash[0].entries.allSatisfy { $0.storedPath.hasPrefix("Trash/Removed/") },
                   "Removed files must use dated Trash paths.")
        let trashRecovery = try directory("Restore Removed Trash", in: root)
        let trashIssues = try await BackupEngine.restore(removedTrash[0], items: Set(removedTrash[0].entries.map(\.itemID)),
            destination: destination, to: trashRecovery, progress: progress)
        try expect(trashIssues.isEmpty && (try String(contentsOf: trashRecovery.appendingPathComponent("Documents test/Supprimé.txt"), encoding: .utf8)) == "fichier supprimé",
                   "A removed file must restore from dated Trash.")
        print("PASS: mirror removals stay recoverable in dated Trash and restore byte-for-byte")
        let previous = try entry("Nested", in: baseline)
        let oldDeleted = try entry("Supprimé.txt", in: baseline)
        let previousIssues = try await BackupEngine.restore(baseline, items: [previous.item.id, oldDeleted.item.id],
            destination: destination, to: previousOutput, progress: progress)
        try expect(previousIssues.isEmpty, "Restore from prior version returned errors: \(previousIssues)")
        let oldDocument = previousOutput.appendingPathComponent("Documents test/Nested/Devis échantillon.txt")
        let restoredDeleted = previousOutput.appendingPathComponent("Documents test/Supprimé.txt")
        try expect(try String(contentsOf: oldDocument, encoding: .utf8) == original, "Earlier restore returned edited contents.")
        try expect(try String(contentsOf: restoredDeleted, encoding: .utf8) == "fichier supprimé", "Deleted file could not be recovered.")
        let restoredMtime = try oldDocument.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try expect(restoredMtime == initialDate, "Restoration did not preserve file modification date.")

        let currentDocument = try entry("Nested/Devis échantillon.txt", in: current)
        let currentIssues = try await BackupEngine.restore(current, items: [currentDocument.item.id],
            destination: destination, to: currentOutput, progress: progress)
        try expect(currentIssues.isEmpty, "Latest restore returned errors: \(currentIssues)")
        try expect(try String(contentsOf: currentOutput.appendingPathComponent("Documents test/Nested/Devis échantillon.txt"),
                              encoding: .utf8) == newest, "Latest restore returned the wrong contents.")
        let verified = try await BackupEngine.verifySnapshot(current, destination: destination, progress: progress)
        try expect(verified.isEmpty, "Integrity check unexpectedly failed: \(verified)")

        try write("contenu corrompu", to: archive.appendingPathComponent(currentDocument.storedPath))
        let failedVerification = try await BackupEngine.verifySnapshot(current, destination: destination, progress: progress)
        try expect(failedVerification.count == 1 && failedVerification[0].contains("Devis échantillon.txt"),
                   "Integrity check did not identify the damaged file: \(failedVerification)")
        let damagedIssues = try await BackupEngine.restore(current, items: [currentDocument.item.id],
            destination: destination, to: damagedOutput, progress: progress)
        try expect(damagedIssues.count == 1, "Restore did not reject a damaged backup: \(damagedIssues)")
        try expect(!files.fileExists(atPath: damagedOutput.appendingPathComponent("Documents test/Nested/Devis échantillon.txt").path),
                   "A damaged file was written to the user-visible restore target.")

        var unavailable = source
        unavailable.path = sourceFolder.appendingPathComponent("absent").path
        var rejected = false
        do {
            _ = try await BackupEngine.differences(destination: destination, sources: [unavailable],
                                                   previous: current, activity: activity)
        } catch { rejected = true }
        try expect(rejected, "Mirror preflight silently accepted a missing source.")
        var forged = baseline
        forged.localFolder = current.localFolder
        var blocked = false
        do { try await BackupEngine.expire([forged], keeping: [repeated, current], destination: destination) }
        catch { blocked = true }
        try expect(blocked, "Expiry must reject a version folder owned by a different backup.")
        let expired = try await BackupEngine.expire([baseline], keeping: [repeated, current], destination: destination)
        try expect(expired.count == 1 && expired[0].run.isTrash == true && expired[0].run.id == baseline.run.id,
                   "Expiry must return the old version as dated Trash.")
        let catalogAfterExpiry = try await BackupEngine.readCatalogs(destination: destination)
        try expect(Set(catalogAfterExpiry.filter { $0.run.isTrash != true }.map(\.run.id)) == Set([repeated.run.id, current.run.id]),
                   "Expiry did not retain exactly the requested active restore points.")
        let expiredInCatalog = catalogAfterExpiry.first { $0.run.id == baseline.run.id }
        try expect(expiredInCatalog?.run.isTrash == true && expiredInCatalog?.trashFolder?.hasPrefix("Trash/Versions/") == true,
                   "Expired versions must stay catalogued and recoverable in dated Trash.")
        let expiredVerification = try await BackupEngine.verifySnapshot(expired[0], destination: destination, progress: progress)
        try expect(expiredVerification.isEmpty, "Expired version failed verification in dated Trash: \(expiredVerification)")
        let retainedVerification = try await BackupEngine.verifySnapshot(repeated, destination: destination, progress: progress)
        try expect(retainedVerification.isEmpty, "Expiry removed files referenced by a retained snapshot: \(retainedVerification)")
        print("PASS: full, exclusions, unchanged incremental, mirror preflight, changed/deleted, historical and latest restore, integrity rejection, retention")

        try exerciseArchiveCrypto(in: root)
        print("PASS: authenticated archive encryption, chunked round trip, corruption rejection")

        var encrypted = BackupDestination(name: "Encrypted test", path: destinationFolder.path)
        encrypted.encrypted = true
        let noPassword = await BackupEngine.run(destination: encrypted, sources: [source], plan: plan,
            previous: nil, progress: progress, activity: activity)
        try expect(noPassword.run.status == .failed && noPassword.entries.isEmpty && !noPassword.run.issues.isEmpty,
                   "An encrypted backup without a password did not fail safely.")
        print("PASS: encrypted backup without a password fails safely")

        try await exercisePreservedMetadata(in: root, timestamp: initialDate)
        print("PASS: verified incremental backup detects equal-size edits with a preserved modification time")

        try await exerciseRetry(in: root)
        print("PASS: interrupted source copy reports the item and retries only that item")
    }

    private func exercisePreservedMetadata(in root: URL, timestamp: Date) async throws {
        let sourceFolder = try directory("Metadata source", in: root)
        let outputFolder = try directory("Metadata destination", in: root)
        let restoreFolder = try directory("Metadata restore", in: root)
        let document = sourceFolder.appendingPathComponent("File.txt")
        try write("same size 001", to: document, date: timestamp)
        let source = BackupSource(name: "Metadata", kind: .folder, path: sourceFolder.path)
        let destination = BackupDestination(name: "Metadata destination", path: outputFolder.path)
        let plan = BackupPlan()
        let original = await BackupEngine.run(destination: destination, sources: [source], plan: plan,
            previous: nil, progress: progress, activity: activity)
        try expect(original.run.status == .verified, "Cannot create baseline metadata test: \(original.run.issues)")
        try write("same size 002", to: document, date: timestamp)
        let modified = await BackupEngine.run(destination: destination, sources: [source], plan: plan,
            previous: original, progress: progress, activity: activity)
        try expect(modified.run.status == .verified && modified.run.copied == 1,
                   "The incremental backup missed a same-size edit with the same modification time: \(modified.run.issues)")
        let selected = try entry("File.txt", in: modified)
        let issues = try await BackupEngine.restore(modified, items: [selected.item.id], destination: destination,
                                                to: restoreFolder, progress: progress)
        try expect(issues.isEmpty, "The same-size edit did not restore: \(issues)")
        let restored = restoreFolder.appendingPathComponent("Metadata/File.txt")
        try expect(try String(contentsOf: restored, encoding: .utf8) == "same size 002",
                   "The same-size edit restored an older version.")
    }

    private func exerciseRetry(in root: URL) async throws {
        let sourceFolder = try directory("Retry source", in: root)
        let outputFolder = try directory("Retry destination", in: root)
        let stable = sourceFolder.appendingPathComponent("Stable.txt")
        let intermittent = sourceFolder.appendingPathComponent("To retry.txt")
        try write("stable old contents", to: stable)
        try write("contents of intermittently unavailable file", to: intermittent)
        let source = BackupSource(name: "Retry source", kind: .folder, path: sourceFolder.path)
        let destination = BackupDestination(name: "Retry destination", path: outputFolder.path)
        let plan = BackupPlan()
        let partial = await BackupEngine.run(destination: destination, sources: [source], plan: plan,
            previous: nil, progress: { file, _, _ in
                if file == "To retry.txt", files.fileExists(atPath: intermittent.path) {
                    try files.removeItem(at: intermittent)
                }
            }, activity: activity)
        try expect(partial.run.status == .partial && partial.run.failures?.map(\.path) == ["To retry.txt"],
                   "A missing file was not recorded as a targeted retry failure: \(partial.run.issues)")
        let originalStable = try entry("Stable.txt", in: partial)
        try write("stable file edited after the initial attempt", to: stable)
        try write("contents of intermittently unavailable file", to: intermittent)
        let retried = await BackupEngine.run(destination: destination, sources: [source], plan: plan,
            previous: partial, retry: partial.run, progress: progress, activity: activity)
        let retainedStable = try entry("Stable.txt", in: retried)
        try expect(retried.run.status == .verified && retried.run.copied == 1 && retried.entries.count == 2,
                   "Targeted retry did not repair the partial snapshot: \(retried.run.issues)")
        try expect(retainedStable.checksum == originalStable.checksum,
                   "Targeted retry silently recopied a file that had already succeeded.")
    }

    private func exerciseArchiveCrypto(in root: URL) throws {
        let text = "Synthetic confidential text for smoke test only"
        var clearData = Data(text.utf8)
        clearData.append(Data(repeating: 0xA5, count: 1_300_000))
        let file = root.appendingPathComponent("Plaintext.txt")
        let encrypted = root.appendingPathComponent("Encrypted.bin")
        let decrypted = root.appendingPathComponent("Decrypted.txt")
        try clearData.write(to: file)
        let salt = try ArchiveCrypto.randomSalt()
        let key = try ArchiveCrypto.key(password: "temporary test password", salt: salt)
        let digest = try ArchiveCrypto.copy(file, to: encrypted, key: key)
        let storage = try Data(contentsOf: encrypted)
        try expect(storage.range(of: Data(text.utf8)) == nil, "Encrypted file contains the literal plaintext.")
        let readDigest = try ArchiveCrypto.readEncrypted(encrypted, to: decrypted, key: key)
        try expect(readDigest == digest && (try Data(contentsOf: decrypted)) == clearData,
                   "Authenticated encryption did not preserve data.")
        var tampered = storage
        tampered[tampered.index(before: tampered.endIndex)] ^= 0x01
        try tampered.write(to: encrypted)
        var refused = false
        do { _ = try ArchiveCrypto.readEncrypted(encrypted, to: nil, key: key) }
        catch { refused = true }
        try expect(refused, "Encrypted file with modified authentication data was accepted.")
    }

    private func entry(_ path: String, in snapshot: Snapshot) throws -> BackupEntry {
        guard let entry = snapshot.entries.first(where: { $0.path == path }) else {
            throw Failure(message: "Missing catalog path: \(path)")
        }
        return entry
    }

    @MainActor
    private func accountSelection(in root: URL) throws {
        let configuration = try directory("Configuration", in: root)
        let drive = try directory("Drive", in: root)
        let model = AppModel(root: configuration, startsScheduler: false)
        model.language = .en
        model.sources.append(BackupSource(name: "Unrelated contacts", kind: .contacts))
        let all: Set<SourceKind> = [.photos, .icloudDrive, .contacts, .calendars]
        model.configureICloud(all, drivePath: drive.path)
        try expect(model.sources.filter { $0.appleAccountOnly == true && $0.enabled }.count == 4,
                   "The iCloud selection should contain four enabled account sources.")
        let driveID = model.sources.first(where: { $0.kind == .icloudDrive })?.id
        model.configureICloud([.icloudDrive], drivePath: drive.path)
        model.configureICloud([.icloudDrive], drivePath: drive.path)
        let account = model.sources.filter { $0.appleAccountOnly == true }
        try expect(account.count == 4 && account.filter(\.enabled).map(\.kind) == [.icloudDrive],
                   "Changing selection should disable the other categories without duplicating them.")
        try expect(account.first(where: { $0.kind == .icloudDrive })?.id == driveID,
                   "Reconfiguring should preserve the identity of the Drive source.")
        try expect(model.sources.first?.enabled == true,
                   "iCloud setup should preserve sources outside the Apple account selection.")
        let loaded = AppModel(root: configuration, startsScheduler: false)
        try expect(loaded.sources == model.sources, "The account selection did not persist.")
        print("PASS: all and selective iCloud categories, existing source preservation, stable source IDs and persistence")
    }

    private func browserPhotoMetadata(in root: URL) async throws {
        let sourceFolder = try directory("Photo Fixture", in: root)
        let media = try directory("IMG_0001", in: sourceFolder)
        let target = try directory("Photo Output", in: root)
        let creation = Date(timeIntervalSince1970: 1_600_000_000)
        try write("fixture", to: media.appendingPathComponent("IMG_0001.heic"))
        try write("""
            {"photo":{"creationDate":1600000000,"resources":[{"file":"IMG_0001.heic","contentType":"public.heic","originalFilename":"Pique-nique.heic","photoKitResourceType":1}]}}
            """, to: media.appendingPathComponent("metadata.json"))
        let source = BackupSource(name: "Photos fixture", kind: .folder, path: sourceFolder.path)
        let destination = BackupDestination(name: "Photo Output", path: target.path)
        var old = await BackupEngine.run(destination: destination, sources: [source], plan: BackupPlan(),
                                         previous: nil, progress: progress, activity: activity)
        for index in old.entries.indices {
            old.entries[index].sourceKind = nil
            old.entries[index].created = nil
            old.entries[index].mimeType = nil
        }
        let indexed = BackupEngine.browserItems(in: old, localDestination: destination, sourceKinds: [:])
        let photo = indexed.first { $0.path == "IMG_0001/IMG_0001.heic" }
        try expect(photo?.created == creation && photo?.sourceKind == .photos && photo?.mimeType == "image/heic",
                   "Legacy archived photo metadata is not available in the browser.")
        let forRestore = BackupEngine.browserItems(in: old, localDestination: destination, sourceKinds: [:],
                                                   includesPhotoPresentation: true)
        let named = forRestore.first { $0.path == "IMG_0001/IMG_0001.heic" }
        try expect(named?.photoOriginalFilename == "Pique-nique.heic" && named?.photoResourceType == 1,
                   "The restoration list should expose the archived original filename and variant.")
        guard let folder = forRestore.first(where: { $0.isDirectory && $0.path == "IMG_0001" }) else {
            throw Failure(message: "The archived folder is missing.")
        }
        let output = try directory("Exact Photo Restore", in: root)
        let report = try await BackupEngine.restoreWithReport(old, items: [folder.id], destination: destination,
                                                              to: output, writeReport: false, includeDescendants: false,
                                                              progress: progress)
        let restoredFolder = output.appendingPathComponent("Photos fixture/IMG_0001")
        try expect(files.fileExists(atPath: restoredFolder.path) && report.requested == 0
                   && !files.fileExists(atPath: restoredFolder.appendingPathComponent("IMG_0001.heic").path),
                   "Exact folder restoration must not include unselected descendants.")
    }

    private func restoreCatalogPresentation() throws {
        let captured = Date(timeIntervalSince1970: 1_600_000_000)
        let photos = UUID().uuidString
        let documents = UUID().uuidString
        func item(_ path: String, source: String = photos, mime: String? = nil, directory: Bool = false) -> RestoreItem {
            RestoreItem(id: source + "/" + path, path: path, size: 42, modified: captured,
                        sourceName: source == photos ? "Photos" : "Documents", created: captured,
                        mimeType: mime, isDirectory: directory, sourceKind: source == photos ? .photos : .folder,
                        albumNames: source == photos ? ["Vacances"] : nil)
        }
        let root = item("Asset-0123456789abcdef", directory: true)
        var original = item(root.path + "/IMG_5127.JPG", mime: "image/jpeg")
        original.photoOriginalFilename = "Pique-nique.JPG"
        original.photoResourceType = 1
        let edited = item(root.path + "/Edited-FullSizeRender.jpg", mime: "image/jpeg")
        let metadata = item(root.path + "/metadata.json")
        let documentsFolder = item("Comptes", source: documents, directory: true)
        let system = item("Comptes/.DS_Store", source: documents)
        let document = item("Comptes/Facture.pdf", source: documents, mime: "application/pdf")
        let catalog = RestoreCatalog(items: [system, root, metadata, edited, original, documentsFolder, document])
        let rows = catalog.results(.init())
        try expect(rows.count == 3, "Default rows should group a photo and omit system files.")
        guard let photo = rows.first(where: { $0.isPhoto }) else { throw Failure(message: "Photo group is missing.") }
        try expect(photo.media?.id == original.id && photo.photoName == "Pique-nique.JPG",
                   "The original media and name should identify a group.")
        try expect(Set(photo.items.map(\.id)) == Set([original.id, edited.id, metadata.id]),
                   "Group restoration should preserve resource IDs without a recursive directory selection.")
        try expect(catalog.results(.init(search: "metadata.json")).flatMap(\.items).map(\.id) == [metadata.id],
                   "A search for a variant must not restore hidden siblings.")
        try expect(catalog.results(.init(search: "metadata.json")).first?.media == nil,
                   "A sidecar-only search must not present an excluded media preview.")
        try expect(catalog.results(.init(kind: .images, sourceID: photos,
                                        content: .init(album: "Vacances", start: captured, end: captured)))
                       .flatMap(\.items).map(\.id).sorted() == [original.id, edited.id].sorted(),
                   "Combined filters should restrict restoration to matching media.")
        try expect(catalog.results(.init(sourceID: documents, includeSystemFiles: true)).flatMap(\.items).count == 3,
                   "System items should remain available through an explicit control.")
        let folderSelection = RestoreCatalog.selectionIDs(for: documentsFolder, visibleItems: rows.flatMap(\.items))
        try expect(folderSelection == [documentsFolder.id, document.id],
                   "Folder selection should include visible descendants and skip hidden descendants.")
        print("PASS: restore grouping, identity, exact filtered selection, and system-file visibility")
    }

    private func scheduleTimes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
        }
        let start = date(17, 14, 12) // Tuesday.
        var plan = BackupPlan()
        try expect(plan.next(after: start, calendar: calendar) == nil, "Manual backups must have no schedule.")
        plan.frequency = .hourly
        plan.minute = 25
        try expect(plan.next(after: start, calendar: calendar) == date(17, 14, 25), "Wrong hourly backup minute.")
        try expect(plan.next(after: date(17, 14, 25), calendar: calendar) == date(17, 15, 25),
                   "An hourly backup should not repeat at the same instant.")
        plan.frequency = .daily
        plan.hour = 9
        plan.minute = 10
        try expect(plan.next(after: start, calendar: calendar) == date(18, 9, 10), "Wrong daily backup time.")
        plan.frequency = .weekly
        plan.weekday = 6 // Friday.
        try expect(plan.next(after: start, calendar: calendar) == date(20, 9, 10), "Wrong weekly weekday or time.")
        var changed = plan
        changed.verify = false
        try expect(plan.hasSameTiming(as: changed), "Changing verification must not reset the schedule.")
        changed.minute = 11
        try expect(!plan.hasSameTiming(as: changed), "Changing a start minute must reset the schedule.")
        print("PASS: manual, hourly, daily and weekly recurrences and distinct schedule changes")
    }

    private func directory(_ name: String, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func write(_ value: String, to url: URL, date: Date? = nil) throws {
        try Data(value.utf8).write(to: url, options: .atomic)
        if let date { try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
    }

    private func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw Failure(message: message) }
    }
}
