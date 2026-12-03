import AppKit
import CryptoKit
import Foundation
import Network
import Security

enum CloudProviders {
    enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
        case amazonS3, googleDrive
    }

    struct Configuration: Codable, Hashable, Sendable {
        var kind: Kind
        var location: String
        var region: String = "eu-west-3"
        var prefix: String = ""
        var credentialID: String = UUID().uuidString
        var endpoint: String?
        var pathStyle: Bool?
        var bandwidthBytesPerSecond: Int64?
    }

    struct Credentials: Codable, Hashable, Sendable {
        var accessKey = ""
        var secretKey = ""
        var sessionToken = ""
        var accessToken = ""
        var refreshToken = ""
        var clientID = ""
        var clientSecret = ""
    }

    private static let keychainService = "com.sauvilo.backup.cloud"

    static func saveCredentials(_ credentials: Credentials, for configuration: Configuration) throws {
        let data = try JSONEncoder().encode(credentials)
        let query = keychainQuery(for: configuration)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CloudError.keychain(status) }
    }

    static func loadCredentials(for configuration: Configuration) throws -> Credentials {
        var query = keychainQuery(for: configuration)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { throw CloudError.missingCredentials }
        guard status == errSecSuccess, let data = result as? Data else { throw CloudError.keychain(status) }
        return try JSONDecoder().decode(Credentials.self, from: data)
    }

    static func removeCredentials(for configuration: Configuration) throws {
        let status = SecItemDelete(keychainQuery(for: configuration) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CloudError.keychain(status) }
    }

    private static func keychainQuery(for configuration: Configuration) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: keychainService,
            kSecAttrAccount: configuration.credentialID
        ]
    }

    static func validate(_ configuration: Configuration) async throws {
        try await validate(configuration, credentials: loadCredentials(for: configuration))
    }

    static func validate(_ configuration: Configuration, credentials: Credentials, forWriting: Bool = false) async throws {
        switch configuration.kind {
        case .amazonS3:
            let client = try S3(configuration, credentials: credentials)
            _ = try await client.list(continuation: nil, limit: 1)
        case .googleDrive:
            var checkedConfiguration = configuration
            if forWriting {
                let prefix = configuration.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !prefix.isEmpty { _ = try pathComponents(prefix) }
                checkedConfiguration.prefix = ""
            }
            let token = try await googleTokens.accessToken(for: configuration.credentialID, credentials: credentials)
            let client = try GoogleDrive(checkedConfiguration, token: token)
            _ = try await client.baseDirectory(create: false, requireWritePermission: forWriting)
        }
    }

    static func download(
        _ configuration: Configuration,
        into folder: URL,
        progress: @escaping (String) -> Void
    ) async throws -> [String] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        switch configuration.kind {
        case .amazonS3:
            let client = try S3(configuration, credentials: loadCredentials(for: configuration))
            var continuation: String?
            var issues: [String] = []
            var allocatedPaths: [String: String] = [:]
            var visitedCursors = Set<String>()
            repeat {
                try Task.checkCancellation()
                let page = try await client.list(continuation: continuation)
                for object in page.objects {
                    try Task.checkCancellation()
                    let relative = String(object.key.dropFirst(client.directoryPrefix.count))
                    if object.key.hasSuffix("/") && object.size == 0 { continue }
                    progress(relative)
                    do {
                        var exactPath = ""
                        for part in try pathComponents(relative) {
                            exactPath += "/" + part
                            let folded = exactPath.precomposedStringWithCanonicalMapping.lowercased()
                            if let earlier = allocatedPaths[folded], earlier.utf8.elementsEqual(exactPath.utf8) == false {
                                throw CloudError.invalidPath
                            }
                            allocatedPaths[folded] = exactPath
                        }
                        let target = try localURL(in: folder, relative: relative)
                        try await client.get(key: object.key, to: target, expectedSize: object.size, etag: object.etag)
                        if let modified = object.modified {
                            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
                        }
                    } catch {
                        try Task.checkCancellation()
                        issues.append("\(relative): \(error.localizedDescription)")
                    }
                }
                continuation = page.continuation
                if let continuation, !visitedCursors.insert(continuation).inserted {
                    throw CloudError.invalidResponse
                }
            } while continuation != nil
            return issues
        case .googleDrive:
            let client = try await driveClient(configuration)
            let id = try await client.baseDirectory(create: false)
            return try await client.downloadDirectory(id, into: folder, relative: "", progress: progress)
        }
    }

    static func publish(
        _ configuration: Configuration,
        from folder: URL,
        progress: @escaping (String) -> Void
    ) async throws -> [String] {
        switch configuration.kind {
        case .amazonS3:
            let client = try S3(configuration, credentials: loadCredentials(for: configuration))
            let files = try localFiles(in: folder)
            var issues: [String] = []
            for (relative, source) in files {
                try Task.checkCancellation()
                if isCatalogPath(relative) && !issues.isEmpty { continue }
                progress(relative)
                do {
                    try await client.put(source, key: client.directoryPrefix + relative)
                } catch {
                    try Task.checkCancellation()
                    issues.append("\(relative): \(error.localizedDescription)")
                }
            }
            return issues
        case .googleDrive:
            let client = try await driveClient(configuration)
            let id = try await client.baseDirectory(create: true)
            return try await client.publishDirectory(folder, to: id, relative: "", progress: progress)
        }
    }

    static func fetchFile(_ configuration: Configuration, relativePath: String, to url: URL) async throws {
        let parts = try pathComponents(relativePath)
        switch configuration.kind {
        case .amazonS3:
            let client = try S3(configuration, credentials: loadCredentials(for: configuration))
            try await client.get(key: client.directoryPrefix + parts.joined(separator: "/"), to: url)
        case .googleDrive:
            let client = try await driveClient(configuration)
            var parent = try await client.baseDirectory(create: false)
            for part in parts.dropLast() {
                guard let directory = try await client.find(part, parent: parent, directory: true) else {
                    throw CloudError.missingItem
                }
                parent = directory.id
            }
            guard let name = parts.last,
                  let item = try await client.find(name, parent: parent, directory: false) else {
                throw CloudError.missingItem
            }
            try await client.get(item, to: url)
        }
    }

    static func fileSize(_ configuration: Configuration, relativePath: String) async throws -> Int64 {
        let parts = try pathComponents(relativePath)
        switch configuration.kind {
        case .amazonS3:
            let client = try S3(configuration, credentials: loadCredentials(for: configuration))
            return try await client.metadata(key: client.directoryPrefix + parts.joined(separator: "/")).size
        case .googleDrive:
            let client = try await driveClient(configuration)
            let item = try await client.resolve(parts)
            guard let size = item.size.flatMap(Int64.init), size >= 0 else { throw CloudError.invalidResponse }
            return size
        }
    }

    /// Copies a managed archive object without removing its source. The caller deletes only after verification.
    static func copyFile(
        _ configuration: Configuration, fromRelativePath source: String, toRelativePath target: String
    ) async throws {
        let sourceParts = try pathComponents(source)
        let targetParts = try pathComponents(target)
        for parts in [sourceParts, targetParts] {
            guard parts.count >= 3, parts[0] == "Sauvilo", ["Versions", "Catalog", "Trash"].contains(parts[1]) else {
                throw CloudError.invalidPath
            }
        }
        guard source != target else { return }
        switch configuration.kind {
        case .amazonS3:
            let client = try S3(configuration, credentials: loadCredentials(for: configuration))
            try await client.copy(from: client.directoryPrefix + source, to: client.directoryPrefix + target)
        case .googleDrive:
            let client = try await driveClient(configuration)
            let item = try await client.resolve(sourceParts)
            var parent = try await client.baseDirectory(create: true)
            for part in targetParts.dropLast() { parent = try await client.directory(part, parent: parent) }
            guard let name = targetParts.last else { throw CloudError.invalidPath }
            try await client.copy(item, name: name, parent: parent)
        }
    }

    private static func pathComponents(_ path: String) throws -> [String] {
        let parts = path.components(separatedBy: "/")
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            throw CloudError.invalidPath
        }
        return parts
    }

    private static func localURL(in root: URL, relative: String) throws -> URL {
        let parts = try pathComponents(relative)
        var url = root
        for part in parts {
            url.appendPathComponent(part)
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw CloudError.invalidPath
            }
        }
        return url
    }

    private static func isCatalogPath(_ path: String) -> Bool {
        path == "Sauvilo/Catalog" || path.hasPrefix("Sauvilo/Catalog/")
    }

    private static func localFiles(in root: URL) throws -> [(String, URL)] {
        var files: [(String, URL)] = []
        try readLocalFiles(in: root, relative: "", into: &files)
        return files.sorted { left, right in
            // Publish data objects before any manifest can make the snapshot visible.
            let leftManifest = isCatalogPath(left.0)
            let rightManifest = isCatalogPath(right.0)
            return leftManifest == rightManifest ? left.0 < right.0 : !leftManifest
        }
    }

    private static func readLocalFiles(in folder: URL, relative: String, into files: inout [(String, URL)]) throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true else { continue }
            let name = relative + url.lastPathComponent
            if values.isDirectory == true {
                try readLocalFiles(in: url, relative: name + "/", into: &files)
            } else if values.isRegularFile == true {
                files.append((name, url))
            }
        }
    }

    private static func storeDownload(_ temporary: URL, to target: URL, size: Int64?, sha256: String? = nil) throws {
        defer { try? FileManager.default.removeItem(at: temporary) }
        let values = try temporary.resourceValues(forKeys: [.fileSizeKey])
        if let size, let received = values.fileSize, size != Int64(received) { throw CloudError.integrity }
        if let sha256, try digestFile(temporary).base64EncodedString() != sha256 { throw CloudError.integrity }
        let parent = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let scratch = parent.appendingPathComponent(".sauvilo-download-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.moveItem(at: temporary, to: scratch)
        if FileManager.default.fileExists(atPath: target.path) {
            let existing = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard existing.isRegularFile == true, existing.isSymbolicLink != true else { throw CloudError.invalidPath }
            _ = try FileManager.default.replaceItemAt(target, withItemAt: scratch)
        } else {
            try FileManager.default.moveItem(at: scratch, to: target)
        }
    }

    static func digestFile(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digester = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            digester.update(data: chunk)
        }
        return Data(digester.finalize())
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", Int($0)) }.joined()
    }

    private static func encoded(_ value: String, keepSlashes: Bool = false) -> String {
        let unreserved = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~".utf8)
        return value.utf8.map { byte in
            if unreserved.contains(byte) || (keepSlashes && byte == 47) {
                return String(UnicodeScalar(byte))
            }
            return String(format: "%%%02X", Int(byte))
        }.joined()
    }

    private enum CloudError: LocalizedError {
        case missingCredentials, invalidConfiguration, invalidPath, invalidResponse, missingItem, integrity
        case keychain(OSStatus)
        case request(Int, String)
        case unsupportedGoogleFile, googleOperation(Int), googleOperationTimeout
        case authorizationCancelled
        case authorizationCallback

        var errorDescription: String? {
            let french = SauviloLocale.french
            switch self {
            case .missingCredentials:
                return french ? "Identifiants du service indisponibles." : "Cloud credentials are missing."
            case .invalidConfiguration:
                return french ? "Configuration du service cloud invalide." : "Invalid cloud configuration."
            case .invalidPath:
                return french ? "Chemin de sauvegarde invalide." : "Invalid backup path."
            case .invalidResponse:
                return french ? "Réponse inattendue du service cloud." : "Unexpected response from the cloud provider."
            case .missingItem:
                return french ? "Élément introuvable sur le service cloud." : "The item could not be found on the cloud provider."
            case .integrity:
                return french ? "Le contenu téléchargé ne correspond pas à la copie attendue." : "Downloaded content did not match the expected copy."
            case .keychain(let status):
                return (french ? "Erreur du Trousseau" : "Keychain error") + " (\(status))."
            case .request(let status, let code):
                let description = french ? "Le service cloud a refusé la requête" : "The cloud provider rejected the request"
                return description + " (\(status)\(code.isEmpty ? "" : ", " + code))."
            case .unsupportedGoogleFile:
                return french ? "Format Google Workspace non exportable." : "This Google Workspace format cannot be exported."
            case .googleOperation(let code):
                return (french ? "L’export Google Drive a échoué" : "Google Drive export failed") + " (\(code))."
            case .googleOperationTimeout:
                return french ? "L’export Google Drive prend trop de temps." : "The Google Drive export timed out."
            case .authorizationCancelled:
                return french ? "Autorisation Google annulée." : "Google authorization was cancelled."
            case .authorizationCallback:
                return french ? "Autorisation Google incomplète ou expirée." : "Google authorization was incomplete or timed out."
            }
        }
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let oldHost = response.url?.host?.lowercased(), let newHost = request.url?.host?.lowercased(),
                  request.url?.scheme == "https", isGoogleDownloadHost(oldHost), isGoogleDownloadHost(newHost) else {
                completionHandler(nil)
                return
            }
            var safeRequest = request
            if oldHost != newHost {
                safeRequest.setValue(nil, forHTTPHeaderField: "Authorization")
                safeRequest.setValue(nil, forHTTPHeaderField: "X-Goog-Drive-Resource-Keys")
            }
            completionHandler(safeRequest)
        }

    }

    private static func isGoogleDownloadHost(_ host: String) -> Bool {
        isGoogleAuthorizationHost(host) ||
            host == "drive.usercontent.google.com" ||
            host == "googleusercontent.com" ||
            host.hasSuffix(".googleusercontent.com")
    }

    private static func isGoogleAuthorizationHost(_ host: String) -> Bool {
        ["www.googleapis.com", "drive.googleapis.com", "gmail.googleapis.com", "googleapis.com", "oauth2.googleapis.com",
         "drive.google.com", "docs.google.com"].contains(host)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        return URLSession(configuration: configuration, delegate: RedirectPolicy(), delegateQueue: nil)
    }()

    private static func check(_ response: URLResponse, data: Data = Data()) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw CloudError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            var code = xmlValue("Code", in: data) ?? ""
            if code.isEmpty,
               let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let info = payload["error"] as? [String: Any]
                let details = info?["errors"] as? [[String: Any]]
                code = (payload["error"] as? String) ??
                    (details?.first?["reason"] as? String) ??
                    (info?["status"] as? String) ?? ""
            }
            let safeCode = code.filter { $0.isLetter || $0.isNumber || $0 == "_" }.prefix(60)
            throw CloudError.request(http.statusCode, String(safeCode))
        }
        return http
    }

    private static func checkDownload(_ response: URLResponse, file: URL) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw CloudError.invalidResponse }
        guard !(200...299).contains(http.statusCode) else { return http }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        return try check(response, data: try reader.read(upToCount: 8_192) ?? Data())
    }

    private static func xmlValue(_ name: String, in data: Data) -> String? {
        let reader = SingleXMLValue(name)
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() else { return nil }
        return reader.result
    }

    private final class SingleXMLValue: NSObject, XMLParserDelegate {
        private let name: String
        private var accepting = false
        private var value = ""
        private(set) var result: String?

        init(_ name: String) { self.name = name }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            if elementName == name && result == nil {
                value = ""
                accepting = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if accepting { value += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if accepting && elementName == name {
                accepting = false
                result = value
            }
        }
    }

    private struct S3 {
        struct Object {
            var key: String
            var size: Int64?
            var modified: Date?
            var etag: String?
        }

        struct Page {
            var objects: [Object]
            var continuation: String?
        }

        let configuration: Configuration
        let credentials: Credentials
        let directoryPrefix: String

        init(_ configuration: Configuration, credentials: Credentials) throws {
            let bucket = configuration.location
            guard bucket.range(of: "^[a-z0-9][a-z0-9.\\-]{1,61}[a-z0-9]$", options: .regularExpression) != nil,
                  !bucket.contains(".."),
                  configuration.region.range(of: "^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$", options: .regularExpression) != nil,
                  !credentials.accessKey.isEmpty, !credentials.secretKey.isEmpty,
                  credentials.accessKey.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.~".contains($0)) }) else {
                throw CloudError.invalidConfiguration
            }
            if let endpoint = configuration.endpoint, !endpoint.isEmpty {
                guard let url = URLComponents(string: endpoint), let host = url.host,
                      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                      url.scheme == "https" || (url.scheme == "http" && Self.isLoopback(host)) else {
                    throw CloudError.invalidConfiguration
                }
                let prefix = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !prefix.isEmpty { _ = try CloudProviders.pathComponents(prefix) }
            }
            if let limit = configuration.bandwidthBytesPerSecond, limit < 0 { throw CloudError.invalidConfiguration }
            let prefix = configuration.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !prefix.isEmpty { _ = try CloudProviders.pathComponents(prefix) }
            self.configuration = configuration
            self.credentials = credentials
            directoryPrefix = prefix.isEmpty ? "" : prefix + "/"
        }

        func list(continuation: String?, limit: Int = 1_000, under additionalPrefix: String = "") async throws -> Page {
            var query = [
                ("list-type", "2"),
                ("encoding-type", "url"),
                ("max-keys", String(limit)),
                ("prefix", directoryPrefix + additionalPrefix)
            ]
            if let continuation { query.append(("continuation-token", continuation)) }
            let request = try signed("GET", query: query)
            let (data, response) = try await session.data(for: request)
            _ = try check(response, data: data)
            let reader = S3ListReader()
            let parser = XMLParser(data: data)
            parser.delegate = reader
            guard parser.parse(), reader.sawList,
                  !reader.truncated || (reader.continuation != nil && reader.continuation != continuation) else {
                throw CloudError.invalidResponse
            }
            let objects = reader.objects.filter { $0.key.hasPrefix(directoryPrefix + additionalPrefix) }
            return Page(objects: objects, continuation: reader.truncated ? reader.continuation : nil)
        }

        struct Metadata {
            var size: Int64
            var etag: String?
            var checksum: String?
        }

        func metadata(key: String) async throws -> Metadata {
            let request = try signed("HEAD", key: key)
            let (data, response) = try await session.data(for: request)
            let result = try check(response, data: data)
            guard let size = result.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init), size >= 0 else {
                throw CloudError.invalidResponse
            }
            var checksum = result.value(forHTTPHeaderField: "x-amz-checksum-sha256")
            if result.value(forHTTPHeaderField: "x-amz-checksum-type") == "COMPOSITE" || checksum?.contains("-") == true {
                checksum = nil
            }
            return Metadata(size: size, etag: result.value(forHTTPHeaderField: "ETag"), checksum: checksum)
        }

        private struct DownloadCheckpoint: Codable, Equatable {
            var key: String
            var etag: String?
            var size: Int64
            var completed: Int64
        }

        func get(key: String, to target: URL, expectedSize: Int64? = nil, etag: String? = nil) async throws {
            let metadata = try await metadata(key: key)
            guard expectedSize.map({ $0 == metadata.size }) ?? true,
                  etag.map({ $0 == metadata.etag }) ?? true else { throw CloudError.integrity }
            let checkpointFolder = try transferFolder(key: key)
            let checkpointURL = checkpointFolder.appendingPathComponent("download.json")
            let partial = checkpointFolder.appendingPathComponent("download.partial")
            let expected = DownloadCheckpoint(key: key, etag: metadata.etag, size: metadata.size, completed: 0)
            var checkpoint = expected
            if metadata.etag != nil, let data = try? Data(contentsOf: checkpointURL),
               let saved = try? JSONDecoder().decode(DownloadCheckpoint.self, from: data),
               saved.key == key, saved.etag == metadata.etag, saved.size == metadata.size,
               (0...metadata.size).contains(saved.completed),
               let values = try? partial.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
               values.isRegularFile == true, values.isSymbolicLink != true,
               Int64(values.fileSize ?? -1) >= saved.completed {
                checkpoint = saved
            } else {
                if FileManager.default.fileExists(atPath: partial.path) { try FileManager.default.removeItem(at: partial) }
                guard FileManager.default.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600])
                else { throw CloudError.invalidPath }
            }
            let writer = try FileHandle(forWritingTo: partial)
            defer { try? writer.close() }
            try writer.truncate(atOffset: UInt64(checkpoint.completed))
            try writer.seekToEnd()
            let started = ContinuousClock.now
            let initial = checkpoint.completed
            let rate = configuration.bandwidthBytesPerSecond.flatMap { $0 > 0 ? $0 : nil }
            let maximumBlock: Int64 = 4 * 1_024 * 1_024
            let preferredBlock: Int64 = rate.map { min($0 / 2, maximumBlock) } ?? maximumBlock
            let block = Int(min(maximumBlock, max(64 * 1_024, preferredBlock)))
            while checkpoint.completed < metadata.size {
                try Task.checkCancellation()
                let end = min(metadata.size - 1, checkpoint.completed + Int64(block) - 1)
                var headers = ["range": "bytes=\(checkpoint.completed)-\(end)", "accept-encoding": "identity"]
                if let etag = metadata.etag { headers["if-match"] = etag }
                let request = try signed("GET", key: key, headers: headers)
                let (temporary, response) = try await session.download(for: request)
                defer { try? FileManager.default.removeItem(at: temporary) }
                let http = try checkDownload(response, file: temporary)
                if http.statusCode == 200 {
                    // Some compatible servers ignore ranges. Keep their complete response atomically.
                    try writer.close()
                    try await throttle(bytes: metadata.size, since: started)
                    try storeDownload(temporary, to: target, size: metadata.size, sha256: metadata.checksum)
                    try? FileManager.default.removeItem(at: partial)
                    try? FileManager.default.removeItem(at: checkpointURL)
                    return
                }
                guard http.statusCode == 206,
                      http.value(forHTTPHeaderField: "Content-Range") == "bytes \(checkpoint.completed)-\(end)/\(metadata.size)" else {
                    throw CloudError.invalidResponse
                }
                let data = try Data(contentsOf: temporary)
                guard data.count == Int(end - checkpoint.completed + 1) else { throw CloudError.integrity }
                try writer.write(contentsOf: data)
                try writer.synchronize()
                checkpoint.completed += Int64(data.count)
                try JSONEncoder().encode(checkpoint).write(to: checkpointURL, options: .atomic)
                try await throttle(bytes: checkpoint.completed - initial, since: started)
            }
            try writer.synchronize()
            try writer.close()
            // A copy leaves the durable partial available if publication or its verification fails.
            let ready = checkpointFolder.appendingPathComponent("ready-" + UUID().uuidString)
            try FileManager.default.copyItem(at: partial, to: ready)
            do {
                try storeDownload(ready, to: target, size: metadata.size, sha256: metadata.checksum)
            } catch CloudError.integrity {
                // A completed but corrupt partial must be downloaded again on the next attempt.
                try? FileManager.default.removeItem(at: partial)
                try? FileManager.default.removeItem(at: checkpointURL)
                throw CloudError.integrity
            }
            try? FileManager.default.removeItem(at: partial)
            try? FileManager.default.removeItem(at: checkpointURL)
        }

        private func transferFolder(key: String) throws -> URL {
            let identity = (configuration.endpoint ?? "https://s3.\(configuration.region).amazonaws.com") +
                "|" + configuration.location + "|" + key
            let digest = CloudProviders.hex(SHA256.hash(data: Data(identity.utf8)))
            let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Sauvilo/Transfers/S3/" + digest, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
            guard (try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
                throw CloudError.invalidPath
            }
            return folder
        }

        private func throttle(bytes: Int64, since started: ContinuousClock.Instant) async throws {
            guard let rate = configuration.bandwidthBytesPerSecond, rate > 0 else { return }
            let target = started.advanced(by: .seconds(Double(bytes) / Double(rate)))
            let now = ContinuousClock.now
            if target > now { try await ContinuousClock().sleep(until: target) }
        }

        private static func isLoopback(_ host: String) -> Bool {
            let value = host.lowercased()
            if value == "localhost" || value == "::1" || value == "[::1]" { return true }
            let octets = value.split(separator: ".", omittingEmptySubsequences: false)
            return octets.count == 4 && octets.first == "127" && octets.allSatisfy {
                !$0.isEmpty && $0.allSatisfy(\.isNumber) && $0.allSatisfy(\.isASCII) &&
                    UInt8($0) != nil
            }
        }

        func copy(from source: String, to target: String) async throws {
            let original = try await metadata(key: source)
            guard original.size <= 5 * 1_024 * 1_024 * 1_024 * 1_024 else { throw CloudError.invalidResponse }
            let sourceHeader = "/" + encoded(configuration.location + "/" + source, keepSlashes: true)
            var headers = ["x-amz-copy-source": sourceHeader]
            if let etag = original.etag { headers["x-amz-copy-source-if-match"] = etag }
            let copiedETag: String
            if original.size <= 5 * 1_024 * 1_024 * 1_024 {
                let request = try signed("PUT", key: target, headers: headers)
                let (data, response) = try await session.data(for: request)
                _ = try check(response, data: data)
                if let code = xmlValue("Code", in: data) { throw CloudError.request(200, code) }
                guard let etag = xmlValue("ETag", in: data) else { throw CloudError.invalidResponse }
                copiedETag = etag
            } else {
                copiedETag = try await multipartCopy(sourceHeaders: headers, target: target, size: original.size)
            }
            let copied = try await metadata(key: target)
            guard copied.size == original.size, copied.etag == copiedETag,
                  original.checksum == nil || copied.checksum == nil || original.checksum == copied.checksum else {
                throw CloudError.integrity
            }
        }

        private func multipartCopy(sourceHeaders: [String: String], target: String, size: Int64) async throws -> String {
            let initiate = try signed("POST", key: target, query: [("uploads", "")])
            let (data, response) = try await session.data(for: initiate)
            _ = try check(response, data: data)
            guard let upload = xmlValue("UploadId", in: data) else { throw CloudError.invalidResponse }
            do {
                let chunk = max(64 * 1_024 * 1_024, (size + 9_999) / 10_000)
                var offset: Int64 = 0
                var parts: [String] = []
                while offset < size {
                    try Task.checkCancellation()
                    let end = min(size - 1, offset + chunk - 1)
                    var headers = sourceHeaders
                    headers["x-amz-copy-source-range"] = "bytes=\(offset)-\(end)"
                    let number = parts.count + 1
                    let request = try signed("PUT", key: target,
                                             query: [("partNumber", String(number)), ("uploadId", upload)], headers: headers)
                    let (part, partResponse) = try await session.data(for: request)
                    _ = try check(partResponse, data: part)
                    if let code = xmlValue("Code", in: part) { throw CloudError.request(200, code) }
                    guard let etag = xmlValue("ETag", in: part) else { throw CloudError.invalidResponse }
                    parts.append(multipartXML(number: number, etag: etag))
                    offset = end + 1
                }
                return try await completeMultipart(key: target, upload: upload, parts: parts)
            } catch {
                await abortMultipart(key: target, upload: upload)
                throw error
            }
        }

        private func multipartXML(number: Int, etag: String) -> String {
            let escaped = etag.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return "<Part><PartNumber>\(number)</PartNumber><ETag>\(escaped)</ETag></Part>"
        }

        private func completeMultipart(key: String, upload: String, parts: [String]) async throws -> String {
            let body = Data(("<CompleteMultipartUpload>" + parts.joined() + "</CompleteMultipartUpload>").utf8)
            let request = try signed("POST", key: key, query: [("uploadId", upload)],
                                     headers: ["content-type": "application/xml"], payloadHash: hex(SHA256.hash(data: body)))
            let (data, response) = try await session.upload(for: request, from: body)
            _ = try check(response, data: data)
            if let code = xmlValue("Code", in: data) { throw CloudError.request(200, code) }
            guard let etag = xmlValue("ETag", in: data) else { throw CloudError.invalidResponse }
            return etag
        }

        private func abortMultipart(key: String, upload: String) async {
            if var request = try? signed("DELETE", key: key, query: [("uploadId", upload)]) {
                request.timeoutInterval = 10
                let abortRequest = request
                _ = await Task.detached { try? await session.data(for: abortRequest) }.value
            }
        }

        func delete(key: String) async throws {
            let request = try signed("DELETE", key: key)
            let (data, response) = try await session.data(for: request)
            _ = try check(response, data: data)
        }

        func put(_ file: URL, key: String) async throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.intValue, size >= 0 else { throw CloudError.invalidPath }
            if size >= 256 * 1_024 * 1_024 || ((configuration.bandwidthBytesPerSecond ?? 0) > 0 && size > 5 * 1_024 * 1_024) {
                try await multipart(file, key: key, size: size)
                return
            }
            let digest = try digestFile(file)
            let request = try signed("PUT", key: key, headers: [
                "content-type": "application/octet-stream",
                "content-length": String(size),
                "x-amz-checksum-sha256": digest.base64EncodedString()
            ], payloadHash: hex(digest))
            let started = ContinuousClock.now
            let (data, response) = try await session.upload(for: request, fromFile: file)
            let http = try check(response, data: data)
            try await throttle(bytes: Int64(size), since: started)
            if let received = http.value(forHTTPHeaderField: "x-amz-checksum-sha256"),
               received != digest.base64EncodedString() { throw CloudError.integrity }
        }

        private func multipart(_ file: URL, key: String, size: Int) async throws {
            let initiate = try signed("POST", key: key, query: [("uploads", "")], headers: ["content-type": "application/octet-stream"])
            let (start, response) = try await session.data(for: initiate)
            _ = try check(response, data: start)
            guard let upload = xmlValue("UploadId", in: start) else { throw CloudError.invalidResponse }
            do {
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let minimumChunk = (configuration.bandwidthBytesPerSecond ?? 0) <= 0 ? 32 * 1_024 * 1_024 : 5 * 1_024 * 1_024
                let chunkSize = max(minimumChunk, (size + 9_999) / 10_000)
                var parts: [String] = []
                var bytesRead = 0
                let started = ContinuousClock.now
                while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
                    try Task.checkCancellation()
                    let number = parts.count + 1
                    let request = try signed(
                        "PUT", key: key, query: [("partNumber", String(number)), ("uploadId", upload)],
                        payloadHash: hex(SHA256.hash(data: chunk))
                    )
                    let (data, response) = try await session.upload(for: request, from: chunk)
                    let http = try check(response, data: data)
                    guard let etag = http.value(forHTTPHeaderField: "ETag") else { throw CloudError.invalidResponse }
                    let escaped = etag.replacingOccurrences(of: "&", with: "&amp;")
                        .replacingOccurrences(of: "<", with: "&lt;")
                        .replacingOccurrences(of: ">", with: "&gt;")
                    parts.append("<Part><PartNumber>\(number)</PartNumber><ETag>\(escaped)</ETag></Part>")
                    bytesRead += chunk.count
                    try await throttle(bytes: Int64(bytesRead), since: started)
                }
                guard bytesRead == size else { throw CloudError.integrity }
                let body = Data(("<CompleteMultipartUpload>" + parts.joined() + "</CompleteMultipartUpload>").utf8)
                let finish = try signed(
                    "POST", key: key, query: [("uploadId", upload)], headers: ["content-type": "application/xml"],
                    payloadHash: hex(SHA256.hash(data: body))
                )
                let (data, completeResponse) = try await session.upload(for: finish, from: body)
                _ = try check(completeResponse, data: data)
                if let code = xmlValue("Code", in: data) { throw CloudError.request(200, code) }
                guard xmlValue("ETag", in: data) != nil else { throw CloudError.invalidResponse }
            } catch {
                if var request = try? signed("DELETE", key: key, query: [("uploadId", upload)]) {
                    request.timeoutInterval = 10
                    let abortRequest = request
                    _ = await Task.detached { try? await session.data(for: abortRequest) }.value
                }
                throw error
            }
        }

        private func signed(
            _ method: String,
            key: String? = nil,
            query: [(String, String)] = [],
            headers: [String: String] = [:],
            payloadHash: String = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        ) throws -> URLRequest {
            let region = configuration.region
            let domain = region.hasPrefix("cn-") ? "amazonaws.com.cn" : "amazonaws.com"
            let endpoint = configuration.endpoint.flatMap { $0.isEmpty ? nil : URLComponents(string: $0) }
            var components = endpoint ?? URLComponents(string: "https://s3.\(region).\(domain)")!
            guard let endpointHost = components.host else { throw CloudError.invalidConfiguration }
            let pathStyle = configuration.pathStyle ?? true
            if !pathStyle {
                guard !Self.isLoopback(endpointHost), !endpointHost.contains(":") else { throw CloudError.invalidConfiguration }
                components.host = configuration.location + "." + endpointHost
            }
            let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            var unencodedPath = basePath.isEmpty ? "/" : "/" + basePath + "/"
            if pathStyle { unencodedPath += configuration.location + "/" }
            if let key { unencodedPath += key }
            let path = encoded(unencodedPath, keepSlashes: true)
            let encodedQuery = query.map { (encoded($0.0), encoded($0.1)) }
            let canonicalQuery = encodedQuery.sorted { first, second in
                first.0 == second.0 ? first.1 < second.1 : first.0 < second.0
            }.map { $0.0 + "=" + $0.1 }.joined(separator: "&")
            components.percentEncodedPath = path
            components.percentEncodedQuery = canonicalQuery.isEmpty ? nil : canonicalQuery
            guard let url = components.url, let host = components.host else { throw CloudError.invalidConfiguration }
            let hostHeader = host + (components.port.map { ":\($0)" } ?? "")

            let time = DateFormatter()
            time.locale = Locale(identifier: "en_US_POSIX")
            time.timeZone = TimeZone(secondsFromGMT: 0)
            time.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            let stamp = time.string(from: Date())
            let day = String(stamp.prefix(8))
            let scope = day + "/" + region + "/s3/aws4_request"
            var fields = headers
            fields["host"] = hostHeader
            fields["x-amz-content-sha256"] = payloadHash
            fields["x-amz-date"] = stamp
            if !credentials.sessionToken.isEmpty { fields["x-amz-security-token"] = credentials.sessionToken }
            let ordered = fields.sorted { $0.key < $1.key }
            let canonicalHeaders = ordered.map {
                $0.key + ":" + $0.value.split(whereSeparator: \.isWhitespace).joined(separator: " ") + "\n"
            }.joined()
            let signedHeaders = ordered.map(\.key).joined(separator: ";")
            let canonical = [method, path, canonicalQuery, canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
            let signable = ["AWS4-HMAC-SHA256", stamp, scope, hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
            let dayKey = mac(day, with: Data(("AWS4" + credentials.secretKey).utf8))
            let regionKey = mac(region, with: dayKey)
            let serviceKey = mac("s3", with: regionKey)
            let signingKey = mac("aws4_request", with: serviceKey)
            let authorization = "AWS4-HMAC-SHA256 Credential=\(credentials.accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(hex(mac(signable, with: signingKey)))"

            var request = URLRequest(url: url)
            request.httpMethod = method
            for (name, value) in ordered where name != "host" {
                request.setValue(value, forHTTPHeaderField: name)
            }
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            return request
        }

        private func mac(_ text: String, with key: Data) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key)))
        }
    }

    private final class S3ListReader: NSObject, XMLParserDelegate {
        var objects: [S3.Object] = []
        var continuation: String?
        var truncated = false
        var sawList = false
        private var values: [String: String] = [:]
        private var element = ""
        private var buffer = ""
        private var inObject = false

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            element = elementName
            buffer = ""
            if element == "ListBucketResult" { sawList = true }
            if element == "Contents" {
                values = [:]
                inObject = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { buffer += string }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "Contents" {
                if let raw = values["Key"], let key = raw.removingPercentEncoding {
                    let modified = values["LastModified"].flatMap { value -> Date? in
                        let formatter = ISO8601DateFormatter()
                        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
                    }
                    objects.append(S3.Object(key: key, size: values["Size"].flatMap(Int64.init),
                                             modified: modified, etag: values["ETag"]))
                }
                inObject = false
            } else if inObject && element == elementName {
                values[elementName] = buffer
            } else if elementName == "IsTruncated" {
                truncated = buffer == "true"
            } else if elementName == "NextContinuationToken" {
                continuation = buffer.isEmpty ? nil : buffer
            }
        }
    }

    private static let googleTokens = GoogleTokens()

    private static func driveClient(_ configuration: Configuration) async throws -> GoogleDrive {
        let credentials = try loadCredentials(for: configuration)
        let token = try await googleTokens.accessToken(for: configuration.credentialID, credentials: credentials)
        return try GoogleDrive(configuration, token: token)
    }

    private struct GmailListing: Decodable {
        struct Message: Decodable { var id: String }
        var messages: [Message]?
        var nextPageToken: String?
    }

    private struct GmailMessage: Decodable {
        var id: String
        var threadId: String?
        var labelIds: [String]?
        var internalDate: String?
        var raw: String
    }

    private struct GmailLabels: Codable {
        struct Label: Codable {
            var id: String
            var name: String
            var type: String?
        }

        var labels: [Label]?
    }

    private struct GmailMetadata: Codable {
        var messageID: String
        var threadID: String?
        var labels: [String]
    }

    static func validateGmail(_ configuration: Configuration, credentials: Credentials) async throws {
        let _: GmailListing = try await gmailGet("messages", configuration: configuration, credentials: credentials,
            query: [URLQueryItem(name: "maxResults", value: "1"),
                    URLQueryItem(name: "fields", value: "messages(id),nextPageToken")])
    }

    static func stageGmail(_ configuration: Configuration, into folder: URL,
                           progress: @escaping (String) -> Void) async throws -> [String] {
        let credentials = try loadCredentials(for: configuration)
        let messageFolder = try localURL(in: folder, relative: "Messages")
        let metadataFolder = try localURL(in: folder, relative: "Metadata")
        let files = FileManager.default
        try files.createDirectory(at: messageFolder, withIntermediateDirectories: true)
        try files.createDirectory(at: metadataFolder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var issues: [String] = []
        var nextPage: String?
        var pageTokens = Set<String>()
        var visitedMessageIDs = Set<String>()

        do {
            let catalog: GmailLabels = try await gmailGet("labels", configuration: configuration,
                credentials: credentials, query: [URLQueryItem(name: "fields", value: "labels(id,name,type)")])
            let sorted = GmailLabels(labels: (catalog.labels ?? []).sorted { $0.id < $1.id })
            let destination = try localURL(in: folder, relative: "Metadata/labels.json")
            try encoder.encode(sorted).write(to: destination, options: .atomic)
        } catch {
            try Task.checkCancellation()
            let label = SauviloLocale.french ? "Libellés Gmail" : "Gmail labels"
            issues.append("\(label): \(error.localizedDescription)")
        }
        repeat {
            try Task.checkCancellation()
            var query = [URLQueryItem(name: "maxResults", value: "500"),
                         URLQueryItem(name: "includeSpamTrash", value: "true"),
                         URLQueryItem(name: "fields", value: "messages(id),nextPageToken")]
            if let nextPage { query.append(URLQueryItem(name: "pageToken", value: nextPage)) }
            let page: GmailListing = try await gmailGet("messages", configuration: configuration,
                credentials: credentials, query: query)
            for reference in page.messages ?? [] where visitedMessageIDs.insert(reference.id).inserted {
                try Task.checkCancellation()
                guard !reference.id.isEmpty, reference.id.utf8.count <= 128,
                      reference.id.utf8.allSatisfy(isGmailIDByte) else {
                    issues.append(CloudError.invalidResponse.localizedDescription)
                    continue
                }
                let name = reference.id + ".eml"
                progress(name)
                do {
                    let email: GmailMessage = try await gmailGet("messages/\(reference.id)",
                        configuration: configuration, credentials: credentials,
                        query: [URLQueryItem(name: "format", value: "raw"),
                                URLQueryItem(name: "fields", value: "id,threadId,labelIds,internalDate,raw")])
                    guard email.id == reference.id, let raw = decodeWebSafe(email.raw), !raw.isEmpty else {
                        throw CloudError.invalidResponse
                    }
                    let destination = try localURL(in: messageFolder, relative: name)
                    try raw.write(to: destination, options: .atomic)
                    let timestamp = email.internalDate.flatMap(Double.init).flatMap { milliseconds in
                        milliseconds.isFinite && milliseconds >= 0 ? Date(timeIntervalSince1970: milliseconds / 1000) : nil
                    }
                    if let timestamp {
                        try files.setAttributes([.modificationDate: timestamp], ofItemAtPath: destination.path)
                    }
                    let labels = GmailMetadata(messageID: email.id, threadID: email.threadId,
                                               labels: (email.labelIds ?? []).sorted())
                    let metadata = try localURL(in: metadataFolder, relative: "message-\(reference.id).json")
                    try encoder.encode(labels).write(to: metadata, options: .atomic)
                    if let timestamp {
                        try files.setAttributes([.modificationDate: timestamp], ofItemAtPath: metadata.path)
                    }
                } catch CloudError.request(let code, let reason) where code == 401 || code == 403 || code == 429 {
                    throw CloudError.request(code, reason)
                } catch {
                    try Task.checkCancellation()
                    issues.append("\(name): \(error.localizedDescription)")
                }
            }
            nextPage = page.nextPageToken
            if let nextPage, !pageTokens.insert(nextPage).inserted { throw CloudError.invalidResponse }
        } while nextPage != nil
        return issues
    }

    private static func isGmailIDByte(_ value: UInt8) -> Bool {
        (48...57).contains(value) || (65...90).contains(value) || (97...122).contains(value) ||
            value == 45 || value == 95
    }

    private static func decodeWebSafe(_ value: String) -> Data? {
        var encoded = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4)
        return Data(base64Encoded: encoded)
    }

    private static func gmailGet<Response: Decodable>(_ path: String, configuration: Configuration,
        credentials: Credentials, query: [URLQueryItem]) async throws -> Response {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "gmail.googleapis.com"
        components.path = "/gmail/v1/users/me/" + path
        components.queryItems = query
        guard let url = components.url else { throw CloudError.invalidConfiguration }

        for attempt in 0...3 {
            try Task.checkCancellation()
            let token = try await googleTokens.accessToken(for: configuration.credentialID, credentials: credentials)
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            do {
                _ = try check(response, data: data)
                return try JSONDecoder().decode(Response.self, from: data)
            } catch CloudError.request(let status, let reason) where attempt < 3 &&
                (status == 429 || (500...599).contains(status) ||
                 (status == 403 && ["rateLimitExceeded", "userRateLimitExceeded"].contains(reason))) {
                let suggested = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
                let delay = min(30, max(1 << attempt, suggested ?? 0))
                try await Task.sleep(for: .seconds(delay))
            }
        }
        throw CloudError.invalidResponse
    }

    private struct GoogleTokenResponse: Decodable {
        var accessToken: String
        var refreshToken: String?
        var expiresIn: Int?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
        }
    }

    private actor GoogleTokens {
        private struct Cached {
            var credentials: Credentials
            var token: String
            var expiry: Date
        }

        private var entries: [String: Cached] = [:]

        func accessToken(for identifier: String, credentials: Credentials) async throws -> String {
            if credentials.refreshToken.isEmpty {
                guard !credentials.accessToken.isEmpty else { throw CloudError.missingCredentials }
                return credentials.accessToken
            }
            if let cached = entries[identifier], cached.credentials == credentials,
               cached.expiry.timeIntervalSinceNow > 60 {
                return cached.token
            }
            guard !credentials.clientID.isEmpty else { throw CloudError.invalidConfiguration }
            let response = try await googleToken([
                ("grant_type", "refresh_token"),
                ("refresh_token", credentials.refreshToken),
                ("client_id", credentials.clientID),
                ("client_secret", credentials.clientSecret)
            ])
            entries[identifier] = Cached(credentials: credentials, token: response.accessToken,
                                         expiry: Date().addingTimeInterval(Double(response.expiresIn ?? 3_600)))
            return response.accessToken
        }
    }

    private static func googleToken(_ fields: [(String, String)]) async throws -> GoogleTokenResponse {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.filter { !$0.1.isEmpty }
            .map { encoded($0.0) + "=" + encoded($0.1) }.joined(separator: "&").utf8)
        let (data, response) = try await session.data(for: request)
        _ = try check(response, data: data)
        return try JSONDecoder().decode(GoogleTokenResponse.self, from: data)
    }

    private struct GoogleDrive {
        struct Item: Decodable {
            var id: String
            var name: String
            var mimeType: String
            var size: String?
            var modifiedTime: String?
            var sha256Checksum: String?
            var shortcutDetails: Shortcut?
            var capabilities: Capabilities?
            var resourceKey: String?
        }

        struct Capabilities: Decodable {
            var canAddChildren: Bool?
            var canDownload: Bool?
        }

        struct Shortcut: Decodable {
            var targetId: String?
        }

        private struct Page: Decodable {
            var files: [Item]
            var nextPageToken: String?
            var incompleteSearch: Bool?
        }

        private struct DownloadOperation: Decodable {
            struct OperationMetadata: Decodable {
                var resourceKey: String?
            }

            struct OperationResponse: Decodable {
                var downloadUri: URL?
            }

            struct OperationError: Decodable {
                var code: Int
            }

            var name: String
            var done: Bool?
            var metadata: OperationMetadata?
            var response: OperationResponse?
            var error: OperationError?
        }

        private static let itemFields = "id,name,mimeType,size,modifiedTime,sha256Checksum,resourceKey,capabilities(canDownload,canAddChildren),shortcutDetails(targetId)"
        private static let folderType = "application/vnd.google-apps.folder"
        private static let shortcutType = "application/vnd.google-apps.shortcut"
        private static let workspacePrefix = "application/vnd.google-apps."
        private let configuration: Configuration
        private let token: String

        init(_ configuration: Configuration, token: String) throws {
            let location = configuration.location
            let prefix = configuration.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !prefix.isEmpty { _ = try pathComponents(prefix) }
            guard location.isEmpty || location.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
                throw CloudError.invalidConfiguration
            }
            self.configuration = configuration
            self.token = token
        }

        func baseDirectory(create: Bool, requireWritePermission: Bool = false) async throws -> String {
            let root = configuration.location.isEmpty ? "root" : configuration.location
            let request = try makeRequest("GET", path: "/drive/v3/files/" + encoded(root), query: [
                URLQueryItem(name: "fields", value: Self.itemFields),
                URLQueryItem(name: "supportsAllDrives", value: "true")
            ])
            let item: Item = try await decode(request)
            guard item.mimeType == Self.folderType else { throw CloudError.invalidConfiguration }
            if requireWritePermission, item.capabilities?.canAddChildren != true {
                throw CloudError.request(403, "CannotAddChildren")
            }
            var parent = item.id
            let prefix = configuration.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !prefix.isEmpty {
                for component in try pathComponents(prefix) {
                    if let folder = try await find(component, parent: parent, directory: true) {
                        parent = folder.id
                    } else if create {
                        parent = try await createDirectory(component, parent: parent)
                    } else {
                        throw CloudError.missingItem
                    }
                }
            }
            return parent
        }

        private func siblings(_ parent: String, matching filters: [String] = []) async throws -> [Item] {
            var all: [Item] = []
            var pageToken: String?
            var visitedCursors = Set<String>()
            repeat {
                try Task.checkCancellation()
                let query = ["'\(escapedQuery(parent))' in parents", "trashed = false"] + filters
                var items = [
                    URLQueryItem(name: "q", value: query.joined(separator: " and ")),
                    URLQueryItem(name: "pageSize", value: "1000"),
                    URLQueryItem(name: "fields", value: "nextPageToken,incompleteSearch,files(\(Self.itemFields))"),
                    URLQueryItem(name: "supportsAllDrives", value: "true"),
                    URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
                ]
                if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
                let page: Page = try await decode(makeRequest("GET", path: "/drive/v3/files", query: items))
                guard page.incompleteSearch != true else { throw CloudError.invalidResponse }
                if let next = page.nextPageToken, !visitedCursors.insert(next).inserted {
                    throw CloudError.invalidResponse
                }
                all.append(contentsOf: page.files)
                pageToken = page.nextPageToken
            } while pageToken != nil
            return all.sorted { $0.id < $1.id }
        }

        func find(_ name: String, parent: String, directory: Bool) async throws -> Item? {
            let comparison = directory ? "=" : "!="
            let query = ["name = '\(escapedQuery(name))'", "mimeType \(comparison) '\(Self.folderType)'"]
            let items = try await siblings(parent, matching: query)
            // Drive permits duplicate names. An archive path is safe to modify only when it is unambiguous.
            guard items.count <= 1 else { throw CloudError.invalidPath }
            return items.first
        }

        func resolve(_ parts: [String]) async throws -> Item {
            var parent = try await baseDirectory(create: false)
            for part in parts.dropLast() {
                guard let folder = try await find(part, parent: parent, directory: true) else { throw CloudError.missingItem }
                parent = folder.id
            }
            guard let name = parts.last, let item = try await find(name, parent: parent, directory: false) else {
                throw CloudError.missingItem
            }
            return item
        }

        func directory(_ name: String, parent: String) async throws -> String {
            if let existing = try await find(name, parent: parent, directory: true) { return existing.id }
            return try await createDirectory(name, parent: parent)
        }

        func copy(_ source: Item, name: String, parent: String) async throws {
            if let existing = try await find(name, parent: parent, directory: false) {
                guard let digest = source.sha256Checksum, digest == existing.sha256Checksum,
                      source.size == existing.size else { throw CloudError.integrity }
                return
            }
            var request = try makeRequest("POST", path: "/drive/v3/files/" + encoded(source.id) + "/copy", query: [
                URLQueryItem(name: "fields", value: Self.itemFields), URLQueryItem(name: "supportsAllDrives", value: "true")
            ])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "parents": [parent]])
            let copied: Item = try await decode(request)
            guard copied.size == source.size,
                  source.sha256Checksum == nil || source.sha256Checksum == copied.sha256Checksum else {
                throw CloudError.integrity
            }
        }

        func downloadDirectory(
            _ id: String,
            into directory: URL,
            relative: String,
            progress: @escaping (String) -> Void
        ) async throws -> [String] {
            var names = Set<String>()
            var issues: [String] = []
            for item in try await siblings(id) {
                try Task.checkCancellation()
                var name = safeFilename(item.name)
                let export = workspaceExport(item.mimeType)
                if let export, !name.lowercased().hasSuffix("." + export.ext) { name += "." + export.ext }
                if item.mimeType == Self.shortcutType, !name.lowercased().hasSuffix(".webloc") { name += ".webloc" }
                if !names.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                    let file = name as NSString
                    let suffix = " [" + String(item.id.prefix(16)) + "]"
                    let stem = safeFilename(file.deletingPathExtension, maxBytes: 205)
                    name = stem + suffix + (file.pathExtension.isEmpty ? "" : "." + file.pathExtension)
                    guard names.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                        issues.append(relative + name + ": " + CloudError.invalidPath.localizedDescription)
                        continue
                    }
                }
                let path = relative + name
                progress(path)
                do {
                    let target = try localURL(in: directory, relative: name)
                    if item.mimeType == Self.folderType {
                        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                        issues += try await downloadDirectory(item.id, into: target, relative: path + "/", progress: progress)
                    } else {
                        try await get(item, to: target)
                    }
                    if let modified = item.modifiedTime.flatMap({ parseDate($0) }) {
                        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
                    }
                } catch {
                    try Task.checkCancellation()
                    issues.append("\(path): \(error.localizedDescription)")
                }
            }
            return issues
        }

        func get(_ item: Item, to target: URL) async throws {
            if item.mimeType == Self.shortcutType {
                guard let targetID = item.shortcutDetails?.targetId,
                      targetID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
                    throw CloudError.unsupportedGoogleFile
                }
                let data = try PropertyListSerialization.data(
                    fromPropertyList: ["URL": "https://drive.google.com/open?id=" + targetID], format: .xml, options: 0
                )
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
                return
            }
            guard item.capabilities?.canDownload != false else { throw CloudError.request(403, "CannotDownload") }
            let path = "/drive/v3/files/" + encoded(item.id)
            if item.mimeType.hasPrefix(Self.workspacePrefix) {
                guard let format = workspaceExport(item.mimeType) else { throw CloudError.unsupportedGoogleFile }
                if format.operationOnly {
                    try await downloadWorkspaceOperation(item, mime: format.mime, to: target)
                } else {
                    var request = try makeRequest("GET", path: path + "/export", query: [
                        URLQueryItem(name: "mimeType", value: format.mime)
                    ])
                    applyResourceKey(item.resourceKey, itemID: item.id, to: &request)
                    do {
                        try await download(request, to: target)
                    } catch CloudError.request(_, let code) where code == "exportSizeLimitExceeded" || code == "fileNotExportable" {
                        try await downloadWorkspaceOperation(item, mime: format.mime, to: target)
                    }
                }
            } else {
                var request = try makeRequest("GET", path: path, query: [
                    URLQueryItem(name: "alt", value: "media"),
                    URLQueryItem(name: "supportsAllDrives", value: "true")
                ])
                applyResourceKey(item.resourceKey, itemID: item.id, to: &request)
                try await download(request, to: target, size: item.size.flatMap(Int64.init), hash: item.sha256Checksum)
            }
        }

        private func download(_ request: URLRequest, to target: URL, size: Int64? = nil, hash: String? = nil) async throws {
            let (temporary, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: temporary) }
            _ = try checkDownload(response, file: temporary)
            if let hash, hex(try digestFile(temporary)) != hash.lowercased() { throw CloudError.integrity }
            try storeDownload(temporary, to: target, size: size)
        }

        private func downloadWorkspaceOperation(_ item: Item, mime: String, to target: URL) async throws {
            var request = try makeRequest("POST", path: "/drive/v3/files/" + encoded(item.id) + "/download", query: [
                URLQueryItem(name: "mimeType", value: mime)
            ])
            request.httpBody = Data()
            applyResourceKey(item.resourceKey, itemID: item.id, to: &request)
            var operation: DownloadOperation = try await decode(request)
            let started = Date()
            var interval = 2
            while operation.done != true {
                guard Date().timeIntervalSince(started) < 5 * 60 else { throw CloudError.googleOperationTimeout }
                try await Task.sleep(for: .seconds(interval))
                interval = min(15, interval * 2)
                let name = operation.name.hasPrefix("operations/") ? String(operation.name.dropFirst("operations/".count)) : operation.name
                guard !name.isEmpty else { throw CloudError.invalidResponse }
                var poll = try makeRequest("GET", path: "/drive/v3/operations/" + encoded(name))
                applyResourceKey(operation.metadata?.resourceKey ?? item.resourceKey, itemID: item.id, to: &poll)
                operation = try await decode(poll)
            }
            if let error = operation.error { throw CloudError.googleOperation(error.code) }
            guard let uri = operation.response?.downloadUri, uri.scheme == "https",
                  uri.user == nil, uri.password == nil, let host = uri.host?.lowercased(),
                  isGoogleDownloadHost(host) else { throw CloudError.invalidResponse }
            var result = URLRequest(url: uri)
            if isGoogleAuthorizationHost(host) {
                result.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                applyResourceKey(operation.metadata?.resourceKey ?? item.resourceKey, itemID: item.id, to: &result)
            }
            try await download(result, to: target)
        }

        private func applyResourceKey(_ key: String?, itemID: String, to request: inout URLRequest) {
            guard let key,
                  key.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
                  itemID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return }
            request.setValue(itemID + "/" + key, forHTTPHeaderField: "X-Goog-Drive-Resource-Keys")
        }

        func publishDirectory(
            _ directory: URL,
            to id: String,
            relative: String,
            progress: @escaping (String) -> Void
        ) async throws -> [String] {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
            let contents = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
                .sorted { left, right in
                    let leftManifest = isCatalogPath(relative + left.lastPathComponent)
                    let rightManifest = isCatalogPath(relative + right.lastPathComponent)
                    return leftManifest == rightManifest ? left.lastPathComponent < right.lastPathComponent : !leftManifest
                }
            var remoteItems = Dictionary(grouping: try await siblings(id), by: \.name)
            var issues: [String] = []
            for url in contents {
                try Task.checkCancellation()
                let name = url.lastPathComponent
                let path = relative + name
                if isCatalogPath(path) && !issues.isEmpty { continue }
                do {
                    let values = try url.resourceValues(forKeys: keys)
                    guard values.isSymbolicLink != true else { continue }
                    progress(path)
                    let matches = remoteItems.removeValue(forKey: name) ?? []
                    guard matches.count <= 1 else { throw CloudError.invalidPath }
                    let existing = matches.first
                    if values.isDirectory == true {
                        let folderID: String
                        if let existing {
                            guard existing.mimeType == Self.folderType else { throw CloudError.invalidPath }
                            folderID = existing.id
                        } else {
                            folderID = try await createDirectory(name, parent: id)
                        }
                        issues += try await publishDirectory(url, to: folderID, relative: path + "/", progress: progress)
                    } else if values.isRegularFile == true {
                        if let existing, existing.mimeType.hasPrefix(Self.workspacePrefix) { throw CloudError.invalidPath }
                        try await upload(url, name: name, parent: id, existing: existing)
                    }
                } catch {
                    try Task.checkCancellation()
                    issues.append("\(path): \(error.localizedDescription)")
                }
            }
            return issues
        }

        func listDirectory(_ id: String, prefix: String) async throws -> [String] {
            var files: [String] = []
            let grouped = Dictionary(grouping: try await siblings(id), by: \.name)
            for (name, items) in grouped {
                try Task.checkCancellation()
                guard items.count == 1, let item = items.first else { throw CloudError.invalidPath }
                let path = prefix + name
                _ = try pathComponents(path)
                if item.mimeType == Self.folderType {
                    files += try await listDirectory(item.id, prefix: path + "/")
                } else {
                    files.append(path)
                }
            }
            return files.sorted()
        }

        func delete(_ item: Item) async throws {
            // Trash rather than permanently delete so a user can recover accidental removals.
            var request = try makeRequest("PATCH", path: "/drive/v3/files/" + encoded(item.id),
                                          query: [URLQueryItem(name: "supportsAllDrives", value: "true")])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{\"trashed\":true}".utf8)
            let (data, response) = try await session.data(for: request)
            _ = try check(response, data: data)
        }

        private func createDirectory(_ name: String, parent: String) async throws -> String {
            var request = try makeRequest("POST", path: "/drive/v3/files", query: [
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "fields", value: Self.itemFields)
            ])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "name": name,
                "parents": [parent],
                "mimeType": Self.folderType
            ])
            let item: Item = try await decode(request)
            return item.id
        }

        private func upload(_ file: URL, name: String, parent: String, existing: Item?) async throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.intValue, size >= 0 else { throw CloudError.invalidPath }
            let digest = try hex(digestFile(file))
            if let existing, existing.size.flatMap(Int.init) == size, existing.sha256Checksum?.lowercased() == digest { return }
            let path = "/upload/drive/v3/files" + (existing.map { "/" + encoded($0.id) } ?? "")
            var initiation = try makeRequest(existing == nil ? "POST" : "PATCH", path: path, query: [
                URLQueryItem(name: "uploadType", value: "resumable"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "fields", value: Self.itemFields)
            ])
            initiation.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            initiation.setValue("application/octet-stream", forHTTPHeaderField: "X-Upload-Content-Type")
            initiation.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
            let metadata: [String: Any] = existing == nil ? ["name": name, "parents": [parent]] : ["name": name]
            initiation.httpBody = try JSONSerialization.data(withJSONObject: metadata)
            let (responseData, response) = try await session.data(for: initiation)
            let http = try check(response, data: responseData)
            guard let location = http.value(forHTTPHeaderField: "Location"), let url = URL(string: location),
                  url.scheme == "https", let host = url.host?.lowercased(),
                  host == "www.googleapis.com" || host.hasSuffix(".googleapis.com") else {
                throw CloudError.invalidResponse
            }
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue(String(size), forHTTPHeaderField: "Content-Length")
            let (data, result) = try await session.upload(for: request, fromFile: file)
            _ = try check(result, data: data)
            let written = try JSONDecoder().decode(Item.self, from: data)
            guard written.size.flatMap(Int.init) == size else { throw CloudError.integrity }
            if let checksum = written.sha256Checksum {
                guard checksum.lowercased() == digest else { throw CloudError.integrity }
            } else {
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: scratch) }
                try await get(written, to: scratch)
                guard try hex(digestFile(scratch)) == digest else { throw CloudError.integrity }
            }
        }

        private func decode<T: Decodable>(_ request: URLRequest) async throws -> T {
            let (data, response) = try await session.data(for: request)
            _ = try check(response, data: data)
            return try JSONDecoder().decode(T.self, from: data)
        }

        private func makeRequest(
            _ method: String,
            path: String,
            query: [URLQueryItem] = []
        ) throws -> URLRequest {
            var components = URLComponents()
            components.scheme = "https"
            components.host = "www.googleapis.com"
            components.percentEncodedPath = path
            if !query.isEmpty { components.queryItems = query }
            guard let url = components.url else { throw CloudError.invalidConfiguration }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            return request
        }

        private func parseDate(_ value: String) -> Date? {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        }

        private func escapedQuery(_ value: String) -> String {
            value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        }

        private func safeFilename(_ raw: String, maxBytes: Int = 225) -> String {
            let unacceptable = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
            let cleaned = raw.components(separatedBy: unacceptable).joined(separator: "_")
            guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else { return "Google Drive" }
            var visible = ""
            var size = 0
            for character in cleaned {
                let nextSize = String(character).utf8.count
                guard size + nextSize <= maxBytes else { break }
                visible.append(character)
                size += nextSize
            }
            return visible.isEmpty ? "Google Drive" : visible
        }

        private func workspaceExport(_ mime: String) -> (mime: String, ext: String, operationOnly: Bool)? {
            switch mime {
            case "application/vnd.google-apps.document":
                return ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "docx", false)
            case "application/vnd.google-apps.spreadsheet":
                return ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "xlsx", false)
            case "application/vnd.google-apps.presentation":
                return ("application/vnd.openxmlformats-officedocument.presentationml.presentation", "pptx", false)
            case "application/vnd.google-apps.drawing":
                return ("image/png", "png", false)
            case "application/vnd.google-apps.script":
                return ("application/vnd.google-apps.script+json", "json", false)
            case "application/vnd.google-apps.vid":
                return ("video/mp4", "mp4", true)
            case "application/vnd.google-apps.form":
                return ("application/zip", "zip", true)
            case "application/vnd.google-apps.site":
                return ("text/raw", "txt", true)
            case "application/vnd.google-apps.jam":
                return ("application/pdf", "pdf", true)
            default:
                return nil
            }
        }
    }

    static func listFiles(_ configuration: Configuration, under relativePath: String) async throws -> [String] {
        let parts = relativePath.isEmpty ? [] : try pathComponents(relativePath)
        let relativePrefix = parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
        switch configuration.kind {
        case .amazonS3:
            let client = try S3(configuration, credentials: loadCredentials(for: configuration))
            var paths: [String] = []
            var continuation: String?
            var visitedCursors = Set<String>()
            repeat {
                try Task.checkCancellation()
                let page = try await client.list(continuation: continuation, under: relativePrefix)
                for object in page.objects where !object.key.hasSuffix("/") {
                    let path = String(object.key.dropFirst(client.directoryPrefix.count))
                    _ = try pathComponents(path)
                    paths.append(path)
                }
                continuation = page.continuation
                if let continuation, !visitedCursors.insert(continuation).inserted {
                    throw CloudError.invalidResponse
                }
            } while continuation != nil
            return paths.sorted()
        case .googleDrive:
            let client = try await driveClient(configuration)
            var parent = try await client.baseDirectory(create: false)
            for part in parts {
                guard let directory = try await client.find(part, parent: parent, directory: true) else {
                    return []
                }
                parent = directory.id
            }
            return try await client.listDirectory(parent, prefix: relativePrefix)
        }
    }

    static func deleteFile(_ configuration: Configuration, relativePath: String) async throws {
        let parts = try pathComponents(relativePath)
        guard parts.count >= 3, parts[0] == "Sauvilo", ["Versions", "Catalog", "Trash"].contains(parts[1]) else {
            throw CloudError.invalidPath
        }
        switch configuration.kind {
        case .amazonS3:
            let client = try S3(configuration, credentials: loadCredentials(for: configuration))
            try await client.delete(key: client.directoryPrefix + relativePath)
        case .googleDrive:
            let client = try await driveClient(configuration)
            var parent = try await client.baseDirectory(create: false)
            for part in parts.dropLast() {
                guard let directory = try await client.find(part, parent: parent, directory: true) else { return }
                parent = directory.id
            }
            guard let name = parts.last,
                  let item = try await client.find(name, parent: parent, directory: false) else { return }
            try await client.delete(item)
        }
    }

    static func authorizeGoogle(clientID: String, clientSecret: String, writeAccess: Bool) async throws -> Credentials {
        let scope = writeAccess ? "https://www.googleapis.com/auth/drive" : "https://www.googleapis.com/auth/drive.readonly"
        return try await authorizeGoogle(clientID: clientID, clientSecret: clientSecret, scope: scope)
    }

    static func authorizeGmail(clientID: String, clientSecret: String) async throws -> Credentials {
        try await authorizeGoogle(clientID: clientID, clientSecret: clientSecret,
                                  scope: "https://www.googleapis.com/auth/gmail.readonly")
    }

    private static func authorizeGoogle(clientID: String, clientSecret: String, scope: String) async throws -> Credentials {
        let clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clientID.hasSuffix(".apps.googleusercontent.com"), !clientSecret.isEmpty else {
            throw CloudError.invalidConfiguration
        }
        let verifier = try randomToken()
        let state = try randomToken()
        let callback = try GoogleCallback()
        let result = try await callback.receive(state: state) { redirect in
            var components = URLComponents()
            components.scheme = "https"
            components.host = "accounts.google.com"
            components.path = "/o/oauth2/v2/auth"
            components.queryItems = [
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "redirect_uri", value: redirect),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: scope),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent"),
                URLQueryItem(name: "code_challenge", value: webSafe(Data(SHA256.hash(data: Data(verifier.utf8))))),
                URLQueryItem(name: "code_challenge_method", value: "S256")
            ]
            return components.url
        }
        let token = try await googleToken([
            ("grant_type", "authorization_code"),
            ("client_id", clientID),
            ("client_secret", clientSecret),
            ("redirect_uri", result.redirect),
            ("code", result.code),
            ("code_verifier", verifier)
        ])
        guard let refresh = token.refreshToken, !refresh.isEmpty else { throw CloudError.authorizationCallback }
        return Credentials(accessToken: token.accessToken, refreshToken: refresh, clientID: clientID, clientSecret: clientSecret)
    }

    private static func randomToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw CloudError.authorizationCallback
        }
        return webSafe(Data(bytes))
    }

    private static func webSafe(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private final class GoogleCallback: @unchecked Sendable {
        private typealias Reply = (code: String, redirect: String)
        private let queue = DispatchQueue(label: "com.sauvilo.backup.google-callback")
        private let listener: NWListener
        private var continuation: CheckedContinuation<Reply, Error>?
        private var result: Result<Reply, Error>?
        private var connections: [ObjectIdentifier: NWConnection] = [:]
        private var timeout: DispatchWorkItem?

        init() throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
        }

        func receive(state: String, authorizationURL: @escaping @Sendable (String) -> URL?) async throws -> (code: String, redirect: String) {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async {
                        if let result = self.result {
                            continuation.resume(with: result)
                            return
                        }
                        self.continuation = continuation
                        self.start(state: state, authorizationURL: authorizationURL)
                    }
                }
            } onCancel: {
                self.queue.async { self.finish(.failure(CancellationError())) }
            }
        }

        private func start(state: String, authorizationURL: @escaping @Sendable (String) -> URL?) {
            let timeout = DispatchWorkItem { [weak self] in self?.finish(.failure(CloudError.authorizationCallback)) }
            self.timeout = timeout
            queue.asyncAfter(deadline: .now() + .seconds(180), execute: timeout)
            listener.stateUpdateHandler = { [weak self] listenerState in
                guard let self else { return }
                switch listenerState {
                case .ready:
                    guard let redirect = self.redirect, let url = authorizationURL(redirect) else {
                        self.finish(.failure(CloudError.authorizationCallback))
                        return
                    }
                    Task { @MainActor in
                        if !NSWorkspace.shared.open(url) {
                            self.queue.async { self.finish(.failure(CloudError.authorizationCallback)) }
                        }
                    }
                case .failed(let error):
                    self.finish(.failure(error))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else {
                    connection.cancel()
                    return
                }
                self.connections[ObjectIdentifier(connection)] = connection
                connection.start(queue: self.queue)
                self.read(connection, expecting: state, received: Data())
            }
            listener.start(queue: queue)
        }

        private var redirect: String? {
            listener.port.map { "http://127.0.0.1:\($0.rawValue)/google/oauth2" }
        }

        private func read(_ connection: NWConnection, expecting state: String, received: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] next, _, closed, error in
                guard let self else { connection.cancel(); return }
                var buffer = received
                buffer.append(next ?? Data())
                if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                    self.process(buffer, expecting: state, using: connection)
                } else if closed || error != nil || buffer.count > 16_384 {
                    self.close(connection)
                } else {
                    self.read(connection, expecting: state, received: buffer)
                }
            }
        }

        private func process(_ request: Data, expecting state: String, using connection: NWConnection) {
            let requestLine = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
            let fields = requestLine.split(separator: " ")
            guard fields.count == 3, fields[0] == "GET", fields[1].hasPrefix("/google/oauth2?"),
                  let components = URLComponents(string: "http://127.0.0.1" + fields[1]),
                  let query = components.queryItems,
                  query.first(where: { $0.name == "state" })?.value == state,
                  let redirect else {
                reply(to: connection, status: "400 Bad Request", success: false, result: nil)
                return
            }
            if let code = query.first(where: { $0.name == "code" })?.value, !code.isEmpty {
                reply(to: connection, status: "200 OK", success: true, result: .success((code, redirect)))
            } else {
                reply(to: connection, status: "200 OK", success: false, result: .failure(CloudError.authorizationCancelled))
            }
        }

        private func reply(to connection: NWConnection, status: String, success: Bool, result: Result<Reply, Error>?) {
            let french = SauviloLocale.french
            let text = if success {
                french ? "Autorisation reçue. Tu peux revenir à Sauvilo." : "Authorization received. You can return to Sauvilo."
            } else {
                french ? "L’autorisation Google n’a pas abouti." : "Google authorization could not be completed."
            }
            let body = "<!doctype html><meta charset=utf-8><title>Sauvilo</title><p>\(text)</p>"
            let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
                self?.close(connection)
                if let result { self?.finish(result) }
            })
        }

        private func close(_ connection: NWConnection) {
            connections.removeValue(forKey: ObjectIdentifier(connection))
            connection.cancel()
        }

        private func finish(_ result: Result<Reply, Error>) {
            guard self.result == nil else { return }
            self.result = result
            timeout?.cancel()
            timeout = nil
            listener.cancel()
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
            continuation?.resume(with: result)
            continuation = nil
        }
    }
}
