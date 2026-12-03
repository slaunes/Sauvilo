import CryptoKit
import Foundation

@main
struct Smoke {
    private static let files = FileManager.default

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let plain = root.appendingPathComponent("Plain")
        let encrypted = root.appendingPathComponent("Encrypted")
        try files.createDirectory(at: plain, withIntermediateDirectories: true)
        try files.createDirectory(at: encrypted, withIntermediateDirectories: true)
        let name = "Photos/Été\n2026\\copie.txt"
        let file = plain.appendingPathComponent(name)
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = Data("Synthetic sample contents".utf8)
        try payload.write(to: file)
        let run = BackupRun(destinationID: UUID(), destinationName: "Synthetic", mode: .incremental)
        let folderName = "2026-11-18 09.00.00"
        let entry = BackupEntry(sourceID: UUID(), sourceName: "Private original source",
                                path: "Private original name.txt", size: Int64(payload.count),
                                modified: Date(timeIntervalSince1970: 1600000000),
                                checksum: try ArchiveCrypto.checksum(file),
                                storedPath: "Versions/\(folderName)/\(name)")
        let point = Snapshot(run: run, entries: [entry], localFolder: folderName)
        try PortableManifest.write(point, into: plain, salt: nil, key: nil)
        let lines = try String(contentsOf: plain.appendingPathComponent("manifest.jsonl"), encoding: .utf8)
            .split(separator: "\n")
        precondition(lines.count == 2)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decodedEntry = try decoder.decode(BackupEntry.self, from: Data(lines[1].utf8))
        precondition(decodedEntry == entry)
        try checkSums(in: plain)

