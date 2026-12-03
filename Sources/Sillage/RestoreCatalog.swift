import Foundation
import Photos

struct RestoreCatalog {
    let items: [RestoreItem]
    let sources: [BrowserSource]
    let albums: [String]
    private let rows: [RestoreCatalogRow]

    init(items: [RestoreItem]) {
        self.items = items
        sources = BrowserSource.options(in: items)
        albums = items.backupAlbumOptions

        let photoFolders = Set(items.compactMap { item -> String? in
            guard !item.isDirectory, item.isArchivedPhoto,
                  item.isPhotoMedia || item.browserName == "metadata.json" else { return nil }
            return item.photoFolderID
        })
        let groups = Dictionary(grouping: items.filter { item in
            !item.isDirectory && item.photoFolderID.map(photoFolders.contains) == true
        }, by: \.photoFolderID)
        var seenFolders: Set<String> = []
        rows = items.compactMap { item in
            guard let folder = item.photoFolderID, let members = groups[folder], !members.isEmpty else {
                return .file(item)
            }
            guard seenFolders.insert(folder).inserted else { return nil }
            return .photo(folder, members)
        }
    }

    func results(_ query: RestoreCatalogQuery) -> [RestoreCatalogRow] {
        if query.kind == .directories {
            return items.filter { query.includes($0, titleMatches: false) }.map(RestoreCatalogRow.file)
        }
        return rows.compactMap { row -> RestoreCatalogRow? in
            let titleMatches = !query.search.isEmpty && row.photoName?.localizedStandardContains(query.search) == true
            let matching = row.items.filter { query.includes($0, titleMatches: titleMatches) }
            guard !matching.isEmpty else { return nil }
            return row.restricting(to: matching)
        }
    }

    static func selectionIDs(for item: RestoreItem, visibleItems: [RestoreItem]) -> [String] {
        guard item.isDirectory else { return [item.id] }
        let prefix = item.id + "/"
        return [item.id] + visibleItems.lazy.filter { $0.id.hasPrefix(prefix) }.map(\.id)
    }
}

struct RestoreCatalogQuery {
    var search = ""
    var kind: BrowserFileKind = .all
    var sourceID: String?
    var content = BackupContentFilter()
    var includeSystemFiles = false

    func includes(_ item: RestoreItem, titleMatches: Bool) -> Bool {
        if let sourceID, item.browserSourceID != sourceID { return false }
        if kind != .all, BrowserFileKind.category(for: item) != kind { return false }
        if !includeSystemFiles && item.isSystemFile { return false }
        if !content.includes(item) { return false }
        return search.isEmpty || titleMatches || item.path.localizedStandardContains(search)
            || item.sourceName.localizedStandardContains(search)
            || item.mimeType?.localizedStandardContains(search) == true
            || item.photoOriginalFilename?.localizedStandardContains(search) == true
    }
}

struct RestoreCatalogRow: Identifiable {
    let id: String
    let items: [RestoreItem]
    let isPhoto: Bool
    let media: RestoreItem?
    let photoName: String?
    let captureDate: Date?

    static func file(_ item: RestoreItem) -> Self {
        Self(id: item.id, items: [item], isPhoto: false, media: nil, photoName: nil, captureDate: nil)
    }

    static func photo(_ folder: String, _ items: [RestoreItem]) -> Self {
        let media = representative(in: items)
        let ordered = items.sorted {
            if $0.photoVariant == $1.photoVariant { return $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            return $0.photoVariant.rawValue < $1.photoVariant.rawValue
        }
        return Self(id: "photo:" + folder, items: ordered, isPhoto: true, media: media,
                    photoName: media?.recognizablePhotoName, captureDate: media?.created ?? ordered.first?.created)
    }

    func restricting(to items: [RestoreItem]) -> Self {
        Self(id: id, items: items, isPhoto: isPhoto, media: isPhoto ? Self.representative(in: items) : nil,
             photoName: photoName, captureDate: captureDate)
    }

    private static func representative(in items: [RestoreItem]) -> RestoreItem? {
        items.first(where: { $0.isPhotoMedia && $0.photoVariant == .original }) ?? items.first(where: \.isPhotoMedia)
    }
}

enum RestorePhotoVariant: Int {
    case original, edited, adjustments, editBase, metadata, other

    func title(french: Bool) -> String {
        switch self {
        case .original: french ? "Original" : "Original"
        case .edited: french ? "Version retouchée" : "Edited Version"
        case .adjustments: french ? "Réglages de retouche" : "Adjustments"
        case .editBase: french ? "Base de retouche" : "Edit Base"
        case .metadata: french ? "Métadonnées" : "Metadata"
        case .other: french ? "Fichier annexe" : "Supporting File"
        }
    }
}

extension RestoreItem {
    var browserName: String { String(path.split(separator: "/").last ?? Substring(path)) }
    var browserSourceID: String { String(id.prefix(while: { $0 != "/" })) }

