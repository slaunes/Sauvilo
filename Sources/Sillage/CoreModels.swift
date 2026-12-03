import Foundation

enum VerificationMode: String, Codable, CaseIterable {
    case quick, full, sample
}

enum ChangeKind: String, Codable, CaseIterable {
    case added, modified, removed, unchanged
}

struct InspectionItem: Codable, Sendable {
    var id: String
    var path: String
    var size: Int64?
    var modified: Date?
    var photoID: UUID?
    var archivePaths: [String]? = nil
}

struct PreviewChange: Identifiable, Codable, Sendable {
    var id: String
    var sourceName: String
    var path: String
    var kind: ChangeKind
    var size: Int64
}

struct SourcePreview: Identifiable, Codable, Sendable {
    var sourceID: UUID
    var sourceName: String
    var available: Int
    var saved: Int
    var bytes: Int64
    var missing: Int
    var issues: [String]
    var id: UUID { sourceID }
    var requiresRemovalConfirmation: Bool { DisappearanceGuard.requiresApproval(saved: saved, missing: missing) }
}

struct BackupPreview: Identifiable, Codable, Sendable {
    var id = UUID()
    var inspected = Date()
    var sources: [SourcePreview]
    var totalBytes: Int64
    var changes: [PreviewChange]
    var requiresRemovalConfirmation: Bool {
        sources.contains(where: \.requiresRemovalConfirmation)
    }
}

struct DestinationBackupPreview: Identifiable, Sendable {
    let destinationID: UUID
    let destinationName: String
    let preview: BackupPreview
    let configurationSignature: String
    let previousRunID: UUID?
    var id: UUID { destinationID }

    var disappearanceApproval: BackupDisappearanceApproval {
        BackupDisappearanceApproval(destinationID: destinationID, previousRunID: previousRunID, preview: preview)
    }
}

struct BackupDisappearanceApproval: Sendable {
    let destinationID: UUID
    let previousRunID: UUID?
    let changes: Set<String>

    init(destinationID: UUID, previousRunID: UUID?, preview: BackupPreview) {
        self.destinationID = destinationID
        self.previousRunID = previousRunID
        let reviewedSources = Set(preview.sources.filter(\.requiresRemovalConfirmation).map { $0.sourceID.uuidString })
        changes = Set(preview.changes.filter { change in
            change.kind == .removed && reviewedSources.contains(String(change.id.prefix { $0 != "/" }))
        }.map(\.id))
    }

    func covers(destinationID: UUID, previousRunID: UUID?, sourceID: UUID, missing: some Sequence<String>) -> Bool {
        self.destinationID == destinationID && self.previousRunID == previousRunID &&
            missing.allSatisfy { changes.contains(DisappearanceGuard.changeID(sourceID: sourceID, group: $0)) }
    }
}

struct RestoreReport: Identifiable, Codable {
    var id = UUID()
    var folderURL: URL
    var requested: Int
    var restored: Int
    var bytes: Int64
    var issues: [String]
    var finished: Date
}

struct InterruptedBackup: Codable {
    var schemaVersion = 1
    var configurationSignature: String
    var run: BackupRun
    var localFolder: String?
    var salt: Data?
    var entries: [BackupEntry] = []
    var completedSources: Set<UUID> = []
    var sourceInventories: [UUID: [InventoryItem]] = [:]
    var sourceIssues: [UUID: [String]] = [:]
}

struct InventoryItem: Codable {
    var url: URL
    var path: String
    var size: Int64
    var modified: Date
    var directory: Bool
    var created: Date?
    var mimeType: String?
    var photoID: UUID?
    var albumIDs: [UUID]?
    var albumNames: [String]?
    var albumPaths: [String]?
    var favorite: Bool?
}

struct PendingBackupError: LocalizedError {
    var french: String
    var english: String
    var errorDescription: String? { SauviloLocale.french ? french : english }
}

struct AppleAccountOption: Identifiable, Sendable {
    var id: String
    var name: String
}

/// Counts logical media where identities exist, while safely migrating legacy file-only catalogues.
enum DisappearanceGuard {
    static func requiresApproval(saved: Int, missing: Int) -> Bool {
        saved >= 10 && missing >= 10 && Double(missing) / Double(saved) >= 0.20
    }

    static func changeID(sourceID: UUID, group: String) -> String {
        "\(sourceID.uuidString)/removed/\(group)"
    }

    static func counts(previous: [BackupEntry], current: [InventoryItem], photos: Bool) -> (saved: Int, missing: Int) {
        let comparison = compare(previous: previous, current: current, photos: photos)
        return (comparison.saved, comparison.missing.count)
    }

    static func compare(previous: [BackupEntry], current: [InventoryItem], photos: Bool)
        -> (saved: Int, missing: [String: [BackupEntry]]) {
        let files = current.filter { !$0.directory }
        return compare(previous: previous, paths: Set(files.map(\.path)),
                       photoIDs: Set(files.compactMap(\.photoID)), photos: photos)
    }

    static func compare(previous: [BackupEntry], paths: Set<String>, photoIDs: Set<UUID>, photos: Bool)
        -> (saved: Int, missing: [String: [BackupEntry]]) {
        let groups = Dictionary(grouping: previous.filter { !$0.isDirectory && (!photos || $0.path.contains("/")) }) { entry in
            if let id = entry.photoID { return "photo:" + id.uuidString }
            return photos ? "legacy:" + (entry.path as NSString).deletingLastPathComponent : "file:" + entry.path
        }
        let missing = groups.filter { _, entries in
            if let id = entries[0].photoID { return !photoIDs.contains(id) }
            return !entries.contains { paths.contains($0.path) }
        }
        return (groups.count, missing)
    }
}
