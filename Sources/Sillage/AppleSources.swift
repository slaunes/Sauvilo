import Contacts
import CryptoKit
import Darwin
import EventKit
import Foundation
import Photos

/// Reads data from system libraries after macOS authorization and stages portable files.
enum AppleSources {
    private enum SourceError: LocalizedError {
        case permission(String)
        case albumUnavailable(String)
        case resourceUnavailable
        case emptySelection
        case iCloudSourceUnavailable(String)
        case invalidCalendarDates(String)
        case calendarExport(String)
        case contactsContainerUnavailable

        var errorDescription: String? {
            let french = SauviloLocale.french
            switch self {
            case .permission(let name):
                return french ? "Autorisez l’accès à \(name) dans les Réglages Système."
                    : "Allow access to \(name) in System Settings."
            case .albumUnavailable(let name):
                return french ? "L’album « \(name) » est introuvable."
                    : "The album ‘\(name)’ could not be found."
            case .resourceUnavailable:
                return french ? "Aucun média exportable pour cet élément."
                    : "No exportable media for this item."
            case .emptySelection:
                return french ? "Sélectionnez les photos, les vidéos, ou les deux."
                    : "Select photos, videos, or both."
            case .contactsContainerUnavailable:
                return french ? "Le compte Contacts choisi est introuvable. Sélectionnez à nouveau le compte à sauvegarder."
                    : "The selected Contacts account is unavailable. Select the account to back up again."
            case .calendarExport(let detail):
                return french ? "Export Calendrier incomplet : \(detail)" : "Incomplete Calendar export: \(detail)"
            case .invalidCalendarDates(let name):
                return french ? "Les dates de l’événement « \(name) » sont invalides."
                    : "Event ‘\(name)’ has invalid dates."
            case .iCloudSourceUnavailable(let name):
                return french ? "Impossible d’identifier le compte iCloud dans \(name). Vérifiez sa synchronisation dans Réglages Système."
                    : "Could not identify the iCloud account in \(name). Check that it is syncing in System Settings."
            }
        }
    }

    private struct PhotoInfo: Codable, Equatable {
        let identifier: String
        let creationDate: Date?
        let modificationDate: Date?
        let width: Int
        let height: Int
        let favorite: Bool
        let hidden: Bool
        let latitude: Double?
        let longitude: Double?
        let resources: [PhotoResourceInfo]
        var identity: PhotoIdentityRecord?
        var albumIDs: [UUID]?
        var albumNames: [String]?
        var albumPaths: [String]?
    }

    private struct PhotoResourceInfo: Codable, Equatable {
        let file: String
        let originalFilename: String
        let contentType: String
        let photoKitResourceType: Int
    }

    private struct PhotoArchive: Codable {
        let photo: PhotoInfo
        let sha256: [String: String]
    }

    private struct PhotoCollectionArchive: Codable {
        var schemaVersion = 1
        var libraryID: String
        var selectedAssetIDs: [UUID]
        var collections: [PhotoCollectionRecord]
    }

    private struct PhotoCollectionRecord: Codable {
        var id: UUID
        var identifier: String
        var identity: PhotoIdentityRecord
        var parentID: UUID?
        var position: Int
        var name: String
        var path: String
        var kind: String
        var assetIDs: [UUID]
    }

    private struct PhotoMembership {
        var ids: [UUID] = []
        var names: [String] = []
        var paths: [String] = []
    }

