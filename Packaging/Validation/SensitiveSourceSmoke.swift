import Foundation

/// Synthetic files only. Does not export, inspect, or access passwords, messages, or cloud accounts.
@main struct SensitiveSourceSmoke {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data(("FAIL SensitiveSource: " + error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
    static func run() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("Sauvilo-Sensitive-Fixture-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        func directory(_ name: String) throws -> URL {
            let folder = root.appendingPathComponent(name)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        func check(_ value: Bool, _ message: String) throws { if !value { throw Failure(message) } }
        let input = try directory("Synthetic input")
        try Data("Synthetic fixture; no credentials or personal information.\n".utf8)
            .write(to: input.appendingPathComponent("example.txt"))
        var protected = BackupSource(name: "Protected synthetic source", kind: .folder, path: input.path)
        protected.requiresEncryptedDestination = true
        let output = try directory("Blocked output")
        let destination = BackupDestination(name: "Unencrypted fixture", path: output.path)
        let rejected = await BackupEngine.run(destination: destination, sources: [protected], plan: BackupPlan(),
            previous: nil, progress: { _, _, _ in }, activity: { _ in })
        try check(rejected.run.status == .failed && !rejected.run.issues.isEmpty && rejected.entries.isEmpty,
                  "An unencrypted destination accepted a protected source")
        try check(try files.contentsOfDirectory(at: output, includingPropertiesForKeys: nil).isEmpty,
                  "Encryption rejection created an archive, transaction, or catalog")
        let preview = try await BackupEngine.preflight(destination: destination, sources: [protected], previous: nil)
        try check(preview.sources.count == 1 && preview.sources[0].sourceID == protected.id &&
                  !preview.sources[0].issues.isEmpty && preview.sources[0].available == 0 && preview.changes.isEmpty,
                  "Preflight did not report the protected-source encryption requirement")
        try check(try files.contentsOfDirectory(at: output, includingPropertiesForKeys: nil).isEmpty,
                  "Rejected preflight modified the backup destination")
        print("PASS: protected source rejects plaintext backup before creating archive, transaction or catalog; preflight reports requirement")

        var cloudDestination = BackupDestination(name: "Unconfigured synthetic S3")
        cloudDestination.cloud = CloudProviders.Configuration(kind: .amazonS3, location: "sauvilo-fixture-only")
        let cloudTransaction = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sauvilo/Transactions/" + cloudDestination.id.uuidString)
        let cloudRejected = await BackupEngine.run(destination: cloudDestination, sources: [protected], plan: BackupPlan(),
            previous: nil, progress: { _, _, _ in }, activity: { _ in })
        try check(cloudRejected.run.status == .failed && cloudRejected.entries.isEmpty && !cloudRejected.run.issues.isEmpty,
                  "An unencrypted cloud destination accepted a protected source")
        try check(!files.fileExists(atPath: cloudTransaction.path), "Cloud rejection created a transaction before validating encryption")
        print("PASS: protected cloud destination rejects before credentials, network access or transaction creation")

        var cloudSource = BackupSource(name: "Overlapping synthetic S3", kind: .amazonS3)
        cloudSource.cloud = cloudDestination.cloud
        let overlap = try await SauviloLocale.$french.withValue(false) {
            try await BackupEngine.preflight(destination: cloudDestination, sources: [cloudSource], previous: nil)
        }
        try check(overlap.sources.first?.issues == ["Choose a cloud destination different from the source."] &&
                  overlap.changes.isEmpty, "Preflight attempted to inspect an overlapping cloud source")

        var legacyPhotos = BackupSource(name: "Synthetic legacy Photos", kind: .photos)
        legacyPhotos.requiresEncryptedDestination = true
        let legacyEntries = ["IMG/Original.heic", "IMG/metadata.json", "Photos-Albums.json"].map { path in
            BackupEntry(sourceID: legacyPhotos.id, sourceName: legacyPhotos.name, path: path, size: 1,
                        modified: .distantPast, checksum: "fixture", storedPath: path, salt: nil, sourceKind: .photos)
        }
        let legacyCopy = Snapshot(run: BackupRun(destinationID: destination.id, destinationName: destination.name, mode: .full),
                                  entries: legacyEntries)
        let legacyPreview = try await BackupEngine.preflight(destination: destination, sources: [legacyPhotos], previous: legacyCopy)
        try check(legacyPreview.sources.first?.saved == 1 && legacyPreview.sources.first?.missing == 0 &&
                  legacyPreview.sources.first?.issues.isEmpty == false,
                  "A rejected legacy Photos preview counted resources instead of logical photos")
        print("PASS: overlapping cloud preview refuses before inspection and failed Photos previews count logical assets")

        var encryptedDestination = destination
        encryptedDestination.encrypted = true
        let encryptedPreview = try await BackupEngine.preflight(destination: encryptedDestination, sources: [protected], previous: nil)
        try check(encryptedPreview.sources.count == 1 && encryptedPreview.sources[0].issues.isEmpty &&
                  encryptedPreview.sources[0].available == 1, "An encrypted destination was rejected by the source guard")
        let encoded = try JSONEncoder().encode(protected)
        let persisted = try JSONDecoder().decode(BackupSource.self, from: encoded)
        try check(persisted.requiresEncryptedDestination == true, "Sensitive-source protection was lost after encoding")
        print("PASS: encrypted preflight accepts the protected source and its protection flag persists")

        let normalOutput = try directory("Normal output")
        let normalDestination = BackupDestination(name: "Ordinary synthetic disk", path: normalOutput.path)
        let normal = BackupSource(name: "Ordinary source", kind: .folder, path: input.path)
        try check(normal.requiresEncryptedDestination == nil, "Legacy sources must default to the absent optional flag")
        let legacyEncoded = try JSONEncoder().encode(normal)
        let legacy = try JSONDecoder().decode(BackupSource.self, from: legacyEncoded)
        try check(legacy.requiresEncryptedDestination == nil, "Missing optional flag lost backward compatibility")
        let accepted = await BackupEngine.run(destination: normalDestination, sources: [normal], plan: BackupPlan(),
            previous: nil, progress: { _, _, _ in }, activity: { _ in })
        try check(accepted.run.status == .verified && accepted.run.copied == 1 && accepted.run.issues.isEmpty,
                  "An unflagged source could no longer back up normally: \(accepted.run.issues)")
        var explicitNormal = normal
        explicitNormal.requiresEncryptedDestination = false
        var disabledProtected = protected
        disabledProtected.enabled = false
        let repeated = await BackupEngine.run(destination: normalDestination, sources: [explicitNormal, disabledProtected],
            plan: BackupPlan(), previous: accepted, progress: { _, _, _ in }, activity: { _ in })
        try check(repeated.run.status == .verified && repeated.run.copied == 0 && repeated.run.issues.isEmpty &&
                  repeated.entries.allSatisfy { $0.sourceID == normal.id },
                  "Explicit false or disabled protected sources incorrectly blocked incremental backup")
        print("PASS: legacy nil and explicit false remain compatible; a disabled protected source does not block normal backups")
        print("SENSITIVE SOURCE ALL PASSED")
    }
}
