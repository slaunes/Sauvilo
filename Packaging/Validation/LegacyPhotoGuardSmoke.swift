import Foundation

/// Pure fixtures: no PhotoKit, account access, real paths, or persistent writes.
@main
struct LegacyPhotoGuardSmoke {
    static func main() throws {
        let sourceID = UUID(uuidString: "3B007647-0676-4D9A-B009-DAF103943B49")!
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let resources = ["Original.heic", "Live.mov", "metadata.json"]
        func photoID(_ asset: Int) -> UUID {
            UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", asset))!
        }
        func folder(_ asset: Int) -> String { String(format: "IMG_%04d-fixture", asset) }
        func old(_ asset: Int, identified: Bool = false) -> [BackupEntry] {
            let directory = folder(asset)
            let parent = BackupEntry(sourceID: sourceID, sourceName: "Photos", path: directory, size: 0,
                modified: date, checksum: "", storedPath: "Versions/fixture/Photos/\(directory)", salt: nil,
                isDirectory: true, sourceKind: .photos, photoID: identified ? photoID(asset) : nil)
            return [parent] + resources.map { filename in
                let path = directory + "/" + filename
                return BackupEntry(sourceID: sourceID, sourceName: "Photos", path: path, size: 100,
                    modified: date, checksum: "fixture-checksum", storedPath: "Versions/fixture/Photos/\(path)", salt: nil,
                    sourceKind: .photos, photoID: identified ? photoID(asset) : nil)
            }
        }
        func live(_ asset: Int, identityOffset: Int = 0) -> [InventoryItem] {
            resources.map { filename in
                let path = folder(asset) + "/" + filename
                return InventoryItem(url: URL(fileURLWithPath: "/fixture-only/\(path)"), path: path,
                    size: 100, modified: date, directory: false, photoID: photoID(asset + identityOffset))
            }
        }
        func requiresApproval(_ counts: (saved: Int, missing: Int)) -> Bool {
            let source = SourcePreview(sourceID: sourceID, sourceName: "Photos", available: counts.saved - counts.missing,
                saved: counts.saved, bytes: 0, missing: counts.missing, issues: [])
            return BackupPreview(sources: [source], totalBytes: 0, changes: []).requiresRemovalConfirmation
        }
        let rootCatalog = BackupEntry(sourceID: sourceID, sourceName: "Photos", path: "Photos-Albums.json", size: 100,
            modified: date, checksum: "fixture-catalog", storedPath: "Versions/fixture/Photos/Photos-Albums.json", salt: nil,
            sourceKind: .photos)
        let legacy = (1...50).flatMap { old($0) } + [rootCatalog]
        let migrated = DisappearanceGuard.counts(previous: legacy, current: (1...50).flatMap { live($0) }, photos: true)
        precondition(migrated.saved == 50 && migrated.missing == 0,
            "Legacy migration must count 50 logical assets, ignore directory/catalog entries, and match unchanged resource paths")
        precondition(!requiresApproval(migrated))

        let tenRemoved = DisappearanceGuard.counts(previous: legacy, current: (11...50).flatMap { live($0) }, photos: true)
        precondition(tenRemoved.saved == 50 && tenRemoved.missing == 10,
            "Ten removed Live Photo groups are ten missing assets, not thirty missing files")
        precondition(requiresApproval(tenRemoved), "Ten removals at exactly twenty percent must request approval")

        let nineRemoved = DisappearanceGuard.counts(previous: (1...40).flatMap { old($0) },
            current: (10...40).flatMap { live($0) }, photos: true)
        precondition(nineRemoved.saved == 40 && nineRemoved.missing == 9)
        precondition(!requiresApproval(nineRemoved), "Fewer than ten logical removals must not trigger the mass-removal guard")

        let belowRatio = DisappearanceGuard.counts(previous: (1...60).flatMap { old($0) },
            current: (11...60).flatMap { live($0) }, photos: true)
        precondition(belowRatio.saved == 60 && belowRatio.missing == 10)
        precondition(!requiresApproval(belowRatio), "Ten removals below the twenty-percent ratio must not trigger this guard")

        let identified = (1...20).flatMap { old($0, identified: true) }
        let impostors = DisappearanceGuard.counts(previous: identified,
            current: (1...20).flatMap { live($0, identityOffset: 1000) }, photos: true)
        precondition(impostors.saved == 20 && impostors.missing == 20,
            "Matching filenames must never override an already known, different photo identity")
        precondition(requiresApproval(impostors))

        let retained = DisappearanceGuard.counts(previous: identified,
            current: (1...20).flatMap { live($0) }, photos: true)
        precondition(retained.saved == 20 && retained.missing == 0)

        let mixed = DisappearanceGuard.counts(previous: (1...10).flatMap { old($0) } +
            (11...20).flatMap { old($0, identified: true) }, current: (1...20).flatMap { live($0) }, photos: true)
        precondition(mixed.saved == 20 && mixed.missing == 0,
            "A partially migrated catalogue must reconcile legacy paths and known UUID groups together")
        print("PASS: legacy Photos migration, logical asset counts, exact disappearance thresholds, UUID precedence, mixed catalogues; no PhotoKit reads")
    }
}
