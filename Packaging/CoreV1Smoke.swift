import CryptoKit
import Foundation

/// Synthetic integration tests. Never reads a configured user source or any iCloud library.
@main struct CoreV1Smoke {
    private let files = FileManager.default
    private let progress: BackupEngine.Progress = { _, _, _ in }
    private let activity: (String) -> Void = { _ in }
    private struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ value: String) { errorDescription = value }
    }
    static func main() async {
        do { try await CoreV1Smoke().run() }
        catch {
            FileHandle.standardError.write(Data(("FAIL CoreV1: " + error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
    private func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(message) }
    }
    private func directory(_ path: String, in root: URL) throws -> URL {
        let result = root.appendingPathComponent(path, isDirectory: true)
        try files.createDirectory(at: result, withIntermediateDirectories: true)
        return result
    }
    private func write(_ data: Data, to file: URL, date: Date) throws {
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }
    private func payload(_ entry: BackupEntry, destination: BackupDestination) -> URL {
        URL(fileURLWithPath: destination.path).appendingPathComponent("Sauvilo/" + entry.storedPath)
    }
    private func run() async throws {
        let root = try directory("Sauvilo-CoreV1-" + UUID().uuidString, in: files.temporaryDirectory)
        defer { try? files.removeItem(at: root) }
        try await archiveRoundtrip(in: root)
        try await disappearanceGuard(in: root)
        try await reviewedDestinations(in: root)
        try await interruptedFileTransfer(in: root)
        try await interruptedEngine(in: root)
        try await orphanedPublication(in: root)
        print("CORE V1 ALL PASSED")
    }
    private func assertRestore(_ snapshot: Snapshot, destination: BackupDestination, expected: [String: Data],
                               to folder: URL, source: BackupSource) async throws {
        let report = try await BackupEngine.restoreWithReport(snapshot, items: Set(snapshot.entries.map(\.itemID)),
            destination: destination, to: folder, progress: progress)
        try check(report.issues.isEmpty && report.restored == expected.count && report.requested == expected.count,
                  "Restore report mismatch: \(report.issues), \(report.restored)/\(expected.count)")
        try check(report.bytes == expected.values.reduce(Int64(0), { $0 + Int64($1.count) }), "Restore byte total mismatch")
        for (path, bytes) in expected {
            let target = folder.appendingPathComponent(source.name + "/" + path)
            try check(try Data(contentsOf: target) == bytes, "Restored bytes differ at \(path)")
            guard let entry = snapshot.entries.first(where: { $0.path == path }) else { throw Failure("Missing manifest entry") }
            let metadata = try files.attributesOfItem(atPath: target.path)
            try check(metadata[.modificationDate] as? Date == entry.modified, "Modification date was lost for \(path)")
            if let created = entry.created {
                let recovered = metadata[.creationDate] as? Date
                try check(recovered.map { abs($0.timeIntervalSince(created)) < 1 } ?? false, "Creation date was lost")
            }
        }
        try check(files.fileExists(atPath: folder.appendingPathComponent("Sauvilo-Restore-Report.json").path), "Restore report missing")
    }
    private func portable(_ snapshot: Snapshot, destination: BackupDestination) throws {
        let folder = try BackupEngine.folderInFinder(for: destination, snapshot: snapshot)
        let manifest = try String(contentsOf: folder.appendingPathComponent("manifest.jsonl"), encoding: .utf8)
        let records = manifest.split(separator: "\n")
        try check(records.count == snapshot.entries.count + 1, "Portable JSONL entry count mismatch")
        let header = try JSONSerialization.jsonObject(with: Data(records[0].utf8)) as? [String: Any]
        try check(header?["schema"] as? String == "com.sauvilo.portable-manifest", "Portable schema missing")
        let readme = try String(contentsOf: folder.appendingPathComponent("README-Recovery.txt"), encoding: .utf8)
        try check(readme.contains("FRANÇAIS") && readme.contains("ENGLISH"), "Bilingual recovery README missing")
        let verifier = Process()
        verifier.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        verifier.arguments = ["-a", "256", "-c", "--strict", "SHA256SUMS"]
        verifier.currentDirectoryURL = folder
        verifier.standardOutput = FileHandle.nullDevice
        verifier.standardError = FileHandle.nullDevice
        try verifier.run(); verifier.waitUntilExit()
        try check(verifier.terminationStatus == 0, "Portable SHA256SUMS failed external verification")
    }
    private func archiveRoundtrip(in root: URL) async throws {
        let input = try directory("Archive/Input", in: root)
        let output = try directory("Archive/Output", in: root)
        let source = BackupSource(name: "Documents été", kind: .folder, path: input.path)
        let destination = BackupDestination(name: "Synthetic disk", path: output.path)
        let initialDate = Date(timeIntervalSince1970: 1_760_000_000)
        var original: [String: Data] = [:]
        for index in 0..<40 {
            let path = "Dossier \(index % 4)/document \(index).dat"
            let data = Data(repeating: UInt8(index), count: 1_000 + index)
            original[path] = data
            try write(data, to: input.appendingPathComponent(path), date: initialDate)
        }
        _ = try directory("Vide", in: input)
        var plan = BackupPlan()
        try check(plan.mode == .incremental && plan.archivesAllVersions, "Default policy must be incremental plus archive")
        plan.mode = .full
        let baseline = await BackupEngine.run(destination: destination, sources: [source], plan: plan,
            previous: nil, progress: progress, activity: activity)
        try check(baseline.run.status == .verified && baseline.run.copied == 40, "Full backup failed: \(baseline.run.issues)")
        try portable(baseline, destination: destination)
        try await assertRestore(baseline, destination: destination, expected: original,
                                to: root.appendingPathComponent("Archive/Restore full"), source: source)
        for mode in VerificationMode.allCases {
            let issues = try await BackupEngine.verifySnapshot(baseline, destination: destination, mode: mode, progress: progress)
            try check(issues.isEmpty, "Initial \(mode.rawValue) verification failed: \(issues)")
        }
        print("PASS full backup, exact restore with dates/report, portable JSONL/SHA256SUMS, all verification modes")
        plan.mode = .incremental
        let same = await BackupEngine.run(destination: destination, sources: [source], plan: plan,
            previous: baseline, progress: progress, activity: activity)
        try check(same.run.status == .verified && same.run.copied == 0 && same.entries.count == baseline.entries.count,
                  "Unchanged incremental backup recopied data: \(same.run.issues)")
        var current = original
        let removed = "Dossier 1/document 1.dat"
        current.removeValue(forKey: removed)
        try files.removeItem(at: input.appendingPathComponent(removed))
        let changed = "Dossier 2/document 2.dat"
        current[changed] = Data("A changed document with a new version".utf8)
        let added = "Dossier 0/Nouveau 你好.dat"
        current[added] = Data([0, 1, 254, 255])
        for path in [changed, added] {
            try write(current[path]!, to: input.appendingPathComponent(path), date: initialDate.addingTimeInterval(30))
        }
        let preview = try await BackupEngine.preflight(destination: destination, sources: [source], previous: same)
        try check(preview.sources.first?.available == 40 && preview.sources.first?.saved == 40 && preview.sources.first?.missing == 1,
                  "Preflight source reconciliation is wrong")
        try check(preview.changes.filter { $0.kind == .added }.count == 1 &&
                  preview.changes.filter { $0.kind == .modified }.count == 1 &&
                  preview.changes.filter { $0.kind == .removed }.count == 1 && !preview.requiresRemovalConfirmation,
                  "Preflight change list is wrong")
        let latest = await BackupEngine.run(destination: destination, sources: [source], plan: plan,
            previous: same, progress: progress, activity: activity)
        try check(latest.run.status == .verified && latest.run.copied == 2, "Changed incremental backup failed: \(latest.run.issues)")
        try await assertRestore(latest, destination: destination, expected: current,
                                to: root.appendingPathComponent("Archive/Restore latest"), source: source)
        try await assertRestore(baseline, destination: destination, expected: original,
                                to: root.appendingPathComponent("Archive/Restore old"), source: source)
        let catalogs = try await BackupEngine.readCatalogs(destination: destination)
        guard let removedTrash = catalogs.first(where: { $0.run.isTrash == true && $0.entries.contains { $0.path == removed } })
        else { throw Failure("Removed source file has no dated Trash restore point") }
        try check(removedTrash.trashFolder?.hasPrefix("Trash/Removed/") == true, "Removed data is outside dated Trash")
        try portable(removedTrash, destination: destination)
        let trashReport = try await BackupEngine.restoreWithReport(removedTrash, items: Set(removedTrash.entries.map(\.itemID)),
            destination: destination, to: root.appendingPathComponent("Archive/Restore trash"), progress: progress)
        try check(trashReport.issues.isEmpty && trashReport.restored == 1, "Removed file could not be restored from Trash")
        print("PASS incremental change preview, zero-copy reuse, prior version isolation, dated removed-file Trash recovery")
        guard let tested = latest.entries.first(where: { !$0.isDirectory }) else { throw Failure("Missing test payload") }
        let stored = payload(tested, destination: destination)
        let pristine = try Data(contentsOf: stored)
        var tampered = pristine
        tampered[0] ^= 0xff
        try tampered.write(to: stored, options: .atomic)
        let quickSameSize = try await BackupEngine.verifySnapshot(latest, destination: destination, mode: .quick, progress: progress)
        let fullCorrupt = try await BackupEngine.verifySnapshot(latest, destination: destination, mode: .full, progress: progress)
        let sampleCorrupt = try await BackupEngine.verifySnapshot(latest, destination: destination, mode: .sample, progress: progress)
        try check(quickSameSize.isEmpty && fullCorrupt.count == 1 && sampleCorrupt.count == 1,
                  "Quick/full/sample verification semantics are wrong")
        let rejectedFolder = root.appendingPathComponent("Archive/Restore corrupt")
        let rejected = try await BackupEngine.restoreWithReport(latest, items: [tested.itemID], destination: destination,
            to: rejectedFolder, progress: progress)
        try check(rejected.restored == 0 && rejected.issues.count == 1 &&
                  !files.fileExists(atPath: rejectedFolder.appendingPathComponent(source.name + "/" + tested.path).path),
                  "Corrupt restore published an unverified file")
        try Data([0]).write(to: stored, options: .atomic)
        let quickSize = try await BackupEngine.verifySnapshot(latest, destination: destination, mode: .quick, progress: progress)
        try check(quickSize.count == 1, "Quick verification missed a wrong file size")
        try files.removeItem(at: stored)
        for mode in VerificationMode.allCases {
            let missing = try await BackupEngine.verifySnapshot(latest, destination: destination, mode: mode, progress: progress)
            try check(missing.count == 1, "\(mode.rawValue) missed the selected missing payload")
        }
        try pristine.write(to: stored, options: .atomic)
        try portable(latest, destination: destination)
        print("PASS same-size tamper, wrong-size and missing-file detection; corrupted recovery remains atomic")
        let expired = try await BackupEngine.expire([baseline], keeping: [same, latest], destination: destination)
        guard let archived = expired.first else { throw Failure("Version retention did not archive the expired point") }
        try check(archived.run.isTrash == true && archived.trashFolder?.hasPrefix("Trash/Versions/") == true,
                  "Expired version was not moved to dated Trash")
        let reimported = try await BackupEngine.readCatalogs(destination: destination)
        guard let imported = reimported.first(where: { $0.run.id == baseline.run.id }) else { throw Failure("Archived version failed catalog import") }
        try check(imported.run.isTrash == true, "Imported archived snapshot lost its Trash state")
        try await assertRestore(imported, destination: destination, expected: original,
                                to: root.appendingPathComponent("Archive/Restore expired"), source: source)
        try portable(imported, destination: destination)
        print("PASS retention moves versions into dated Trash and reimported copies remain independently restorable")
    }
    private func disappearanceGuard(in root: URL) async throws {
        let input = try directory("Guard/Input", in: root)
        let output = try directory("Guard/Output", in: root)
        let source = BackupSource(name: "Guard data", kind: .folder, path: input.path)
        let destination = BackupDestination(name: "Guard disk", path: output.path)
        let date = Date(timeIntervalSince1970: 1_760_100_000)
        for index in 0..<42 { try write(Data("File \(index)".utf8), to: input.appendingPathComponent("\(index).txt"), date: date) }
        var plan = BackupPlan()
        let first = await BackupEngine.run(destination: destination, sources: [source], plan: plan, previous: nil,
                                           progress: progress, activity: activity)
        try check(first.run.status == .verified, "Guard baseline failed")
        for index in 0..<10 { try files.removeItem(at: input.appendingPathComponent("\(index).txt")) }
        let preview = try await BackupEngine.preflight(destination: destination, sources: [source], previous: first)
        try check(preview.requiresRemovalConfirmation && preview.sources.first?.missing == 10, "Mass disappearance was not flagged")
        let blocked = await BackupEngine.run(destination: destination, sources: [source], plan: plan, previous: first,
                                             progress: progress, activity: activity)
        try check(blocked.run.status == .failed && !blocked.run.issues.isEmpty, "Unapproved mass disappearance was published")
        let before = try await BackupEngine.readCatalogs(destination: destination)
        try check(before.count == 1, "Blocked run created a visible restore point")
        let approval = BackupDisappearanceApproval(destinationID: destination.id, previousRunID: first.run.id, preview: preview)
        let approved = await BackupEngine.run(destination: destination, sources: [source], plan: plan, previous: first,
            disappearanceApproval: approval, progress: progress, activity: activity)
        try check(approved.run.status == .verified && approved.run.id == blocked.run.id &&
                  approved.entries.filter { !$0.isDirectory }.count == 32, "Approved disappearance did not resume safely: \(approved.run.issues)")
        let after = try await BackupEngine.readCatalogs(destination: destination)
        try check(after.contains { $0.run.isTrash == true && $0.entries.filter { !$0.isDirectory }.count == 10 },
                  "Approved disappeared files were not preserved in Trash")
        plan.keepAllVersions = false
        try check(!plan.archivesAllVersions, "Explicit version-retention opt out was ignored")
        print("PASS 10-item/20% disappearance guard, blocked publication, explicit approval and deleted-data preservation")
    }

    @MainActor
    private func reviewedDestinations(in root: URL) async throws {
        let input = try directory("Reviewed/Input", in: root)
        let first = BackupDestination(name: "First", path: try directory("Reviewed/First", in: root).path)
        let second = BackupDestination(name: "Second", path: try directory("Reviewed/Second", in: root).path)
        let added = BackupDestination(name: "Added later", path: try directory("Reviewed/Added", in: root).path)
        let configuration = try directory("Reviewed/Configuration", in: root)
        let model = AppModel(root: configuration, startsScheduler: false)
        let source = BackupSource(name: "Reviewed files", kind: .folder, path: input.path)
        model.sources = [source]
        model.destinations = [first, second]
        model.plan.alerts = false
        let date = Date(timeIntervalSince1970: 1_760_100_000)
        func file(_ index: Int) -> URL { input.appendingPathComponent("\(index).txt") }
        func put(_ index: Int) throws { try write(Data("File \(index)".utf8), to: file(index), date: date) }
        func awaitIdle() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while model.operation != nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try check(model.operation == nil, "Backup operation did not finish")
        }

        for index in 0..<20 { try put(index) }
        model.start(reviewed: try await model.previewBackups(destinationID: first.id), approvedMissing: [])
        try await awaitIdle()
        for index in 0..<20 { try files.removeItem(at: file(index)) }
        for index in 20..<40 { try put(index) }
        model.start(reviewed: try await model.previewBackups(destinationID: second.id), approvedMissing: [])
        try await awaitIdle()
        try check(model.runs.filter { $0.status == .verified }.count == 2, "Fixture baselines were not published")

        for index in 20..<30 { try files.removeItem(at: file(index)) }
        for index in 10..<20 { try put(index) }
        try write(Data("Separate current file".utf8), to: input.appendingPathComponent("removed/file:0.txt"), date: date)
        let review = try await model.previewBackups()
        let removed = review.map { Set($0.preview.changes.filter { $0.kind == .removed }.map(\.path)) }
        try check(review.map(\.destinationID) == [first.id, second.id] &&
                  removed == [Set((0..<10).map { "\($0).txt" }), Set((20..<30).map { "\($0).txt" })],
                  "Each preview must match its own destination history")
        let firstChanges = review[0].preview.changes
        try check(Set(firstChanges.map(\.id)).count == firstChanges.count, "Current and removed preview identifiers collided")

        model.start(reviewed: review, approvedMissing: [first.id])
        try check(model.operation == nil && model.message != nil, "Unapproved destination was allowed to start")
        model.dismissMessage()
        model.destinations[0].path = added.path
        model.start(reviewed: review, approvedMissing: [first.id, second.id])
        try check(model.operation == nil && model.message != nil, "Changed destination was allowed to start")

        model.dismissMessage()
        model.destinations = [first, second, added]
        try put(0)
        try files.removeItem(at: file(10))
        let transactionFolder = URL(fileURLWithPath: first.path, isDirectory: true)
            .appendingPathComponent("Sauvilo/.sauvilo/Transactions/\(first.id.uuidString)")
        do {
            let signature = try BackupTransaction.signature(destination: first, sources: [source], plan: model.plan)
            let transaction = try BackupTransaction(parent: transactionFolder, signature: signature,
                run: BackupRun(destinationID: first.id, destinationName: first.name, mode: model.plan.mode), localFolder: nil)
            let staging = try directory("Sources/\(source.id.uuidString)", in: transaction.folder)
            transaction.state.sourceInventories[source.id] = try (Array(10..<20) + Array(30..<40)).map { index in
                let path = "\(index).txt"
                let url = staging.appendingPathComponent(path)
                let data = Data("File \(index)".utf8)
                try write(data, to: url, date: date)
                return InventoryItem(url: url, path: path, size: Int64(data.count), modified: date, directory: false)
            }
            try transaction.save()
        }
        model.start(reviewed: review, approvedMissing: [first.id, second.id])
        try await awaitIdle()
        let firstRuns = model.runs.filter { $0.destinationID == first.id && $0.isTrash != true }
        let secondRuns = model.runs.filter { $0.destinationID == second.id && $0.isTrash != true }
        try check(firstRuns.first?.status == .failed && firstRuns.filter { $0.status == .verified }.count == 1,
                  "Approval covered a different set of disappearances after resuming stale staging")
        let blocked = try JSONDecoder().decode(InterruptedBackup.self,
            from: Data(contentsOf: transactionFolder.appendingPathComponent("Active.json")))
        try check(blocked.sourceInventories[source.id]?.isEmpty == true, "Blocked staging was kept eligible for automatic reuse")
        try check(secondRuns.filter { $0.status == .verified }.count == 2,
                  "The destination with only reviewed disappearances did not finish")
        try check(!model.runs.contains { $0.destinationID == added.id }, "An unreviewed destination ran")
        print("PASS per-destination previews, scoped disappearance approval, changed configuration rejection and unreviewed destination exclusion")
    }

    private func interruptedFileTransfer(in root: URL) async throws {
        let folder = try directory("Transfer", in: root)
        let source = folder.appendingPathComponent("large.bin")
        let target = folder.appendingPathComponent("copy.bin")
        let data = Data(repeating: 97, count: 16 * 1024 * 1024)
        try data.write(to: source)
        var checkpoints = 0
        do {
            _ = try await FileTransfer.copy(source, to: target) {
                checkpoints += 1
                if checkpoints == 4 { throw CancellationError() }
            }
            throw Failure("Direct transfer was expected to stop")
        } catch is CancellationError {}
        let partials = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".transfer-") && $0.pathExtension != "json" }
        try check(partials.count == 1 && !files.fileExists(atPath: target.path), "Interrupted transfer published a partial file")
        let partialBytes = (try files.attributesOfItem(atPath: partials[0].path)[.size] as? NSNumber)?.intValue
        try check(partialBytes == 3 * 1024 * 1024, "Transfer checkpoint byte offset is wrong")
        var resumedChecks = 0
        let checksum = try await FileTransfer.copy(source, to: target) { resumedChecks += 1 }
        try check(resumedChecks == 14 && checksum == ArchiveCrypto.checksum(source) && Data(contentsOf: target) == data,
                  "Direct transfer did not resume from its durable byte offset")
        let residue = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".transfer-") }
        try check(residue.isEmpty, "Completed transfer left partial data or a checkpoint")
        print("PASS interrupted 16 MiB byte copy resumes from 3 MiB and verifies bytes before atomic publication")
    }
    private func interruptedEngine(in root: URL) async throws {
        let input = try directory("Resume/Input", in: root)
        let output = try directory("Resume/Output", in: root)
        let date = Date(timeIntervalSince1970: 1_760_200_000)
        let source = BackupSource(name: "Resume data", kind: .folder, path: input.path)
        let destination = BackupDestination(name: "Resume disk", path: output.path)
        let expected = ["a-small.bin": Data([1, 2, 3]), "b-large.bin": Data(repeating: 83, count: 12 * 1024 * 1024),
                        "c-small.bin": Data([4, 5, 6])]
        for (path, data) in expected { try write(data, to: input.appendingPathComponent(path), date: date) }
        var largeChecks = 0
        let stopped = await BackupEngine.run(destination: destination, sources: [source], plan: BackupPlan(), previous: nil,
            progress: { detail, _, _ in
                if detail == "b-large.bin" {
                    largeChecks += 1
                    if largeChecks == 5 { throw CancellationError() }
                }
            }, activity: activity)
        try check(stopped.run.status == .stopped && stopped.entries.isEmpty, "Cancelled engine run was published")
        let transactionParent = output.appendingPathComponent("Sauvilo/.sauvilo/Transactions/" + destination.id.uuidString)
        let journal = transactionParent.appendingPathComponent("Active.json")
        let state = try JSONDecoder().decode(InterruptedBackup.self, from: Data(contentsOf: journal))
        try check(state.run.id == stopped.run.id && state.entries.filter { !$0.isDirectory }.count == 1,
                  "Completed entries were not recorded in a durable engine journal")
        let staged = transactionParent.appendingPathComponent(stopped.run.id.uuidString + "/Files/" + source.name)
        let partials = try files.contentsOfDirectory(at: staged, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".transfer-") && $0.pathExtension != "json" }
        try check(partials.count == 1, "Engine did not retain its interrupted file transfer")
        let resumed = await BackupEngine.run(destination: destination, sources: [source], plan: BackupPlan(), previous: nil,
                                             progress: progress, activity: activity)
        try check(resumed.run.status == .verified && resumed.run.id == stopped.run.id && resumed.run.copied == 3,
                  "Engine failed to resume the same run or recopied its completed entry: \(resumed.run.issues)")
        try check(!files.fileExists(atPath: journal.path), "Completed engine left an active journal")
        let catalog = try await BackupEngine.readCatalogs(destination: destination)
        try check(catalog.count == 1 && catalog.first?.run.id == stopped.run.id, "Resume created duplicate restore points")
        try await assertRestore(resumed, destination: destination, expected: expected,
                                to: root.appendingPathComponent("Resume/Restore"), source: source)
        print("PASS durable engine cancellation/resume keeps run UUID, skips verified entries, restores exact files and clears journal")
    }
    private func orphanedPublication(in root: URL) async throws {
        let input = try directory("Orphan/Input", in: root)
        let output = try directory("Orphan/Output", in: root)
        let source = BackupSource(name: "Orphan data", kind: .folder, path: input.path)
        let destination = BackupDestination(name: "Orphan disk", path: output.path)
        let expected = ["first.dat": Data("First complete file".utf8), "second.dat": Data("Second complete file".utf8)]
        let date = Date(timeIntervalSince1970: 1_760_300_000)
        for (path, bytes) in expected { try write(bytes, to: input.appendingPathComponent(path), date: date) }
        let stopped = await BackupEngine.run(destination: destination, sources: [source], plan: BackupPlan(), previous: nil,
            progress: { detail, _, _ in
                if detail == destination.name { throw CancellationError() }
            }, activity: activity)
        try check(stopped.run.status == .stopped, "Pre-publication interruption did not stop")
        let archive = output.appendingPathComponent("Sauvilo")
        let transactionParent = archive.appendingPathComponent(".sauvilo/Transactions/" + destination.id.uuidString)
        let state = try JSONDecoder().decode(InterruptedBackup.self, from: Data(contentsOf: transactionParent.appendingPathComponent("Active.json")))
        guard let localFolder = state.localFolder else { throw Failure("Interrupted transaction lacks its version folder") }
        try check(state.entries.filter { !$0.isDirectory }.count == 2, "Pre-publication journal lost completed entries")
        let stagedFiles = transactionParent.appendingPathComponent(state.run.id.uuidString + "/Files")
        let unpublished = archive.appendingPathComponent("Versions/" + localFolder)
        let incompleteSnapshot = Snapshot(run: state.run, entries: state.entries, localFolder: localFolder)
        try PortableManifest.write(incompleteSnapshot, into: stagedFiles, salt: nil, key: nil)
        try Data(state.run.id.uuidString.utf8).write(to: stagedFiles.appendingPathComponent(".sauvilo-version"), options: .atomic)
        try files.createDirectory(at: unpublished.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: stagedFiles, to: unpublished)
        let before = try await BackupEngine.readCatalogs(destination: destination)
        try check(before.isEmpty, "Orphan fixture unexpectedly has an authoritative catalog")
        let recovered = await BackupEngine.run(destination: destination, sources: [source], plan: BackupPlan(), previous: nil,
                                               progress: progress, activity: activity)
        try check(recovered.run.status == .verified && recovered.run.id == stopped.run.id,
                  "Owned pre-catalog publication could not recover: \(recovered.run.issues)")
        let after = try await BackupEngine.readCatalogs(destination: destination)
        try check(after.count == 1 && after.first?.run.id == stopped.run.id, "Orphan recovery duplicated restore points")
        let quarantine = archive.appendingPathComponent(".sauvilo/Interrupted")
        let residue = (try? files.contentsOfDirectory(at: quarantine, includingPropertiesForKeys: nil)) ?? []
        try check(residue.isEmpty, "Successful orphan recovery left a quarantined payload")
        try await assertRestore(recovered, destination: destination, expected: expected,
                                to: root.appendingPathComponent("Orphan/Restore"), source: source)
        try portable(recovered, destination: destination)
        print("PASS owned folder published before catalog is recovered under the same run UUID with exact restore")
    }

}
