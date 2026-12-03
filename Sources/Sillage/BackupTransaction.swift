import CryptoKit
import Darwin
import Foundation

final class BackupTransaction {
    let folder: URL
    private let journal: URL
    private let lock: Int32
    private var lastCheckpoint = Date.distantPast
    var state: InterruptedBackup

    init(parent: URL, signature: String, run: BackupRun, localFolder: String?) throws {
        let files = FileManager.default
        try files.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lock = Darwin.open(parent.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(lock)
            throw SillageError("Une sauvegarde utilise déjà cette destination.", "Another backup is already using this destination.")
        }
        journal = parent.appendingPathComponent("Active.json")
        do {
            if (try? journal.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw CocoaError(.fileReadNoPermission)
            }
            let prior = (try? Data(contentsOf: journal)).flatMap { try? JSONDecoder().decode(InterruptedBackup.self, from: $0) }
            if var prior, prior.schemaVersion == 1, prior.configurationSignature == signature {
                prior.run.finished = nil
                prior.run.status = .failed
                prior.run.issues = []
                prior.run.failures = nil
                state = prior
            } else {
                if files.fileExists(atPath: journal.path) {
                    let abandoned = parent.appendingPathComponent("Interrupted-\(UUID().uuidString).json")
                    try files.moveItem(at: journal, to: abandoned)
                }
                state = InterruptedBackup(configurationSignature: signature, run: run, localFolder: localFolder)
            }
            folder = parent.appendingPathComponent(state.run.id.uuidString)
            if (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw CocoaError(.fileReadNoPermission)
            }
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(state).write(to: journal, options: .atomic)
        } catch {
            flock(lock, LOCK_UN)
            Darwin.close(lock)
            throw error
        }
    }

    deinit { flock(lock, LOCK_UN); Darwin.close(lock) }

    /// Full checkpoints are bounded in frequency; payloads and byte-transfer journals stay atomic independently.
    func checkpoint() throws {
        if Date().timeIntervalSince(lastCheckpoint) >= 1 { try save() }
    }

    func save() throws {
        try JSONEncoder().encode(state).write(to: journal, options: .atomic)
        let file = try FileHandle(forReadingFrom: journal)
        try file.synchronize()
        try file.close()
        lastCheckpoint = Date()
    }

    func finish() throws {
        let files = FileManager.default
        if files.fileExists(atPath: journal.path) { try files.removeItem(at: journal) }
        if files.fileExists(atPath: folder.path) { try files.removeItem(at: folder) }
    }

    static func signature(destination: BackupDestination, sources: [BackupSource], plan: BackupPlan) throws -> String {
        struct Configuration: Encodable {
            var destination: BackupDestination
            var sources: [BackupSource]
            var plan: BackupPlan
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Configuration(destination: destination, sources: sources, plan: plan))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
