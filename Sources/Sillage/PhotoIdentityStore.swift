import Darwin
import Foundation

struct PhotoIdentityInput: Equatable {
    var localIdentifier: String
    var cloudIdentifier: String?

    init(localIdentifier: String, cloudIdentifier: String? = nil) {
        self.localIdentifier = localIdentifier
        self.cloudIdentifier = cloudIdentifier
    }
}

struct PhotoIdentityAlias: Codable, Hashable {
    var scope: String
    var identifier: String
}

struct PhotoIdentityRecord: Codable, Equatable {
    var id: UUID
    var localAliases: [PhotoIdentityAlias]
    var cloudAliases: [PhotoIdentityAlias]

    init(id: UUID = UUID(), localAliases: [PhotoIdentityAlias] = [], cloudAliases: [PhotoIdentityAlias] = []) {
        self.id = id
        self.localAliases = localAliases
        self.cloudAliases = cloudAliases
    }

    var localIdentifiers: [String] { localAliases.map(\.identifier) }
    var cloudIdentifiers: [String] { cloudAliases.map(\.identifier) }
}

/// Assigns an application-owned identity once and keeps provider identifiers as scoped aliases.
/// The registry belongs in its own app-private directory because that directory receives mode 0700.
enum PhotoIdentityStore {
    enum StoreError: LocalizedError {
        case invalidPath
        case invalidScope
        case invalidRegistry
        case ambiguousIdentity
        case io(Int32)

        var errorDescription: String? {
            switch self {
            case .invalidPath: "Invalid photo identity registry path."
            case .invalidScope: "Photo identity scope or identifier is missing."
            case .invalidRegistry: "The photo identity registry is unreadable or has an unsupported format."
            case .ambiguousIdentity: "Several photo identities match the same provider identifier."
            case .io(let code): "Photo identity registry I/O failed (\(code))."
            }
        }
    }

    private struct Registry: Codable {
        var schemaVersion = 1
        var libraryScope = UUID().uuidString
        var records: [PhotoIdentityRecord] = []
    }

    /// Returns the persistent namespace for identifiers local to this installation/library selection.
    static func localLibraryScope(registryURL: URL) throws -> String {
        try locked(registryURL) { directory, name in
            var registry = try read(directory: directory, name: name) ?? Registry()
            registry.records = try normalized(registry.records)
            try save(registry, directory: directory, name: name)
            return registry.libraryScope
        }
    }

    /// Resolves a batch atomically. Cloud aliases are used only when a caller supplies their account scope.
    static func resolve(
        _ inputs: [PhotoIdentityInput],
        registryURL: URL,
        localScope: String,
        cloudScope: String? = nil,
        recovered: [PhotoIdentityRecord] = []
    ) throws -> [String: PhotoIdentityRecord] {
        guard valid(localScope), cloudScope.map(valid) ?? true,
              inputs.allSatisfy({ valid($0.localIdentifier) && ($0.cloudIdentifier.map(valid) ?? true) })
        else { throw StoreError.invalidScope }

        return try locked(registryURL) { directory, name in
            var registry = try read(directory: directory, name: name) ?? Registry()
            registry.records = try normalized(registry.records + recovered)
            var records = Dictionary(uniqueKeysWithValues: registry.records.map { ($0.id, $0) })
            var localIndex = try index(registry.records, aliases: \.localAliases)
            var cloudIndex = try index(registry.records, aliases: \.cloudAliases)
            var seenInputs: [String: String?] = [:]
            var seenCloud: [PhotoIdentityAlias: String] = [:]
            var resolved: [String: UUID] = [:]

            for input in inputs {
                if let prior = seenInputs[input.localIdentifier] {
                    guard prior == input.cloudIdentifier else { throw StoreError.ambiguousIdentity }
                }
                seenInputs[input.localIdentifier] = .some(input.cloudIdentifier)

                let localAlias = PhotoIdentityAlias(scope: localScope, identifier: input.localIdentifier)
                let cloudAlias = cloudScope.flatMap { scope in
                    input.cloudIdentifier.map { PhotoIdentityAlias(scope: scope, identifier: $0) }
                }
                if let cloudAlias {
                    if let local = seenCloud[cloudAlias], local != input.localIdentifier {
                        // PhotoKit can return ambiguous mappings. Keep them explicit for caller resolution.
                        throw StoreError.ambiguousIdentity
                    }
                    seenCloud[cloudAlias] = input.localIdentifier
                }

                let localID = localIndex[localAlias]
                let cloudID = cloudAlias.flatMap { cloudIndex[$0] }
                if let localID, let cloudID, localID != cloudID { throw StoreError.ambiguousIdentity }

                let id: UUID
                if let existing = localID ?? cloudID { id = existing }
                else {
                    var candidate = UUID()
                    while records[candidate] != nil { candidate = UUID() }
                    id = candidate
                }

                var record = records[id] ?? PhotoIdentityRecord(id: id)
                if !record.localAliases.contains(localAlias) { record.localAliases.append(localAlias) }
                localIndex[localAlias] = id
                if let cloudAlias {
                    if !record.cloudAliases.contains(cloudAlias) { record.cloudAliases.append(cloudAlias) }
                    cloudIndex[cloudAlias] = id
                }
                records[id] = record
                resolved[input.localIdentifier] = id
            }

            registry.records = try normalized(Array(records.values))
            try save(registry, directory: directory, name: name)
            return resolved.reduce(into: [:]) { result, pair in result[pair.key] = records[pair.value] }
        }
    }

