import CryptoKit
import Darwin
import Foundation

enum TransferPolicy {
    @TaskLocal static var bytesPerSecond: Int64 = 0
}

enum FileTransfer {
    private struct Partial: Codable, Equatable {
        var source: String
        var size: Int64
        var modified: Date?
        var created: Date?
    }

    static func copy(_ source: URL, to target: URL,
                     checkpoint: @escaping () async throws -> Void) async throws -> String {
        let files = FileManager.default
        let metadata = try files.attributesOfItem(atPath: source.path)
        guard metadata[.type] as? FileAttributeType == .typeRegular,
              let size = (metadata[.size] as? NSNumber)?.int64Value else {
            throw SillageError("Le fichier source n’est pas lisible.", "The source file is not readable.")
        }
        let expected = Partial(source: source.standardizedFileURL.path, size: size,
                               modified: metadata[.modificationDate] as? Date, created: metadata[.creationDate] as? Date)
        let token = SHA256.hash(data: Data(target.lastPathComponent.utf8)).map { String(format: "%02x", $0) }.joined()
        let pending = target.deletingLastPathComponent().appendingPathComponent(".transfer-\(token)")
        let state = pending.appendingPathExtension("json")
        for url in [target, pending, state] {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw SillageError("Chemin de transfert invalide.", "Invalid transfer path.")
            }
        }
        guard !files.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
        let stored = (try? Data(contentsOf: state)).flatMap { try? JSONDecoder().decode(Partial.self, from: $0) }
        if stored != expected {
            if files.fileExists(atPath: pending.path) { try files.removeItem(at: pending) }
            if files.fileExists(atPath: state.path) { try files.removeItem(at: state) }
        }
        try JSONEncoder().encode(expected).write(to: state, options: .atomic)
        if !files.fileExists(atPath: pending.path) {
            guard files.createFile(atPath: pending.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let reader = try FileHandle(forReadingFrom: source)
        let writer = try FileHandle(forUpdating: pending)
        defer { try? reader.close(); try? writer.close() }
        var offset = try writer.seekToEnd()
        if offset > UInt64(size) { try writer.truncate(atOffset: 0); offset = 0 }
        try reader.seek(toOffset: offset)
        let start = ContinuousClock.now
        var transferred: Int64 = 0
        var lastSync: Int64 = 0
        while let data = try reader.read(upToCount: 1024 * 1024), !data.isEmpty {
            try await checkpoint()
            try writer.write(contentsOf: data)
            transferred += Int64(data.count)
            if transferred - lastSync >= 8 * 1024 * 1024 {
                try writer.synchronize()
                lastSync = transferred
            }
            let rate = TransferPolicy.bytesPerSecond
            if rate > 0 {
                let elapsed = start.duration(to: .now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                let delay = Double(transferred) / Double(rate) - seconds
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            }
        }
        try writer.synchronize()
        try await checkpoint()
        let current = try files.attributesOfItem(atPath: source.path)
        guard (current[.size] as? NSNumber)?.int64Value == size, current[.modificationDate] as? Date == expected.modified else {
            throw SillageError("Le fichier a changé pendant le transfert.", "The file changed during transfer.")
        }
        let sourceHash = try ArchiveCrypto.checksum(source)
        let copiedHash = try ArchiveCrypto.checksum(pending)
        guard copiedHash == sourceHash else {
            try writer.truncate(atOffset: 0)
            throw SillageError("Le transfert partiel a échoué à la vérification. Relancez la copie.",
                               "The partial transfer failed verification. Retry the copy.")
        }
        // Preserve extended attributes, ACLs and file dates after a resumed byte transfer.
        guard copyfile(source.path, pending.path, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        try writer.close()
        try files.moveItem(at: pending, to: target)
        try? files.removeItem(at: state)
        return sourceHash
    }
}
