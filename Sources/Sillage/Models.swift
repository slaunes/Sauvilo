import Foundation

enum Language: String, Codable, CaseIterable {
    case system, fr, en
}

enum SourceKind: String, Codable, CaseIterable {
    case folder, icloudDrive, photos, contacts, calendars, reminders, notes, mail, safariBookmarks, googleDrive, gmail, amazonS3, icloudMail, exportArchive
}

enum BackupMode: String, Codable, CaseIterable {
    case incremental, full, mirror
}

enum BackupFrequency: String, Codable, CaseIterable {
    case manual, hourly, daily, weekly
}

enum RunStatus: String, Codable, CaseIterable {
    case verified, completed, partial, failed, stopped
}

struct BackupSource: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var kind: SourceKind
    var path: String
    var enabled = true
    var includeEdits = true
    var includeShared = true
    var includeHidden = false
    var includeImages = true
    var includeVideos = true
    var albumFilter: [String] = []
    var exclusions: [String] = []
    var appleAccountOnly: Bool?
    var appleContainerIDs: [String]?
    var requiresEncryptedDestination: Bool?
    var exportCategory: String?
    var exportedAt: Date?
    var cloud: CloudProviders.Configuration?

    init(name: String, kind: SourceKind, path: String = "") {
        self.name = name
        self.kind = kind
        self.path = path
    }
}

struct BackupDestination: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var path: String
    var enabled = true
    var cloud: CloudProviders.Configuration?
    var encrypted = false
    var planOverride: BackupPlan?

    init(name: String, path: String = "") {
        self.name = name
        self.path = path
    }
}

struct BackupPlan: Codable, Equatable {
    var mode: BackupMode = .incremental
    var frequency: BackupFrequency = .manual
    var hour = 9
    var minute = 0
    var weekday = 2
    var retentionDays = 30
    var verify = true
    var offload = true
    var alerts = true
    var notifyAfterDays = 3
    var keepAllVersions: Bool?
    var requireACPower: Bool?
    var onlyWhenConnected: Bool?
    var bandwidthMBps: Int?

    var archivesAllVersions: Bool { keepAllVersions ?? true }

    func hasSameTiming(as other: BackupPlan) -> Bool {
        guard frequency == other.frequency else { return false }
        switch frequency {
        case .manual: return true
        case .hourly: return minute == other.minute
        case .daily: return hour == other.hour && minute == other.minute
        case .weekly: return weekday == other.weekday && hour == other.hour && minute == other.minute
        }
    }

    func next(after date: Date, calendar: Calendar = .current) -> Date? {
        var components = DateComponents()
        switch frequency {
        case .manual: return nil
        case .hourly:
            components.minute = max(0, min(59, minute))
        case .weekly:
            components.weekday = max(1, min(7, weekday))
            fallthrough
        case .daily:
            components.hour = max(0, min(23, hour))
            components.minute = max(0, min(59, minute))
        }
        components.second = 0
        return calendar.nextDate(after: date, matching: components, matchingPolicy: .nextTime)
    }
}

struct BackupRun: Identifiable, Codable, Equatable {
    var id = UUID()
    var started = Date()
    var finished: Date?
    var destinationID: UUID
    var destinationName: String
    var status: RunStatus = .failed
    var copied = 0
    var total = 0
    var bytes: Int64 = 0
    var issues: [String] = []
    var mode: BackupMode
    var failures: [BackupFailure]?
    var metrics: BackupMetrics?
    var isTrash: Bool?
    var scopeNotes: [String]?
}

enum OperationPhase: Equatable {
    case preparing, copying, uploading, verifying, finalizing

    func title(french: Bool) -> String {
        switch self {
        case .preparing: french ? "Préparation des sources" : "Preparing Sources"
        case .copying: french ? "Copie des éléments" : "Copying Items"
        case .uploading: french ? "Envoi vers la destination" : "Uploading to Destination"
        case .verifying: french ? "Vérification de la copie" : "Verifying the Backup"
        case .finalizing: french ? "Finalisation de la sauvegarde" : "Finalizing the Backup"
        }
    }
}

struct OperationState: Equatable {
    var title: String
    var detail: String
    var completed: Int
    var total: Int
    var paused = false
    var started = Date()
    var canPause: Bool
    var phase: OperationPhase?
    var phaseContext: String?
    var destinationName: String?
    var destinationIndex = 0
    var destinationCount = 0

    var fraction: Double? {
        guard total > 0 else { return nil }
        return min(1, max(0, Double(completed) / Double(total)))
    }
}

struct RestoreItem: Identifiable, Hashable {
    var id: String
    var path: String
    var size: Int64
    var modified: Date
    var sourceName: String
    var created: Date?
    var mimeType: String?
    var isDirectory = false
    var sourceKind: SourceKind?
    var checksum: String?
    var photoID: UUID?
    var albumIDs: [UUID]?
    var albumNames: [String]?
    var albumPaths: [String]?
    var favorite: Bool?
    var exportCategory: String?
    var exportedAt: Date?
    var photoOriginalFilename: String?
    var photoResourceType: Int?
}

struct BackupEntry: Codable, Equatable {
    var sourceID: UUID
    var sourceName: String
    var path: String
    var size: Int64
    var modified: Date
    var checksum: String
    var storedPath: String
    var salt: Data?
    var isDirectory = false
    var created: Date?
    var mimeType: String?
    var sourceKind: SourceKind?
    var photoID: UUID?
    var albumIDs: [UUID]?
    var albumNames: [String]?
    var albumPaths: [String]?
    var favorite: Bool?
    var exportCategory: String?
    var exportedAt: Date?

    var itemID: String { sourceID.uuidString + "/" + path }

    var item: RestoreItem {
        RestoreItem(id: itemID, path: path, size: size, modified: modified, sourceName: sourceName,
                    created: created, mimeType: mimeType, isDirectory: isDirectory, sourceKind: sourceKind,
                    checksum: checksum.isEmpty ? nil : checksum, photoID: photoID, albumIDs: albumIDs,
                    albumNames: albumNames, albumPaths: albumPaths, favorite: favorite,
                    exportCategory: exportCategory, exportedAt: exportedAt)
    }
}

struct Snapshot: Codable {
    var run: BackupRun
    var entries: [BackupEntry]
    var localFolder: String?
    var trashFolder: String?
}

struct Settings: Codable {
    var language: Language = .system
    var sources: [BackupSource] = []
    var destinations: [BackupDestination] = []
    var plan = BackupPlan()
    var runs: [BackupRun] = []
    var scheduleAnchors: [UUID: Date]?
    var monitoringSince: Date?
}

struct SillageError: LocalizedError {
    var french: String
    var english: String

    init(_ french: String, _ english: String) {
        self.french = french
        self.english = english
    }

    var errorDescription: String? { SauviloLocale.french ? french : english }
}

struct BackupFailure: Codable, Equatable {
    var sourceID: UUID
    var path: String?
}

struct StoredCatalog: Codable {
    var salt: Data
    var payload: Data
}

struct BackupMetrics: Codable, Equatable {
    var transferredBytes: Int64 = 0
    var largestFile: Int64 = 0
    var sourceCounts: [UUID: Int] = [:]
    var oldestPhoto: Date?
    var scanTime: Double = 0
    var copyTime: Double = 0
    var verifyTime: Double = 0
}

enum SauviloLocale {
    @TaskLocal static var french = Locale.preferredLanguages.first?.hasPrefix("fr") == true
}