    private static func valid(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.contains("\0")
    }

    private static func normalized(_ input: [PhotoIdentityRecord]) throws -> [PhotoIdentityRecord] {
        var records: [UUID: PhotoIdentityRecord] = [:]
        for record in input {
            let aliases = record.localAliases + record.cloudAliases
            guard aliases.allSatisfy({ valid($0.scope) && valid($0.identifier) }) else { throw StoreError.invalidRegistry }
            var combined = records[record.id] ?? PhotoIdentityRecord(id: record.id)
            combined.localAliases = sortedAliases(combined.localAliases + record.localAliases)
            combined.cloudAliases = sortedAliases(combined.cloudAliases + record.cloudAliases)
            records[record.id] = combined
        }
        let sorted = records.values.sorted { $0.id.uuidString < $1.id.uuidString }
        _ = try index(sorted, aliases: \.localAliases)
        _ = try index(sorted, aliases: \.cloudAliases)
        return sorted
    }

    private static func sortedAliases(_ aliases: [PhotoIdentityAlias]) -> [PhotoIdentityAlias] {
        Set(aliases).sorted {
            $0.scope == $1.scope ? $0.identifier < $1.identifier : $0.scope < $1.scope
        }
    }

    private static func index(
        _ records: [PhotoIdentityRecord],
        aliases: KeyPath<PhotoIdentityRecord, [PhotoIdentityAlias]>
    ) throws -> [PhotoIdentityAlias: UUID] {
        var result: [PhotoIdentityAlias: UUID] = [:]
        for record in records {
            for alias in record[keyPath: aliases] {
                if let prior = result[alias], prior != record.id { throw StoreError.ambiguousIdentity }
                result[alias] = record.id
            }
        }
        return result
    }

    private static func locked<Value>(_ registryURL: URL, operation: (Int32, String) throws -> Value) throws -> Value {
        guard registryURL.isFileURL, !registryURL.path.contains("\0"),
              !registryURL.lastPathComponent.isEmpty,
              registryURL.lastPathComponent != ".", registryURL.lastPathComponent != ".."
        else { throw StoreError.invalidPath }

        let parent = registryURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let directory = Darwin.open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw StoreError.io(errno) }
        defer { Darwin.close(directory) }
        var directoryInfo = stat()
        guard fstat(directory, &directoryInfo) == 0 else { throw StoreError.io(errno) }
        guard directoryInfo.st_uid == getuid(), directoryInfo.st_mode & S_IFMT == S_IFDIR else {
            throw StoreError.invalidPath
        }
        guard fchmod(directory, 0o700) == 0 else { throw StoreError.io(errno) }

        let name = registryURL.lastPathComponent
        let lock = openat(directory, name + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw StoreError.io(errno) }
        defer { Darwin.close(lock) }
        try validateFile(lock)
        guard fchmod(lock, 0o600) == 0 else { throw StoreError.io(errno) }
        while flock(lock, LOCK_EX) != 0 {
            if errno != EINTR { throw StoreError.io(errno) }
        }
        defer { flock(lock, LOCK_UN) }
        return try operation(directory, name)
    }

    private static func validateFile(_ descriptor: Int32) throws {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw StoreError.io(errno) }
        guard info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw StoreError.invalidPath
        }
    }

    private static func read(directory: Int32, name: String) throws -> Registry? {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if descriptor < 0 {
            if errno == ENOENT { return nil }
            throw StoreError.io(errno)
        }
        defer { Darwin.close(descriptor) }
        try validateFile(descriptor)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        guard let data = try handle.readToEnd(), !data.isEmpty else { throw StoreError.invalidRegistry }
        guard let registry = try? JSONDecoder().decode(Registry.self, from: data),
              registry.schemaVersion == 1, UUID(uuidString: registry.libraryScope) != nil else {
            throw StoreError.invalidRegistry
        }
        return registry
    }

    private static func save(_ registry: Registry, directory: Int32, name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(registry)
        let temporary = "." + name + "." + UUID().uuidString
        let descriptor = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw StoreError.io(errno) }
        defer {
            Darwin.close(descriptor)
            unlinkat(directory, temporary, 0)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        try handle.write(contentsOf: data)
        guard fsync(descriptor) == 0 else { throw StoreError.io(errno) }
        guard renameat(directory, temporary, directory, name) == 0 else { throw StoreError.io(errno) }
        if fsync(directory) != 0 && errno != EINVAL && errno != ENOTSUP { throw StoreError.io(errno) }
    }
}