    var photoVariant: RestorePhotoVariant {
        if browserName == "metadata.json" { return .metadata }
        if let type = photoResourceType.flatMap(PHAssetResourceType.init(rawValue:)) {
            switch type {
            case .photo, .video, .audio, .alternatePhoto, .pairedVideo: return .original
            case .fullSizePhoto, .fullSizeVideo, .fullSizePairedVideo: return .edited
            case .adjustmentData: return .adjustments
            case .adjustmentBasePhoto, .adjustmentBaseVideo, .adjustmentBasePairedVideo: return .editBase
            default: break
            }
        }
        let pieces = browserName.lowercased().split(separator: "-", maxSplits: 1)
        let name = pieces.count == 2 && pieces[0].allSatisfy(\.isNumber) ? pieces[1] : Substring(browserName.lowercased())
        if name.hasPrefix("edited-") { return .edited }
        if name.hasPrefix("adjustments-") { return .adjustments }
        if name.hasPrefix("edit-base-") { return .editBase }
        return isPhotoMedia ? .original : .other
    }

    var backupAlbums: [String] {
        if let paths = albumPaths, !paths.isEmpty { return paths }
        return albumNames ?? []
    }

    fileprivate var isArchivedPhoto: Bool { sourceKind == .photos || photoID != nil }

    fileprivate var photoFolderID: String? {
        guard isArchivedPhoto else { return nil }
        let folder = isDirectory ? path : (path as NSString).deletingLastPathComponent
        return folder.isEmpty ? nil : browserSourceID + "/" + folder
    }

    fileprivate var isPhotoMedia: Bool {
        mimeType?.hasPrefix("image/") == true || mimeType?.hasPrefix("video/") == true
            || mimeType?.hasPrefix("audio/") == true
    }

    fileprivate var isSystemFile: Bool {
        path.split(separator: "/").contains { $0 == ".DS_Store" || $0 == ".AppleDouble" || $0.hasPrefix("._") }
    }

    fileprivate var recognizablePhotoName: String? {
        let name = (photoOriginalFilename as NSString?)?.lastPathComponent ?? browserName
        let basename = (name as NSString).deletingPathExtension
        guard !name.isEmpty, UUID(uuidString: String(basename.prefix(36))) == nil else { return nil }
        return name
    }
}

struct BrowserSource: Identifiable {
    let id: String
    let name: String

    static func options(in items: [RestoreItem]) -> [Self] {
        let names = Dictionary(items.map { ($0.browserSourceID, $0.sourceName) }, uniquingKeysWith: { first, _ in first })
        let counts = Dictionary(grouping: names, by: \.value).mapValues(\.count)
        return names.map { id, name in
            let title = (counts[name] ?? 0) > 1 ? "\(name) · \(id.prefix(6))" : name
            return Self(id: id, name: title)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

enum BrowserFileKind: String, CaseIterable, Identifiable, Sendable {
    case all, images, videos, files, directories

    var id: Self { self }

    func title(french: Bool) -> String {
        switch self {
        case .all: french ? "Tous les éléments" : "All Items"
        case .images: french ? "Photos et images" : "Photos and Images"
        case .videos: french ? "Vidéos" : "Videos"
        case .files: french ? "Autres fichiers" : "Other Files"
        case .directories: french ? "Dossiers" : "Folders"
        }
    }

    static func category(for item: RestoreItem) -> Self {
        if item.isDirectory { return .directories }
        if item.mimeType?.hasPrefix("image/") == true { return .images }
        if item.mimeType?.hasPrefix("video/") == true { return .videos }
        return .files
    }

    static func symbol(for item: RestoreItem) -> String {
        switch category(for: item) {
        case .images: "photo"
        case .videos: "film"
        case .directories: "folder"
        default: item.mimeType == "message/rfc822" ? "envelope" : "doc"
        }
    }
}

struct BackupContentFilter: Equatable, Sendable {
    var album: String?
    var start: Date?
    var end: Date?

    func includes(_ item: RestoreItem) -> Bool {
        // A selected directory restores descendants. Restrict album and date filters to individual files.
        if (album != nil || start != nil || end != nil) && item.isDirectory { return false }
        if let album, !item.backupAlbums.contains(album) { return false }
        if start != nil || end != nil {
            guard let created = item.created else { return false }
            let calendar = Calendar.current
            if let start, created < calendar.startOfDay(for: start) { return false }
            if let end {
                let endExclusive = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) ?? end
                if created >= endExclusive { return false }
            }
        }
        return true
    }
}

extension Array where Element == RestoreItem {
    var backupAlbumOptions: [String] {
        [String](Set(flatMap(\.backupAlbums))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

struct BackupRestoreContext {
    let search: String
    let kind: BrowserFileKind
    let sourceID: String?
    let content: BackupContentFilter
}