        let salt = try ArchiveCrypto.randomSalt()
        let key = SymmetricKey(data: Data(repeating: 42, count: 32))
        let encryptedFile = encrypted.appendingPathComponent(UUID().uuidString)
        _ = try ArchiveCrypto.copy(file, to: encryptedFile, key: key)
        var encryptedEntry = entry
        encryptedEntry.storedPath = "Versions/\(folderName)/\(encryptedFile.lastPathComponent)"
        encryptedEntry.salt = salt
        let privatePoint = Snapshot(run: run, entries: [encryptedEntry], localFolder: folderName)
        try PortableManifest.write(privatePoint, into: encrypted, salt: salt, key: key)
        precondition(!files.fileExists(atPath: encrypted.appendingPathComponent("manifest.jsonl").path))
        let container = try Data(contentsOf: encrypted.appendingPathComponent("manifest.jsonl.encrypted.json"))
        let envelope = try decoder.decode(StoredCatalog.self, from: container)
        let opened = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.payload), using: key)
        let restoredLines = String(decoding: opened, as: UTF8.self).split(separator: "\n")
        precondition(restoredLines.count == 2)
        let decodedEncryptedEntry = try decoder.decode(BackupEntry.self, from: Data(restoredLines[1].utf8))
        precondition(decodedEncryptedEntry == encryptedEntry)
        for item in try files.contentsOfDirectory(at: encrypted, includingPropertiesForKeys: nil) {
            let bytes = try Data(contentsOf: item)
            precondition(bytes.range(of: Data(entry.path.utf8)) == nil)
            precondition(bytes.range(of: Data(entry.sourceName.utf8)) == nil)
        }
        try checkSums(in: encrypted)

        let invalid = root.appendingPathComponent("Invalid")
        try files.createDirectory(at: invalid, withIntermediateDirectories: true)
        var badEntry = entry
        badEntry.storedPath = "Versions/other/../escape"
        do {
            try PortableManifest.write(Snapshot(run: run, entries: [badEntry], localFolder: folderName),
                                       into: invalid, salt: nil, key: nil)
            fatalError("Traversal should be rejected")
        } catch { }

        let linked = root.appendingPathComponent("Linked")
        try files.createDirectory(at: linked, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: linked.appendingPathComponent("Photos"), withDestinationURL: file.deletingLastPathComponent())
        do {
            try PortableManifest.write(point, into: linked, salt: nil, key: nil)
            fatalError("Symlinks should be rejected")
        } catch { }

        let mixed = root.appendingPathComponent("Mixed")
        try files.createDirectory(at: mixed, withIntermediateDirectories: true)
        do {
            try PortableManifest.write(point, into: mixed, salt: salt, key: key)
            fatalError("Encrypted manifest must not expose paths through mixed plaintext checksums")
        } catch { }
        print("PASS: local portable manifest regressions (JSONL, escaping, encrypted privacy, symlink/mixed/traversal rejection)")

        let archiveRoot = root.appendingPathComponent("Remote/Sauvilo")
        let manifestFolder = archiveRoot.appendingPathComponent("Manifests/\(run.id.uuidString)")
        try files.createDirectory(at: manifestFolder, withIntermediateDirectories: true)
        let remoteFile = archiveRoot.appendingPathComponent(entry.storedPath)
        try files.createDirectory(at: remoteFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: remoteFile)
        var remoteDirectory = entry
        remoteDirectory.path = "Empty Folder"
        remoteDirectory.storedPath = "Versions/\(folderName)/Photos/Empty Folder"
        remoteDirectory.isDirectory = true
        remoteDirectory.checksum = ""
        remoteDirectory.size = 0
        let remotePoint = Snapshot(run: run, entries: [entry, remoteDirectory], localFolder: nil)
        try PortableManifest.writeRemote(remotePoint, into: manifestFolder, salt: nil, key: nil)
        try checkSums(in: archiveRoot, list: "Manifests/\(run.id.uuidString)/SHA256SUMS")
        let remoteReadme = try String(contentsOf: manifestFolder.appendingPathComponent("README-Recovery.txt"), encoding: .utf8)
        precondition(remoteReadme.contains("Manifests/\(run.id.uuidString)/SHA256SUMS"))
        precondition(remoteReadme.contains("directoryMetadata") && remoteReadme.contains("isDirectory=true"))
        let remoteManifest = try String(contentsOf: manifestFolder.appendingPathComponent("manifest.jsonl"), encoding: .utf8)
        let remoteRecords = remoteManifest.split(separator: "\n")
        precondition(remoteRecords.count == 3)
        checkEqual(try decoder.decode(BackupEntry.self, from: Data(remoteRecords[1].utf8)), entry)
        checkEqual(try decoder.decode(BackupEntry.self, from: Data(remoteRecords[2].utf8)), remoteDirectory)
        precondition(!files.fileExists(atPath: archiveRoot.appendingPathComponent(remoteDirectory.storedPath).path))
        print("PASS: remote JSONL, root-relative shasum including escaped names, directory metadata without payload")

        let encryptedRoot = root.appendingPathComponent("RemoteEncrypted/Sauvilo")
        let encryptedMetadata = encryptedRoot.appendingPathComponent("Manifests/\(run.id.uuidString)")
        try files.createDirectory(at: encryptedMetadata, withIntermediateDirectories: true)
        try PortableManifest.writeRemote(privatePoint, into: encryptedMetadata, salt: salt, key: key)
        try checkSums(in: encryptedRoot, list: "Manifests/\(run.id.uuidString)/SHA256SUMS")
        let remoteSealed = try Data(contentsOf: encryptedMetadata.appendingPathComponent("manifest.jsonl.encrypted.json"))
        let remoteEnvelope = try decoder.decode(StoredCatalog.self, from: remoteSealed)
        let remotePlaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: remoteEnvelope.payload), using: key)
        let remoteEncryptedRecords = String(decoding: remotePlaintext, as: UTF8.self).split(separator: "\n")
        checkEqual(try decoder.decode(BackupEntry.self, from: Data(remoteEncryptedRecords[1].utf8)), encryptedEntry)
        let remoteSums = try String(contentsOf: encryptedMetadata.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        precondition(remoteSums.split(separator: "\n").count == 2)
        precondition(!remoteSums.contains(entry.checksum))
        let encryptedReadme = try String(contentsOf: encryptedMetadata.appendingPathComponent("README-Recovery.txt"), encoding: .utf8)
        precondition(encryptedReadme.contains("Ciphertext object hashes are unavailable"))
        precondition(!encryptedReadme.contains("actual encrypted files stored on disk"))
        for item in try files.contentsOfDirectory(at: encryptedMetadata, includingPropertiesForKeys: nil) {
            let bytes = try Data(contentsOf: item)
            precondition(bytes.range(of: Data(entry.path.utf8)) == nil)
            precondition(bytes.range(of: Data(entry.sourceName.utf8)) == nil)
        }
        print("PASS: encrypted remote JSONL decrypts exactly, metadata-only checksums, no payload reads or plaintext leakage")

        let trash = root.appendingPathComponent("Trash")
        try files.createDirectory(at: trash, withIntermediateDirectories: true)
        let trashFile = trash.appendingPathComponent(name)
        try files.createDirectory(at: trashFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: trashFile)
        var trashEntry = entry
        let trashPrefix = "Trash/2026-11-18/Version mise de côté"
        trashEntry.storedPath = "\(trashPrefix)/\(name)"
        var trashRun = run
        trashRun.isTrash = true
        let trashPoint = Snapshot(run: trashRun, entries: [trashEntry], localFolder: nil, trashFolder: trashPrefix)
        try PortableManifest.write(trashPoint, into: trash, salt: nil, key: nil)
        try checkSums(in: trash)
        let trashReadme = try String(contentsOf: trash.appendingPathComponent("README-Recovery.txt"), encoding: .utf8)
        precondition(trashReadme.contains("\(trashPrefix)/"))
        let trashJSONL = try String(contentsOf: trash.appendingPathComponent("manifest.jsonl"), encoding: .utf8).split(separator: "\n")
        checkEqual(try decoder.decode(BackupEntry.self, from: Data(trashJSONL[1].utf8)), trashEntry)
        print("PASS: local dated Trash with three-component prefix, portable restore instructions and hashes")

        let badRemote = root.appendingPathComponent("BadRemote")
        try files.createDirectory(at: badRemote, withIntermediateDirectories: true)
        var invalidRemoteEntry = entry
        invalidRemoteEntry.storedPath = "Versions/../escape"
        do {
            try PortableManifest.writeRemote(Snapshot(run: run, entries: [invalidRemoteEntry]), into: badRemote, salt: nil, key: nil)
            fatalError("Remote traversal should be rejected")
        } catch { }
        invalidRemoteEntry = entry
        invalidRemoteEntry.checksum = String(repeating: "a", count: 63) + "\n"
        do {
            try PortableManifest.writeRemote(Snapshot(run: run, entries: [invalidRemoteEntry]), into: badRemote, salt: nil, key: nil)
            fatalError("Invalid checksum should be rejected")
        } catch { }
        print("PASS: remote traversal and malformed checksum rejected before writing metadata")
    }

    private static func checkEqual<T: Equatable>(_ first: T, _ second: T) { precondition(first == second) }

    private static func checkSums(in folder: URL, list: String = "SHA256SUMS") throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        process.arguments = ["-a", "256", "-c", list, "--strict"]
        process.currentDirectoryURL = folder
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.standardError
        try process.run()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0)
    }
}