    /// Enumerates logical assets and filenames without downloading any original media.
    /// PhotoKit does not expose a public resource-size API; unknown sizes stay nil.
    static func inspectPhotos(_ source: BackupSource, includeArchivePaths: Bool = false) async throws -> [InspectionItem] {
        guard source.includeImages || source.includeVideos else { throw SourceError.emptySelection }
        let authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard authorization == .authorized else { throw SourceError.permission("Photos") }
        let options = photoOptions(includeHidden: source.includeHidden, includeShared: source.includeShared,
            includeImages: source.includeImages, includeVideos: source.includeVideos)
        let titles = source.albumFilter.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let selections = try photoSelections(for: titles, includeShared: source.includeShared, options: options)
        let registry = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sauvilo/PhotoIdentity/Registry.json")
        let localScope = try PhotoIdentityStore.localLibraryScope(registryURL: registry)
        let accountScope = iCloudIdentityScope()
        var seen = Set<String>()
        var inspected: [InspectionItem] = []
        for selection in selections {
            for offset in stride(from: 0, to: selection.count, by: 100) {
                try Task.checkCancellation()
                let assets = (offset..<min(offset + 100, selection.count)).map { selection.object(at: $0) }
                    .filter { seen.insert($0.localIdentifier).inserted }
                let identifiers = assets.map(\.localIdentifier)
                let mappings = accountScope == nil ? [:] : PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: identifiers)
                let inputs = identifiers.map { identifier in
                    PhotoIdentityInput(localIdentifier: identifier,
                        cloudIdentifier: (try? mappings[identifier]?.get())?.stringValue)
                }
                let identities = try PhotoIdentityStore.resolve(inputs, registryURL: registry,
                    localScope: localScope, cloudScope: accountScope)
                for asset in assets {
                    guard let identity = identities[asset.localIdentifier] else { throw SourceError.resourceUnavailable }
                    let resources = PHAssetResource.assetResources(for: asset)
                    let filename = resources.first?.originalFilename ?? asset.localIdentifier
                    var archivePaths: [String]?
                    if includeArchivePaths {
                        let archive = try plannedPhotoArchive(asset, resources: resources, includeEdits: source.includeEdits)
                        archivePaths = (archive.details.map(\.file) + ["metadata.json"]).map { archive.folder + "/" + $0 }
                    }
                    inspected.append(InspectionItem(id: source.id.uuidString + "/" + identity.id.uuidString,
                        path: filename, size: nil, modified: asset.modificationDate, photoID: identity.id, archivePaths: archivePaths))
                }
            }
        }
        return inspected
    }

    private static func photoOptions(includeHidden: Bool, includeShared: Bool,
                                     includeImages: Bool, includeVideos: Bool) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = includeHidden
        options.includeAssetSourceTypes = includeShared ? [.typeUserLibrary, .typeCloudShared] : [.typeUserLibrary]
        if includeImages != includeVideos {
            let mediaType: PHAssetMediaType = includeImages ? .image : .video
            options.predicate = NSPredicate(format: "mediaType == %d", mediaType.rawValue)
        } else {
            options.predicate = NSPredicate(format: "mediaType IN %@", [PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue])
        }
        return options
    }

    static func stagePhotos(
        into folder: URL,
        includeEdits: Bool,
        includeShared: Bool,
        includeHidden: Bool,
        includeImages: Bool,
        includeVideos: Bool,
        albumFilter: [String],
        progress: @escaping (String) -> Void,
        cacheRoot: URL? = nil,
        assetProgress: @escaping (String, Int, Int) async throws -> Void = { _, _, _ in },
        identityRegistryURL: URL? = nil
    ) async throws -> [String] {
        guard includeImages || includeVideos else { throw SourceError.emptySelection }
        let authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard authorization == .authorized else { throw SourceError.permission("Photos") }

        let options = photoOptions(includeHidden: includeHidden, includeShared: includeShared,
            includeImages: includeImages, includeVideos: includeVideos)

        let selectedAlbums = albumFilter.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let results = try photoSelections(for: selectedAlbums, includeShared: includeShared, options: options)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var identifiers: [String] = []
        var selectedIDs = Set<String>()
        for result in results {
            for index in 0..<result.count {
                try Task.checkCancellation()
                let identifier = result.object(at: index).localIdentifier
                if selectedIDs.insert(identifier).inserted { identifiers.append(identifier) }
            }
        }
        let total = identifiers.count
        let registry = identityRegistryURL ?? FileManager.default.urls(for: .applicationSupportDirectory,
            in: .userDomainMask)[0].appendingPathComponent("Sauvilo/PhotoIdentity/Registry.json")
        let localScope = try PhotoIdentityStore.localLibraryScope(registryURL: registry)
        let accountScope = iCloudIdentityScope()
        let recovered = try recoveredPhotoIdentities(cacheRoot) + recoveredPhotoIdentities(folder)
        var identities: [String: PhotoIdentityRecord] = [:]
        for offset in stride(from: 0, to: identifiers.count, by: 100) {
            try await assetProgress("", 0, total)
            let batch = Array(identifiers[offset..<min(offset + 100, identifiers.count)])
            let mappings = accountScope == nil ? [:] : PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: batch)
            let inputs = batch.map { identifier -> PhotoIdentityInput in
                let cloud = (try? mappings[identifier]?.get())?.stringValue
                return PhotoIdentityInput(localIdentifier: identifier, cloudIdentifier: cloud)
            }
            let resolved = try PhotoIdentityStore.resolve(inputs, registryURL: registry, localScope: localScope,
                cloudScope: accountScope, recovered: offset == 0 ? recovered : [])
            identities.merge(resolved, uniquingKeysWith: { first, _ in first })
        }
        let collections = try photoCollections(identities: identities, selectedIDs: selectedIDs,
            options: options, includeShared: includeShared, registry: registry, localScope: localScope,
            accountScope: accountScope, cacheRoot: cacheRoot)
        var membership: [UUID: PhotoMembership] = [:]
        for collection in collections {
            for assetID in collection.assetIDs {
                var entry = membership[assetID] ?? PhotoMembership()
                entry.ids.append(collection.id)
                entry.names.append(collection.name)
                entry.paths.append(collection.path)
                membership[assetID] = entry
            }
        }
        let collectionArchive = PhotoCollectionArchive(libraryID: localScope,
            selectedAssetIDs: identifiers.compactMap { identities[$0]?.id }, collections: collections)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(collectionArchive).write(to: folder.appendingPathComponent("Photos-Albums.json"), options: .atomic)
        var remainingIDs = selectedIDs
        var completed = 0
        var failures = [String]()
        try await assetProgress("", completed, total)
        for result in results {
            for index in 0..<result.count {
                try Task.checkCancellation()
                let asset = result.object(at: index)
                guard remainingIDs.remove(asset.localIdentifier) != nil else { continue }
                let resources = PHAssetResource.assetResources(for: asset)
                let displayFilename = resources.first?.originalFilename ?? asset.localIdentifier
                try await assetProgress(displayFilename, completed, total)
                progress(displayFilename)
                do {
                    guard let identity = identities[asset.localIdentifier] else { throw SourceError.resourceUnavailable }
                    try await stage(asset, resources: resources, identity: identity,
                                    membership: membership[identity.id] ?? PhotoMembership(), into: folder,
                                    includeEdits: includeEdits, cacheRoot: cacheRoot)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failures.append("\(displayFilename) — \(error.localizedDescription)")
                }
                completed += 1
            }
        }
        try Task.checkCancellation()
        if total > 0 { try await assetProgress("", completed, total) }
        return failures
    }

    private static func photoCollections(
        identities: [String: PhotoIdentityRecord],
        selectedIDs: Set<String>,
        options: PHFetchOptions,
        includeShared: Bool,
        registry: URL,
        localScope: String,
        accountScope: String?,
        cacheRoot: URL?
    ) throws -> [PhotoCollectionRecord] {
        struct Node {
            var collection: PHCollection
            var parent: String?
            var position: Int
            var path: String
            var kind: String
        }
        var nodes: [Node] = []
        var visited = Set<String>()
        func visit(_ result: PHFetchResult<PHCollection>, parent: String?, path: String, depth: Int) throws {
            guard depth < 256 else { throw SourceError.resourceUnavailable }
            for index in 0..<result.count {
                try Task.checkCancellation()
                let collection = result.object(at: index)
                guard visited.insert(collection.localIdentifier).inserted else { continue }
                if let album = collection as? PHAssetCollection,
                   album.assetCollectionSubtype == .albumCloudShared && !includeShared { continue }
                let name = collection.localizedTitle ?? (SauviloLocale.french ? "Sans titre" : "Untitled")
                let itemPath = path.isEmpty ? name : path + "/" + name
                let kind = collection is PHCollectionList ? "folder" :
                    ((collection as? PHAssetCollection)?.assetCollectionSubtype == .albumCloudShared ? "sharedAlbum" : "album")
                nodes.append(Node(collection: collection, parent: parent, position: index, path: itemPath, kind: kind))
                if let folder = collection as? PHCollectionList {
                    try visit(PHCollection.fetchCollections(in: folder, options: nil),
                              parent: folder.localIdentifier, path: itemPath, depth: depth + 1)
                }
            }
        }
        try visit(PHCollectionList.fetchTopLevelUserCollections(with: nil), parent: nil, path: "", depth: 0)
        var appendedPosition = nodes.filter { $0.parent == nil }.count
        for type in [PHAssetCollectionType.album, .smartAlbum] {
            let result = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            for index in 0..<result.count {
                try Task.checkCancellation()
                let album = result.object(at: index)
                guard includeShared || album.assetCollectionSubtype != .albumCloudShared,
                      visited.insert(album.localIdentifier).inserted else { continue }
                let name = album.localizedTitle ?? (SauviloLocale.french ? "Sans titre" : "Untitled")
                nodes.append(Node(collection: album, parent: nil, position: appendedPosition, path: name,
                    kind: type == .smartAlbum ? "smartAlbum" :
                        (album.assetCollectionSubtype == .albumCloudShared ? "sharedAlbum" : "album")))
                appendedPosition += 1
            }
        }

        var recovered: [PhotoIdentityRecord] = []
        if let cacheRoot {
            let catalog = cacheRoot.appendingPathComponent("Photos-Albums.json")
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            if let values = try? catalog.resourceValues(forKeys: keys), values.isRegularFile == true,
               values.isSymbolicLink != true, let bytes = values.fileSize, bytes <= 64 * 1024 * 1024,
               let data = try? Data(contentsOf: catalog),
               let archive = try? JSONDecoder().decode(PhotoCollectionArchive.self, from: data) {
                recovered = archive.collections.map(\.identity)
            }
        }
        var collectionIdentities: [String: PhotoIdentityRecord] = [:]
        let ids = nodes.map { $0.collection.localIdentifier }
        for offset in stride(from: 0, to: ids.count, by: 100) {
            try Task.checkCancellation()
            let batch = Array(ids[offset..<min(offset + 100, ids.count)])
            let mappings = accountScope == nil ? [:] : PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: batch)
            let inputs = batch.map { identifier in
                PhotoIdentityInput(localIdentifier: identifier,
                    cloudIdentifier: (try? mappings[identifier]?.get())?.stringValue)
            }
            let resolved = try PhotoIdentityStore.resolve(inputs, registryURL: registry,
                localScope: localScope + "/collections", cloudScope: accountScope.map { $0 + "/collections" },
                recovered: offset == 0 ? recovered : [])
            collectionIdentities.merge(resolved, uniquingKeysWith: { first, _ in first })
        }
        return try nodes.map { node in
            guard let identity = collectionIdentities[node.collection.localIdentifier] else { throw SourceError.resourceUnavailable }
            var members: [UUID] = []
            if let album = node.collection as? PHAssetCollection {
                let assets = PHAsset.fetchAssets(in: album, options: options)
                for index in 0..<assets.count {
                    try Task.checkCancellation()
                    let identifier = assets.object(at: index).localIdentifier
                    if selectedIDs.contains(identifier), let id = identities[identifier]?.id { members.append(id) }
                }
            }
            return PhotoCollectionRecord(id: identity.id, identifier: node.collection.localIdentifier, identity: identity,
                parentID: node.parent.flatMap { collectionIdentities[$0]?.id }, position: node.position,
                name: node.collection.localizedTitle ?? (SauviloLocale.french ? "Sans titre" : "Untitled"),
                path: node.path, kind: node.kind, assetIDs: members)
        }
    }

    private static func iCloudIdentityScope() -> String? {
        guard let token = FileManager.default.ubiquityIdentityToken,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
        else { return nil }
        return "icloud-" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func recoveredPhotoIdentities(_ cache: URL?) throws -> [PhotoIdentityRecord] {
        guard let cache else { return [] }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let cached = try? cache.resourceValues(forKeys: keys),
              cached.isDirectory == true, cached.isSymbolicLink != true else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var records: [PhotoIdentityRecord] = []
        for folder in try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(keys)) {
            try Task.checkCancellation()
            guard let values = try? folder.resourceValues(forKeys: keys),
                  values.isDirectory == true && values.isSymbolicLink != true else { continue }
            let metadata = folder.appendingPathComponent("metadata.json")
            guard let info = try? metadata.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink != true, let size = info.fileSize, size <= 128 * 1024,
                  let bytes = try? Data(contentsOf: metadata),
                  let archived = try? decoder.decode(PhotoArchive.self, from: bytes),
                  let record = archived.photo.identity else { continue }
            records.append(record)
        }
        return records
    }

    private static func photoSelections(
        for albumFilter: [String],
        includeShared: Bool,
        options: PHFetchOptions
    ) throws -> [PHFetchResult<PHAsset>] {
        guard !albumFilter.isEmpty else { return [PHAsset.fetchAssets(with: options)] }

        let subtypes: [PHAssetCollectionSubtype] = includeShared ? [.albumRegular, .albumCloudShared] : [.albumRegular]
        var albumsByTitle = [String: [PHAssetCollection]]()
        for subtype in subtypes {
            PHAssetCollection.fetchAssetCollections(with: .album, subtype: subtype, options: nil)
                .enumerateObjects { album, _, _ in
                    if let title = album.localizedTitle {
                        albumsByTitle[title, default: []].append(album)
                    }
                }
        }
        return try albumFilter.flatMap { title in
            guard let albums = albumsByTitle[title] else { throw SourceError.albumUnavailable(title) }
            return albums.map { PHAsset.fetchAssets(in: $0, options: options) }
        }
    }

    private static func plannedPhotoArchive(_ asset: PHAsset, resources: [PHAssetResource], includeEdits: Bool) throws
        -> (folder: String, resources: [PHAssetResource], details: [PhotoResourceInfo]) {
        let originals: Set<PHAssetResourceType> = [.photo, .video, .audio, .alternatePhoto, .pairedVideo]
        let sharedFallback = asset.sourceType.contains(.typeCloudShared)
            && !resources.contains(where: { originals.contains($0.type) })
        let chosen = resources.filter { item in
            includeEdits || originals.contains(item.type) || (sharedFallback && item.type != .adjustmentData)
        }.sorted {
            if $0.type.rawValue != $1.type.rawValue { return $0.type.rawValue < $1.type.rawValue }
            return $0.originalFilename < $1.originalFilename
        }
        guard let primary = chosen.first else { throw SourceError.resourceUnavailable }

        let identifier = digest(asset.localIdentifier)
        let basename = safeComponent((primary.originalFilename as NSString).deletingPathExtension)
        let name = "\(basename)-\(identifier.prefix(16))"
        var details = [PhotoResourceInfo]()
        var filenames = Set(["metadata.json"])
        for resource in chosen {
            let originalName = safeComponent((resource.originalFilename as NSString).lastPathComponent)
            let requestedName = originals.contains(resource.type) || sharedFallback
                ? originalName : "\(resourceLabel(resource.type))-\(originalName)"
            var name = requestedName
            var index = 1
            while !filenames.insert(name.lowercased()).inserted {
                index += 1
                name = "\(index)-\(requestedName)"
            }
            details.append(PhotoResourceInfo(file: name, originalFilename: resource.originalFilename,
                                             contentType: resource.uniformTypeIdentifier, photoKitResourceType: resource.type.rawValue))
        }
        return (name, chosen, details)
    }

    private static func stage(
        _ asset: PHAsset,
        resources: [PHAssetResource],
        identity: PhotoIdentityRecord,
        membership: PhotoMembership,
        into folder: URL,
        includeEdits: Bool,
        cacheRoot: URL?
    ) async throws {
        let (name, chosen, details) = try plannedPhotoArchive(asset, resources: resources, includeEdits: includeEdits)
        let directory = folder.appendingPathComponent(name, isDirectory: true)
        let temporary = folder.appendingPathComponent(".sillage-photo-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: temporary) }

        let info = PhotoInfo(identifier: asset.localIdentifier, creationDate: asset.creationDate,
                             modificationDate: asset.modificationDate, width: asset.pixelWidth, height: asset.pixelHeight,
                             favorite: asset.isFavorite, hidden: asset.isHidden, latitude: asset.location?.coordinate.latitude,
                             longitude: asset.location?.coordinate.longitude, resources: details, identity: identity,
                             albumIDs: membership.ids, albumNames: membership.names, albumPaths: membership.paths)
        var hashes = [String: String]()
        if let saved = try verifiedCache(at: directory, matching: info, into: temporary) {
            hashes = saved
        } else if let cached = cacheRoot?.appendingPathComponent(name, isDirectory: true),
                  let saved = try verifiedCache(at: cached, matching: info, into: temporary) {
            hashes = saved
        } else {
            let requestOptions = PHAssetResourceRequestOptions()
            requestOptions.isNetworkAccessAllowed = true
            for (resource, detail) in zip(chosen, details) {
                try Task.checkCancellation()
                let target = temporary.appendingPathComponent(detail.file)
                try await download(resource, to: target, options: requestOptions)
                if let date = asset.modificationDate ?? asset.creationDate {
                    try files.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
                }
                hashes[detail.file] = try fileDigest(target)
            }
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metadata = temporary.appendingPathComponent("metadata.json")
        try encoder.encode(PhotoArchive(photo: info, sha256: hashes)).write(to: metadata, options: .atomic)
        // Membership may change without changing the asset's modificationDate. Keep the metadata file's
        // own write time so incremental runs cannot reuse stale albums when verification is disabled.
        try Task.checkCancellation()
        try replaceStagedPhoto(at: directory, with: temporary, photoID: identity.id,
                               localIdentifier: asset.localIdentifier)
    }

    /// Replaces only a previously exported asset owned by this staging run, after its replacement is ready.
    /// The source library and immutable previous backups are never touched.
    static func replaceStagedPhoto(at directory: URL, with temporary: URL,
                                   photoID: UUID, localIdentifier: String) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else {
            try files.moveItem(at: temporary, to: directory)
            return
        }
        let metadata = directory.appendingPathComponent("metadata.json")
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let directoryValues = try directory.resourceValues(forKeys: keys)
        let metadataValues = try metadata.resourceValues(forKeys: keys)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true,
              metadataValues.isRegularFile == true, metadataValues.isSymbolicLink != true,
              let bytes = metadataValues.fileSize, (1...524_288).contains(bytes),
              let archived = try? decoder.decode(PhotoArchive.self, from: Data(contentsOf: metadata)),
              archived.photo.identity?.id == photoID, archived.photo.identifier == localIdentifier else {
            throw CocoaError(.fileWriteFileExists)
        }
        if renamex_np(temporary.path, directory.path, UInt32(RENAME_SWAP)) == 0 { return }
        let swapError = errno
        guard [ENOTSUP, EINVAL, ENOSYS].contains(swapError) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(swapError))
        }
        // Some NAS/exFAT filesystems lack atomic directory exchange; leave the old directory recoverable
        // until replacement succeeds, and restore it on failure.
        let old = directory.deletingLastPathComponent().appendingPathComponent(".sauvilo-photo-old-" + UUID().uuidString)
        try files.moveItem(at: directory, to: old)
        do { try files.moveItem(at: temporary, to: directory) }
        catch {
            if !files.fileExists(atPath: directory.path) { try? files.moveItem(at: old, to: directory) }
            throw error
        }
        try? files.removeItem(at: old)
    }

    private static func download(_ resource: PHAssetResource, to target: URL, options: PHAssetResourceRequestOptions) async throws {
        let created = FileManager.default.createFile(atPath: target.path, contents: nil)
        guard created else { throw CocoaError(.fileWriteUnknown) }
        let transfer = try PhotoTransfer(target: target)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                transfer.start(resource, options: options, continuation: continuation)
            }
        } onCancel: {
            transfer.cancel()
        }
    }

    /// Serializes writes with cancellation so the caller may remove the staging file as soon as it returns.
    private final class PhotoTransfer: @unchecked Sendable {
        private let lock = NSLock()
        private let file: FileHandle
        private let manager = PHAssetResourceManager.default()
        private var continuation: CheckedContinuation<Void, Error>?
        private var requestID: PHAssetResourceDataRequestID?
        private var finished = false
        private var needsCancellation = false

        init(target: URL) throws {
            file = try FileHandle(forWritingTo: target)
        }

        func start(_ resource: PHAssetResource, options: PHAssetResourceRequestOptions,
                   continuation: CheckedContinuation<Void, Error>) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            lock.unlock()

            let id = manager.requestData(for: resource, options: options) { data in
                self.write(data)
            } completionHandler: { error in
                self.finish(error, cancelRequest: false)
            }

            lock.lock()
            requestID = id
            let cancelWhenStarted = needsCancellation
            lock.unlock()
            if cancelWhenStarted { manager.cancelDataRequest(id) }
        }

        private func write(_ data: Data) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            do {
                try file.write(contentsOf: data)
                lock.unlock()
            } catch {
                lock.unlock()
                finish(error, cancelRequest: true)
            }
        }

        func cancel() {
            finish(CancellationError(), cancelRequest: true)
        }

        private func finish(_ error: Error?, cancelRequest: Bool) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            needsCancellation = cancelRequest
            let completion = continuation
            continuation = nil
            let id = requestID
            let closingError: Error?
            do {
                try file.close()
                closingError = nil
            } catch {
                closingError = error
            }
            lock.unlock()

            if let error = error ?? closingError { completion?.resume(throwing: error) }
            else { completion?.resume() }
            if cancelRequest, let id {
                DispatchQueue.global(qos: .utility).async { self.manager.cancelDataRequest(id) }
            }
        }
    }

    private static func verifiedCache(at directory: URL, matching info: PhotoInfo, into temporary: URL) throws -> [String: String]? {
        guard info.modificationDate != nil else { return nil }
        let metadata = directory.appendingPathComponent("metadata.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var staged = [URL]()
        do {
            let directoryValues = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else { return nil }
            let metadataValues = try metadata.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard metadataValues.isRegularFile == true, metadataValues.isSymbolicLink != true,
                  let size = metadataValues.fileSize, size <= 128 * 1024 else { return nil }
            let archived = try decoder.decode(PhotoArchive.self, from: Data(contentsOf: metadata))
            var previous = archived.photo
            // Identity metadata can be added without refetching unchanged media.
            previous.identity = info.identity
            previous.albumIDs = info.albumIDs
            previous.albumNames = info.albumNames
            previous.albumPaths = info.albumPaths
            guard previous == info else { return nil }
            let manager = FileManager.default
            for resource in info.resources {
                try Task.checkCancellation()
                let source = directory.appendingPathComponent(resource.file)
                let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      let expected = archived.sha256[resource.file], try fileDigest(source) == expected else {
                    for target in staged { try manager.removeItem(at: target) }
                    return nil
                }
                let target = temporary.appendingPathComponent(resource.file)
                staged.append(target)
                do { try manager.linkItem(at: source, to: target) }
                catch { try manager.copyItem(at: source, to: target) }
            }
            return archived.sha256
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let manager = FileManager.default
            for target in staged where manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            return nil
        }
    }

    private static func resourceLabel(_ type: PHAssetResourceType) -> String {
        switch type {
        case .fullSizePhoto, .fullSizeVideo, .fullSizePairedVideo: return "Edited"
        case .adjustmentData: return "Adjustments"
        case .adjustmentBasePhoto, .adjustmentBaseVideo, .adjustmentBasePairedVideo: return "Edit-base"
        default: return "Resource-\(type.rawValue)"
        }
    }

    /// Provider names are user-editable, so explicit mapping is required when iCloud is renamed.
    static func availableContactAccounts() async throws -> [AppleAccountOption] {
        let store = CNContactStore()
        guard try await store.requestAccess(for: .contacts),
              CNContactStore.authorizationStatus(for: .contacts) == .authorized else { throw SourceError.permission("Contacts") }
        return try store.containers(matching: nil).map { container in
            let kind: String
            switch container.type {
            case .local: kind = SauviloLocale.french ? "Sur mon Mac" : "On My Mac"
            case .cardDAV: kind = "CardDAV"
            case .exchange: kind = "Exchange"
            default: kind = "Contacts"
            }
            let name = container.name.isEmpty ? kind : "\(container.name) · \(kind)"
            return AppleAccountOption(id: container.identifier, name: name)
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    static func availableCalendarAccounts() async throws -> [AppleAccountOption] {
        let store = EKEventStore()
        let allowed: Bool = try await withCheckedThrowingContinuation { continuation in
            store.requestFullAccessToEvents { granted, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: granted) }
            }
        }
        guard allowed else { throw SourceError.permission(SauviloLocale.french ? "Calendrier" : "Calendar") }
        return store.sources.filter { source in
            store.calendars(for: .event).contains { $0.source.sourceIdentifier == source.sourceIdentifier }
        }.map { AppleAccountOption(id: $0.sourceIdentifier, name: $0.title) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    static func stageContacts(into folder: URL, icloudOnly: Bool = false,
                              containerIDs: [String]? = nil) async throws {
        let store = CNContactStore()
        guard try await store.requestAccess(for: .contacts),
              CNContactStore.authorizationStatus(for: .contacts) == .authorized else { throw SourceError.permission("Contacts") }
        let selected: [String]?
        if let containerIDs, !containerIDs.isEmpty {
            let available = try store.containers(matching: nil)
            let identifiers = Set(containerIDs)
            guard identifiers.isSubset(of: Set(available.map(\.identifier))) else {
                throw SourceError.contactsContainerUnavailable
            }
            selected = identifiers.sorted()
        } else if icloudOnly {
            guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
                throw SourceError.permission("Contacts")
            }
            let matches = try store.containers(matching: nil).filter { $0.type == .cardDAV && isICloudName($0.name) }
            guard matches.count == 1, let container = matches.first else {
                throw SourceError.iCloudSourceUnavailable("Contacts")
            }
            selected = [container.identifier]
        } else { selected = nil }
        var contacts: [String: CNContact] = [:]
        for identifier in selected?.map({ Optional($0) }) ?? [nil] {
            let request = CNContactFetchRequest(keysToFetch: [CNContactVCardSerialization.descriptorForRequiredKeys()])
            if let identifier {
                // Unified cards can merge properties from linked contacts in other containers.
                request.unifyResults = false
                request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: identifier)
            }
            try store.enumerateContacts(with: request) { contact, stop in
                if Task.isCancelled { stop.pointee = true; return }
                contacts[contact.identifier] = contact
            }
            try Task.checkCancellation()
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = contacts.isEmpty ? Data() : try CNContactVCardSerialization.data(with: contacts.values.sorted { $0.identifier < $1.identifier })
        try data.write(to: folder.appendingPathComponent("Contacts.vcf"), options: .atomic)
    }

    struct CalendarDateContext {
        var allDay: Bool
        var zone: TimeZone?
    }

    private struct CalendarMaster {
        var uid: String
        var recurrence: String
        var excluded: [Date]
        var start: Date
        var end: Date
        var allDay: Bool
        var sequence: Int
    }

    /// Calendar's read-only scripting API enumerates stored events without EventKit's bounded date query.
    /// EventKit supplies timezone/alarms/meeting metadata; the scripting result supplies masters and exclusions.
    static func stageCalendars(into folder: URL, icloudOnly: Bool = false,
                               containerIDs: [String]? = nil) async throws {
        let store = EKEventStore()
        let allowed: Bool = try await withCheckedThrowingContinuation { continuation in
            store.requestFullAccessToEvents { granted, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: granted) }
            }
        }
        let calendarApp = SauviloLocale.french ? "Calendrier" : "Calendar"
        guard allowed else { throw SourceError.permission(calendarApp) }
        let items: [EKCalendar]
        if let containerIDs, !containerIDs.isEmpty {
            let identifiers = Set(containerIDs)
            guard identifiers.isSubset(of: Set(store.sources.map(\.sourceIdentifier))) else {
                throw SourceError.calendarExport(SauviloLocale.french
                    ? "Le compte choisi est introuvable. Sélectionnez à nouveau le compte Calendrier."
                    : "The selected account is unavailable. Select the Calendar account again.")
            }
            items = store.calendars(for: .event).filter { identifiers.contains($0.source.sourceIdentifier) }
        } else if icloudOnly {
            let matches = store.sources.filter { $0.sourceType == .calDAV && isICloudName($0.title) }
            guard matches.count == 1, let source = matches.first else {
                throw SourceError.iCloudSourceUnavailable(calendarApp)
            }
            items = store.calendars(for: .event).filter { $0.source.sourceIdentifier == source.sourceIdentifier }
        } else {
            items = store.calendars(for: .event)
        }
        let calendarIDs = items.map(\.calendarIdentifier)
        let masters = try await MainActor.run { try readCalendarMasters(calendarIDs: calendarIDs) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var eventCount = 0
        var recurringCount = 0
        var detachedCount = 0
        var unsupportedAlarmCount = 0
        var timeZones: [String: TimeZone] = [:]
        for item in items {
            try Task.checkCancellation()
            guard let records = masters[item.calendarIdentifier] else {
                throw SourceError.calendarExport("\(item.title): " + (SauviloLocale.french
                    ? "calendrier absent de Calendrier. Activez sa synchronisation et réessayez."
                    : "calendar missing from Calendar. Enable its synchronization and retry."))
            }
            var eventLines: [String] = []
            var emitted = Set<String>()
            var lookupCache: [String: [EKEvent]] = [:]
            let recordsByUID = Dictionary(grouping: records, by: \.uid)
            var calendarZones: [String: TimeZone] = [:]
            for record in records.sorted(by: { ($0.uid, $0.start) < ($1.uid, $1.start) }) {
                try Task.checkCancellation()
                let candidates: [EKEvent]
                if let cached = lookupCache[record.uid] { candidates = cached }
                else {
                    candidates = store.calendarItems(withExternalIdentifier: record.uid).compactMap { $0 as? EKEvent }
                        .filter { $0.calendar.calendarIdentifier == item.calendarIdentifier }
                    lookupCache[record.uid] = candidates
                }
                var event = candidates.min(by: {
                    abs(($0.startDate ?? .distantPast).timeIntervalSince(record.start)) <
                        abs(($1.startDate ?? .distantPast).timeIntervalSince(record.start))
                })
                // A detached edit is an instance, whereas external-identifier lookup returns first occurrences.
                // Resolve each enumerated stored instance around its actual dates; there is no global date window.
                if event == nil || (record.recurrence.isEmpty && event?.hasRecurrenceRules == true) ||
                    abs((event?.startDate ?? .distantPast).timeIntervalSince(record.start)) > 1 {
                    let from = record.start.addingTimeInterval(-1)
                    let until = max(record.start.addingTimeInterval(1), record.end.addingTimeInterval(1))
                    let query = store.predicateForEvents(withStart: from, end: until, calendars: [item])
                    let exact = store.events(matching: query).filter {
                        $0.calendarItemExternalIdentifier == record.uid &&
                        abs(($0.startDate ?? .distantPast).timeIntervalSince(record.start)) < 1
                    }
                    if let match = exact.first { event = match }
                }
                guard let event else {
                    throw SourceError.calendarExport("\(item.title): \(record.uid) — " + (SauviloLocale.french
                        ? "impossible de rapprocher l’événement entre Calendrier et EventKit."
                        : "could not match Calendar and EventKit event data."))
                }
                let recurrenceID = event.isDetached ? event.occurrenceDate : nil
                if event.isDetached && recurrenceID == nil {
                    throw SourceError.calendarExport("\(item.title): \(record.uid) — missing recurrence identity")
                }
                let unique = record.uid + ":" + (recurrenceID.map { String($0.timeIntervalSinceReferenceDate) } ?? "master")
                guard emitted.insert(unique).inserted else {
                    throw SourceError.calendarExport("\(item.title): \(record.uid) — ambiguous duplicate identity")
                }
                let rules = event.isDetached ? [] : try calendarRecurrenceLines(record.recurrence)
                if event.hasRecurrenceRules && !event.isDetached && rules.isEmpty {
                    throw SourceError.calendarExport("\(item.title): \(record.uid) — recurrence unavailable")
                }
                if let zone = event.timeZone, !record.allDay {
                    calendarZones[zone.identifier] = zone
                    timeZones[zone.identifier] = zone
                }
                let masterRecord = recordsByUID[record.uid]?.first(where: { !$0.recurrence.isEmpty })
                let masterEvent = candidates.first(where: { !$0.isDetached && $0.hasRecurrenceRules })
                let recurrenceContext = CalendarDateContext(allDay: masterRecord?.allDay ?? record.allDay,
                    zone: masterEvent?.timeZone ?? event.timeZone)
                eventLines += try calendarEventLines(event, calendarIdentifier: item.calendarIdentifier,
                    instanceKey: unique, originalUID: record.uid, originalStart: record.start, originalEnd: record.end,
                    originalAllDay: record.allDay, recurrenceLines: rules,
                    excludedDates: event.isDetached ? [] : record.excluded, recurrenceID: recurrenceID,
                    recurrenceDateContext: recurrenceContext, sequence: record.sequence, preserveTimeZone: true)
                eventCount += 1
                if !rules.isEmpty { recurringCount += 1 }
                if recurrenceID != nil { detachedCount += 1 }
                unsupportedAlarmCount += (event.alarms ?? []).filter {
                    $0.type != .display || $0.proximity != .none || $0.structuredLocation != nil
                }.count
            }
            var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Sauvilo//Calendar Export//EN",
                         "CALSCALE:GREGORIAN", "X-WR-CALNAME:\(calendarText(item.title))",
                         "X-SAUVILO-RECURRENCE-MODE:MASTERS-AND-EXCEPTIONS"]
            for (_, zone) in calendarZones.sorted(by: { $0.key < $1.key }) { lines += calendarTimeZoneLines(zone) }
            lines += eventLines
            lines.append("END:VCALENDAR")
            let filename = "\(safeComponent(item.title))-\(digest(item.calendarIdentifier).prefix(16)).ics"
            let data = Data((lines.map(foldCalendarLine).joined(separator: "\r\n") + "\r\n").utf8)
            try data.write(to: folder.appendingPathComponent(filename), options: .atomic)
        }
        if !timeZones.isEmpty {
            let zoneFolder = folder.appendingPathComponent("TimeZones", isDirectory: true)
            try FileManager.default.createDirectory(at: zoneFolder, withIntermediateDirectories: true)
            for (id, zone) in timeZones {
                try (zone as NSTimeZone).data.write(to: zoneFolder.appendingPathComponent(safeComponent(id.replacingOccurrences(of: "/", with: "_")) + ".tzif"), options: .atomic)
            }
        }
        let report = """
        Sauvilo — Export Calendrier / Calendar export

        FR
        Calendriers exportés : \(items.count)
        Événements stockés exportés : \(eventCount)
        Séries avec règle de récurrence : \(recurringCount)
        Exceptions modifiées identifiées : \(detachedCount)
        Les événements sont énumérés dans Calendrier sans fenêtre de dates arbitraire.
        Les règles RRULE/RDATE/EXRULE, exclusions EXDATE et identités de série sont conservées quand Calendrier les expose.
        Les dates civiles et heures flottantes restent distinctes des horaires avec fuseau.
        Les fuseaux IANA sont nommés dans l’ICS, avec transitions VTIMEZONE de 1900 à 2100 et données TZif originales dans TimeZones.
        Au-delà de cette période, le lecteur doit utiliser sa base de fuseaux à jour ; les règles de série restent enregistrées sans limite de dates.
        Les alarmes d’affichage sont conservées. Autres alarmes ignorées : \(unsupportedAlarmCount)
        Les participants et organisateurs exposés par EventKit sont enregistrés à titre informatif ; l’export n’envoie aucune invitation.
        Les pièces jointes et attributs privés du fournisseur ne sont pas accessibles par ces API et ne sont pas exportés.
        Les exceptions non exposées par Calendrier/EventKit ne peuvent pas être reconstituées : contrôlez une série modifiée avant de remplacer un calendrier.

        EN
        Calendars exported: \(items.count)
        Stored events exported: \(eventCount)
        Recurring series with rules: \(recurringCount)
        Identified detached edits: \(detachedCount)
        Calendar enumerates stored events without an arbitrary date window.
        RRULE/RDATE/EXRULE, EXDATE exclusions and series identities are preserved where Calendar exposes them.
        Civil dates and floating times remain distinct from zoned instants.
        ICS names IANA zones, includes VTIMEZONE transitions from 1900 through 2100, and stores original TZif data in TimeZones.
        Beyond that period, readers must use their current time-zone database; series rules themselves have no date limit.
        Display alarms are preserved. Other omitted alarms: \(unsupportedAlarmCount)
        EventKit attendees and organizers are stored as informational data; export sends no invitations.
        Attachments and provider-private properties are unavailable through these APIs and are omitted.
        Exceptions not exposed by Calendar/EventKit cannot be reconstructed: validate an edited series before replacing a calendar.
        """
        try Data(report.utf8).write(to: folder.appendingPathComponent("Calendar Export - README.txt"), options: .atomic)
    }

    @MainActor
    private static func readCalendarMasters(calendarIDs: [String]) throws -> [String: [CalendarMaster]] {
        if calendarIDs.isEmpty { return [:] }
        let source = calendarAutomationScript(calendarIDs: calendarIDs)
        guard let script = NSAppleScript(source: source) else {
            throw SourceError.calendarExport("Calendar automation could not be prepared")
        }
        var error: NSDictionary?
        let descriptor = script.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            let text = error[NSAppleScript.errorMessage] as? String ?? "Calendar automation unavailable"
            if code == -1743 {
                throw SourceError.calendarExport(SauviloLocale.french
                    ? "Autorisez Sauvilo à lire Calendrier dans Réglages Système > Confidentialité et sécurité > Automatisation."
                    : "Allow Sauvilo to read Calendar in System Settings > Privacy & Security > Automation.")
            }
            let range = error[NSAppleScript.errorRange].map { String(describing: $0) } ?? "unknown"
            throw SourceError.calendarExport("[\(code)] \(text) (script UTF-16 range \(range))")
        }
        var result: [String: [CalendarMaster]] = [:]
        for index in 1...max(1, descriptor.numberOfItems) where index <= descriptor.numberOfItems {
            guard let row = descriptor.atIndex(index), row.numberOfItems == 2,
                  let id = row.atIndex(1)?.stringValue, calendarIDs.contains(id),
                  let events = row.atIndex(2), result[id] == nil else {
                throw SourceError.calendarExport("Malformed Calendar response")
            }
            var records: [CalendarMaster] = []
            for eventIndex in 1...max(1, events.numberOfItems) where eventIndex <= events.numberOfItems {
                guard let event = events.atIndex(eventIndex), event.numberOfItems == 7,
                      let uid = event.atIndex(1)?.stringValue, !uid.isEmpty,
                      let rule = event.atIndex(2)?.stringValue,
                      let dates = event.atIndex(3),
                      let start = event.atIndex(4)?.dateValue, let end = event.atIndex(5)?.dateValue,
                      start.timeIntervalSinceReferenceDate.isFinite, end.timeIntervalSinceReferenceDate.isFinite,
                      end >= start else { throw SourceError.calendarExport("Malformed Calendar event") }
                var excluded: [Date] = []
                for dateIndex in 1...max(1, dates.numberOfItems) where dateIndex <= dates.numberOfItems {
                    guard let date = dates.atIndex(dateIndex)?.dateValue, date.timeIntervalSinceReferenceDate.isFinite
                    else { throw SourceError.calendarExport("Malformed Calendar exception") }
                    excluded.append(date)
                }
                records.append(CalendarMaster(uid: uid, recurrence: rule, excluded: excluded,
                    start: start, end: end, allDay: event.atIndex(6)?.booleanValue ?? false,
                    sequence: Int(event.atIndex(7)?.int32Value ?? 0)))
            }
            result[id] = records
        }
        return result
    }

    static func calendarAutomationScript(calendarIDs: [String]) -> String {
        func literal(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let ids = "{" + calendarIDs.map(literal).joined(separator: ",") + "}"
        return """
        set wantedIDs to \(ids)
        set output to {}
        set currentStage to "calendar lookup"
        try
            with timeout of 3600 seconds
                tell application id "com.apple.iCal"
                    repeat with requestedID in wantedIDs
                        set sourceID to contents of requestedID
                        set currentStage to "calendar lookup " & sourceID
                        -- Calendar's declared calendarIdentifier getter is unreliable on modern macOS.
                        -- Resolve the opaque identifier directly without reading another account's events.
                        set sourceCalendar to calendar id sourceID
                        if not (exists sourceCalendar) then error "Selected calendar is unavailable" number -1728
                        set exportedEvents to {}
                        try
                            set currentStage to "bulk uid " & sourceID
                            set allUIDs to uid of every event of sourceCalendar
                            set currentStage to "bulk recurrence " & sourceID
                            set allRules to recurrence of every event of sourceCalendar
                            set currentStage to "bulk exclusions " & sourceID
                            set allExclusions to excluded dates of every event of sourceCalendar
                            set currentStage to "bulk starts " & sourceID
                            set allStarts to start date of every event of sourceCalendar
                            set currentStage to "bulk ends " & sourceID
                            set allEnds to end date of every event of sourceCalendar
                            set currentStage to "bulk all-day " & sourceID
                            set allDayFlags to allday event of every event of sourceCalendar
                            set currentStage to "bulk sequence " & sourceID
                            set allSequences to sequence of every event of sourceCalendar
                            set currentStage to "bulk rows " & sourceID
                            repeat with eventIndex from 1 to count of allUIDs
                                set eventRule to item eventIndex of allRules
                                if eventRule is missing value then set eventRule to ""
                                set excludedDates to item eventIndex of allExclusions
                                if excludedDates is missing value then set excludedDates to {}
                                set end of exportedEvents to {item eventIndex of allUIDs, eventRule, excludedDates, item eventIndex of allStarts, item eventIndex of allEnds, item eventIndex of allDayFlags, item eventIndex of allSequences}
                            end repeat
                        on error
                            -- Calendar has shipped handlers that support individual objects but not bulk properties.
                            -- Retry the same complete collection; never substitute a bounded date query or skip a row.
                            set exportedEvents to {}
                            set currentStage to "event enumeration " & sourceID
                            set sourceEvents to every event of sourceCalendar
                            set eventIndex to 0
                            repeat with sourceEvent in sourceEvents
                                set eventIndex to eventIndex + 1
                                set eventContext to sourceID & " / event " & eventIndex
                                set currentStage to "uid " & eventContext
                                set eventUID to uid of sourceEvent
                                set currentStage to "recurrence " & eventContext
                                set eventRule to recurrence of sourceEvent
                                if eventRule is missing value then set eventRule to ""
                                set currentStage to "exclusions " & eventContext
                                set excludedDates to excluded dates of sourceEvent
                                if excludedDates is missing value then set excludedDates to {}
                                set currentStage to "start " & eventContext
                                set eventStart to start date of sourceEvent
                                set currentStage to "end " & eventContext
                                set eventEnd to end date of sourceEvent
                                set currentStage to "all-day " & eventContext
                                set eventAllDay to allday event of sourceEvent
                                set currentStage to "sequence " & eventContext
                                set eventSequence to sequence of sourceEvent
                                set end of exportedEvents to {eventUID, eventRule, excludedDates, eventStart, eventEnd, eventAllDay, eventSequence}
                            end repeat
                        end try
                        set end of output to {sourceID, exportedEvents}
                    end repeat
                end tell
            end timeout
        on error failureMessage number failureNumber
            error "Sauvilo Calendar / " & currentStage & " / " & failureMessage number failureNumber
        end try
        return output
        """
    }

    /// Accept only RFC recurrence properties, never arbitrary injected component or event lines.
    static func calendarRecurrenceLines(_ source: String) throws -> [String] {
        let unfolded = source.replacingOccurrences(of: "\r\n ", with: "").replacingOccurrences(of: "\r\n\t", with: "")
        var output: [String] = []
        for raw in unfolded.components(separatedBy: .newlines) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            let line = value.uppercased().hasPrefix("FREQ=") ? "RRULE:" + value : value
            let name = line.prefix { $0 != ":" && $0 != ";" }.uppercased()
            guard ["RRULE", "EXRULE", "RDATE", "EXDATE"].contains(name), line.contains(":"),
                  !line.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw SourceError.calendarExport("Unsupported recurrence representation")
            }
            if name == "RRULE" || name == "EXRULE" {
                let rule = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)[1].uppercased()
                let parts = rule.split(separator: ";", omittingEmptySubsequences: false)
                var fields: [String: String] = [:]
                for part in parts {
                    let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    guard pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty,
                          pair[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }),
                          pair[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ",+-".contains($0)) }),
                          fields[String(pair[0])] == nil else {
                        throw SourceError.calendarExport("Malformed recurrence rule")
                    }
                    fields[String(pair[0])] = String(pair[1])
                }
                guard let frequency = fields["FREQ"],
                      ["SECONDLY", "MINUTELY", "HOURLY", "DAILY", "WEEKLY", "MONTHLY", "YEARLY"].contains(frequency),
                      fields["COUNT"] == nil || fields["UNTIL"] == nil else {
                    throw SourceError.calendarExport("Recurrence frequency/end unavailable")
                }
            }
            output.append(line)
        }
        return output
    }

    /// Embeds historical/future transition instants, preserving IANA TZIDs and their original TZif sidecars.
    static func calendarTimeZoneLines(_ zone: TimeZone) -> [String] {
        let utc = TimeZone(secondsFromGMT: 0)!
        let parser = dateFormatter(format: "yyyyMMdd", timeZone: utc)
        let begin = parser.date(from: "19000101")!
        let end = parser.date(from: "21010101")!
        let local = dateFormatter(format: "yyyyMMdd'T'HHmmss", timeZone: utc)
        func offset(_ seconds: Int) -> String {
            let value = abs(seconds)
            return String(format: "%@%02d%02d%02d", seconds < 0 ? "-" : "+", value / 3600, (value / 60) % 60, value % 60)
        }
        var lines = ["BEGIN:VTIMEZONE", "TZID:\(calendarText(zone.identifier))", "X-LIC-LOCATION:\(calendarText(zone.identifier))"]
        var cursor = begin
        var previous = zone.secondsFromGMT(for: begin)
        // A baseline also makes fixed-offset zones self-contained.
        lines += ["BEGIN:STANDARD", "DTSTART:19000101T000000", "TZOFFSETFROM:\(offset(previous))", "TZOFFSETTO:\(offset(previous))", "END:STANDARD"]
        for _ in 0..<2000 {
            guard let transition = zone.nextDaylightSavingTimeTransition(after: cursor), transition < end else { break }
            let next = zone.secondsFromGMT(for: transition.addingTimeInterval(1))
            let kind = zone.isDaylightSavingTime(for: transition.addingTimeInterval(1)) ? "DAYLIGHT" : "STANDARD"
            let wallTime = transition.addingTimeInterval(TimeInterval(previous))
            lines += ["BEGIN:\(kind)", "DTSTART:\(local.string(from: wallTime))", "TZOFFSETFROM:\(offset(previous))", "TZOFFSETTO:\(offset(next))", "END:\(kind)"]
            cursor = transition.addingTimeInterval(1)
            previous = next
        }
        lines.append("END:VTIMEZONE")
        return lines
    }

    /// Serializes either a master/exception from the complete export, or an independent occurrence for legacy callers.
    static func calendarEventLines(_ event: EKEvent, calendarIdentifier: String, instanceKey: String,
                                   defaultTimeZone: TimeZone = .current,
                                   originalUID: String? = nil, originalStart: Date? = nil, originalEnd: Date? = nil,
                                   originalAllDay: Bool? = nil, recurrenceLines: [String] = [], excludedDates: [Date] = [],
                                   recurrenceID: Date? = nil, recurrenceDateContext: CalendarDateContext? = nil,
                                   sequence: Int? = nil, preserveTimeZone: Bool = false) throws -> [String] {
        guard let start = originalStart ?? event.startDate, start.timeIntervalSinceReferenceDate.isFinite,
              (originalEnd ?? event.endDate)?.timeIntervalSinceReferenceDate.isFinite != false else {
            throw SourceError.invalidCalendarDates(event.title ?? "")
        }
        let end = originalEnd ?? event.endDate ?? start
        let allDay = originalAllDay ?? event.isAllDay
        guard end >= start else { throw SourceError.invalidCalendarDates(event.title ?? "") }
        let utc = dateFormatter(format: "yyyyMMdd'T'HHmmss'Z'", timeZone: TimeZone(secondsFromGMT: 0)!)
        let uid = originalUID.map(calendarText) ?? "\(digest("\(calendarIdentifier):\(instanceKey)"))@sillage.local"
        var lines = ["BEGIN:VEVENT",
                     "UID:\(uid)",
                     "DTSTAMP:\(utc.string(from: event.lastModifiedDate ?? event.creationDate ?? start))"]
        if let created = event.creationDate { lines.append("CREATED:\(utc.string(from: created))") }
        if let modified = event.lastModifiedDate { lines.append("LAST-MODIFIED:\(utc.string(from: modified))") }
        if allDay {
            // EventKit returns civil all-day dates in the default time zone, regardless of its timeZone property.
            let dateOnly = dateFormatter(format: "yyyyMMdd", timeZone: defaultTimeZone)
            var civilCalendar = Calendar(identifier: .gregorian)
            civilCalendar.timeZone = defaultTimeZone
            let startDay = civilCalendar.startOfDay(for: start)
            let endDay = civilCalendar.startOfDay(for: end)
            let exclusiveEnd = endDay > startDay ? endDay : civilCalendar.date(byAdding: .day, value: 1, to: startDay)!
            lines.append("DTSTART;VALUE=DATE:\(dateOnly.string(from: startDay))")
            lines.append("DTEND;VALUE=DATE:\(dateOnly.string(from: exclusiveEnd))")
        } else if let zone = event.timeZone {
            if preserveTimeZone {
                let zoned = dateFormatter(format: "yyyyMMdd'T'HHmmss", timeZone: zone)
                let identifier = calendarParameter(zone.identifier)
                lines.append("DTSTART;TZID=\(identifier):\(zoned.string(from: start))")
                if end > start { lines.append("DTEND;TZID=\(identifier):\(zoned.string(from: end))") }
            } else {
                lines.append("DTSTART:\(utc.string(from: start))")
                if end > start { lines.append("DTEND:\(utc.string(from: end))") }
            }
            lines.append("X-SAUVILO-ORIGINAL-TZID:\(calendarText(zone.identifier))")
        } else {
            // A floating event must not acquire a Z suffix or TZID during export.
            let floating = dateFormatter(format: "yyyyMMdd'T'HHmmss", timeZone: defaultTimeZone)
            lines.append("DTSTART:\(floating.string(from: start))")
            if end > start { lines.append("DTEND:\(floating.string(from: end))") }
        }
        if let value = event.title { lines.append("SUMMARY:\(calendarText(value))") }
        if let value = event.notes { lines.append("DESCRIPTION:\(calendarText(value))") }
        if let value = event.location { lines.append("LOCATION:\(calendarText(value))") }
        if let value = event.url, !value.absoluteString.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }) { lines.append("URL:\(value.absoluteString)") }
        if event.status == .canceled { lines.append("STATUS:CANCELLED") }
        if event.status == .tentative { lines.append("STATUS:TENTATIVE") }
        if event.status == .confirmed { lines.append("STATUS:CONFIRMED") }
        if event.availability == .free { lines.append("TRANSP:TRANSPARENT") }
        if [.busy, .tentative, .unavailable].contains(event.availability) { lines.append("TRANSP:OPAQUE") }
        if let sequence { lines.append("SEQUENCE:\(max(0, sequence))") }
        if let recurrenceID {
            lines.append(calendarDateProperty("RECURRENCE-ID", date: recurrenceID,
                allDay: recurrenceDateContext?.allDay ?? allDay,
                zone: recurrenceDateContext.map(\.zone) ?? event.timeZone, defaultTimeZone: defaultTimeZone))
        }
        lines += recurrenceLines
        if !excludedDates.isEmpty {
            for date in Set(excludedDates).sorted() {
                lines.append(calendarDateProperty("EXDATE", date: date, allDay: allDay,
                    zone: event.timeZone, defaultTimeZone: defaultTimeZone))
            }
        }
        if originalUID == nil && (event.hasRecurrenceRules || event.isDetached) {
            lines.append("X-SAUVILO-EXPANDED-OCCURRENCE:TRUE")
        }
        if originalUID != nil {
            if let organizer = event.organizer { lines.append(calendarParticipant(organizer, organizer: true)) }
            for attendee in event.attendees ?? [] { lines.append(calendarParticipant(attendee, organizer: false)) }
        }
        for alarm in event.alarms ?? [] where alarm.type == .display &&
            alarm.proximity == .none && alarm.structuredLocation == nil {
            let trigger: String
            if let absolute = alarm.absoluteDate, absolute.timeIntervalSinceReferenceDate.isFinite {
                trigger = "TRIGGER;VALUE=DATE-TIME:\(utc.string(from: absolute))"
            } else {
                let offset = alarm.relativeOffset.rounded()
                guard offset.isFinite, abs(offset) < Double(Int64.max) else { continue }
                let seconds = Int64(offset)
                trigger = "TRIGGER:\(seconds < 0 ? "-" : "")PT\(seconds.magnitude)S"
            }
            lines += ["BEGIN:VALARM", "ACTION:DISPLAY", trigger,
                      "DESCRIPTION:\(calendarText(event.title ?? (SauviloLocale.french ? "Rappel" : "Reminder")))",
                      "END:VALARM"]
        }
        lines.append("END:VEVENT")
        return lines
    }

    private static func calendarDateProperty(_ name: String, date: Date, allDay: Bool,
                                             zone: TimeZone?, defaultTimeZone: TimeZone) -> String {
        if allDay {
            return "\(name);VALUE=DATE:" + dateFormatter(format: "yyyyMMdd", timeZone: defaultTimeZone).string(from: date)
        }
        let formatter = dateFormatter(format: "yyyyMMdd'T'HHmmss", timeZone: zone ?? defaultTimeZone)
        return name + (zone.map { ";TZID=" + calendarParameter($0.identifier) } ?? "") + ":" + formatter.string(from: date)
    }

    private static func calendarParameter(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "^", with: "^^").replacingOccurrences(of: "\"", with: "^'")
            .replacingOccurrences(of: "\r\n", with: "^n").replacingOccurrences(of: "\n", with: "^n").replacingOccurrences(of: "\r", with: "^n")
        return "\"" + String(String.UnicodeScalarView(escaped.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })) + "\""
    }

    private static func calendarParticipant(_ participant: EKParticipant, organizer: Bool) -> String {
        var line = organizer ? "ORGANIZER" : "ATTENDEE"
        if let name = participant.name, !name.isEmpty { line += ";CN=" + calendarParameter(name) }
        if !organizer {
            let roles: [EKParticipantRole: String] = [.required: "REQ-PARTICIPANT", .optional: "OPT-PARTICIPANT", .chair: "CHAIR", .nonParticipant: "NON-PARTICIPANT"]
            let states: [EKParticipantStatus: String] = [.unknown: "NEEDS-ACTION", .pending: "NEEDS-ACTION", .accepted: "ACCEPTED", .declined: "DECLINED", .tentative: "TENTATIVE", .delegated: "DELEGATED", .completed: "COMPLETED", .inProcess: "IN-PROCESS"]
            let types: [EKParticipantType: String] = [.person: "INDIVIDUAL", .room: "ROOM", .resource: "RESOURCE", .group: "GROUP"]
            if let role = roles[participant.participantRole] { line += ";ROLE=" + role }
            if let state = states[participant.participantStatus] { line += ";PARTSTAT=" + state }
            if let type = types[participant.participantType] { line += ";CUTYPE=" + type }
        }
        let url = participant.url.absoluteString
        let clean = String(String.UnicodeScalarView(url.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        }))
        return line + ":" + clean
    }

    private static func isICloudName(_ name: String) -> Bool {
        // Public Contacts and EventKit expose the protocol and display name, without a provider ID.
        name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("iCloud") == .orderedSame
    }

    private static func dateFormatter(format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    static func calendarText(_ value: String) -> String {
        let safe = String(String.UnicodeScalarView(value.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) || "\t\r\n".unicodeScalars.contains($0)
        }))
        return safe.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
    }

    static func foldCalendarLine(_ value: String) -> String {
        var output = ""
        var bytes = 0
        for scalar in value.unicodeScalars {
            if bytes + scalar.utf8.count > 75 {
                output += "\r\n "
                bytes = 1
            }
            output.unicodeScalars.append(scalar)
            bytes += scalar.utf8.count
        }
        return output
    }

    private static func safeComponent(_ value: String) -> String {
        let cleaned = value.unicodeScalars.map { scalar -> String in
            if CharacterSet.controlCharacters.contains(scalar) || "/:\\".unicodeScalars.contains(scalar) { return "_" }
            return String(scalar)
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard !cleaned.isEmpty else { return "Item" }
        var safe = ""
        for character in cleaned {
            if safe.utf8.count + String(character).utf8.count > 180 { break }
            safe.append(character)
        }
        return safe.isEmpty ? "Item" : safe
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func fileDigest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
