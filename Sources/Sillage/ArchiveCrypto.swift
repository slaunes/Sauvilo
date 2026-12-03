import CommonCrypto
import CryptoKit
import Foundation
import Security

enum ArchiveCrypto {
    private static let chunkSize = 1024 * 1024
    private static let magic = Data("SILLAGE1".utf8)
    private static let keychainService = "com.sauvilo.backup.archive"
    private static let formatError = SillageError("Archive chiffrée illisible.", "Unreadable encrypted archive.")

    static func randomSalt() throws -> Data {
        var salt = Data(count: 32)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw statusError(status) }
        return salt
    }

    static func key(password: String, salt: Data) throws -> SymmetricKey {
        let bytes = Data(password.utf8)
        var derived = Data(count: 32)
        let status = bytes.withUnsafeBytes { passwordBuffer in
            salt.withUnsafeBytes { saltBuffer in
                derived.withUnsafeMutableBytes { output in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.bindMemory(to: Int8.self).baseAddress, bytes.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        output.bindMemory(to: UInt8.self).baseAddress, output.count)
                }
            }
        }
        guard status == kCCSuccess else { throw formatError }
        return SymmetricKey(data: derived)
    }

    static func password(for id: UUID) throws -> String? {
        var query = keychainQuery(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var output: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &output)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = output as? Data, let value = String(data: data, encoding: .utf8)
        else { throw statusError(status) }
        return value
    }

    static func savePassword(_ password: String, for id: UUID) throws {
        guard !password.isEmpty else { throw SillageError("Saisissez un mot de passe.", "Enter a password.") }
        let query = keychainQuery(id)
        let updates = [kSecValueData as String: Data(password.utf8)]
        var status = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(updates, uniquingKeysWith: { _, second in second }) as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw statusError(status) }
    }

    private static func keychainQuery(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
         kSecAttrAccount as String: id.uuidString]
    }

    private static func statusError(_ status: OSStatus) -> Error {
        SillageError("Erreur du trousseau ou du système (\(status)).", "Keychain or system error (\(status)).")
    }

    static func checksum(_ url: URL) throws -> String {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var hash = SHA256()
        while let bytes = try reader.read(upToCount: chunkSize), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return hex(hash.finalize())
    }

    static func copy(_ source: URL, to destination: URL, key: SymmetricKey?) throws -> String {
        guard let key else {
            try FileManager.default.copyItem(at: source, to: destination)
            return try checksum(source)
        }
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw formatError }
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        try writer.write(contentsOf: magic)
        var hash = SHA256()
        var index: UInt64 = 0
        while let bytes = try reader.read(upToCount: chunkSize), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
            let sealed = try AES.GCM.seal(bytes, using: key, authenticating: bytesFor(index))
            guard let payload = sealed.combined else { throw formatError }
            try writer.write(contentsOf: bytesFor(UInt32(payload.count)))
            try writer.write(contentsOf: payload)
            index += 1
        }
        let end = try AES.GCM.seal(Data(), using: key, authenticating: bytesFor(index))
        guard let endPayload = end.combined else { throw formatError }
        try writer.write(contentsOf: bytesFor(UInt32(endPayload.count)))
        try writer.write(contentsOf: endPayload)
        try writer.synchronize()
        return hex(hash.finalize())
    }

    static func readEncrypted(_ source: URL, to destination: URL?, key: SymmetricKey) throws -> String {
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        guard try reader.read(upToCount: magic.count) == magic else { throw formatError }
        var writer: FileHandle?
        if let destination {
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw formatError }
            writer = try FileHandle(forWritingTo: destination)
        }
        defer { try? writer?.close() }
        var hash = SHA256()
        var index: UInt64 = 0
        while true {
            try Task.checkCancellation()
            guard let header = try reader.read(upToCount: 4), header.count == 4 else { throw formatError }
            let length = header.reduce(0) { ($0 << 8) | Int($1) }
            guard (28...(chunkSize + 28)).contains(length),
                  let payload = try reader.read(upToCount: length), payload.count == length else { throw formatError }
            let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: payload), using: key,
                                             authenticating: bytesFor(index))
            if plaintext.isEmpty {
                guard try reader.read(upToCount: 1)?.isEmpty != false else { throw formatError }
                try writer?.synchronize()
                return hex(hash.finalize())
            }
            hash.update(data: plaintext)
            try writer?.write(contentsOf: plaintext)
            index += 1
        }
    }

    private static func bytesFor<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
