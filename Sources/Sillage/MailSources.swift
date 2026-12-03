import AppKit
import CryptoKit
import Foundation

/// Read-only Mail automation. No account credentials, compose/send/move/delete commands are used.
enum MailSources {
    struct Account: Codable, Sendable {
        var id: String
        var name: String
        var iCloud: Bool
    }
    struct Mailbox: Codable {
        var id: UUID
        var accountID: String
        var components: [String]
        var messageCount: Int
    }
    struct Attachment: Codable, Sendable {
        var id: String
        var name: String
        var mimeType: String
        var downloaded: Bool
        var storedFile: String?
        var checksum: String?
    }
    struct Message: Codable {
        var id: UUID
        var localIdentifier: Int
        var messageIdentifier: String
        var mailboxID: UUID
        var subject: String
        var sender: String
        var received: Date?
        var sent: Date?
        var read: Bool
        var flagged: Bool
        var rawSourceEncoding = "UTF-8 representation of the raw message source exposed by Apple Mail; original server octets are not guaranteed."
        var attachments: [Attachment]
        var sourceChecksum: String
    }
    struct MailArchive: Codable {
        var schemaVersion = 1
        var accounts: [Account]
        var mailboxes: [Mailbox]
        var messageCount: Int
        var issues: [String]
    }

    struct RawMailbox: Sendable {
        var components: [String]
        var messageIDs: [Int]
    }
    struct MailboxEnumeration: Sendable {
        var rows: [RawMailbox]
        var issues: [String]
    }
    private struct RawMessage: Sendable {
        var source: String
        var subject: String
        var sender: String
        var received: Date?
        var sent: Date?
        var messageIdentifier: String
        var read: Bool
        var flagged: Bool
        var attachments: [Attachment]
    }

    static func availableAccounts() async throws -> [AppleAccountOption] {
        try await accounts().map { AppleAccountOption(id: $0.id, name: $0.name + ($0.iCloud ? " · iCloud" : "")) }
    }

    static func stage(into folder: URL, icloudOnly: Bool = false, containerIDs: [String]? = nil,
                      progress: @escaping (String) async throws -> Void) async throws -> [String] {
        let fm = FileManager.default
        let all = try await accounts()
        let selected: [Account]
        if let containerIDs, !containerIDs.isEmpty {
            let wanted = Set(containerIDs)
            guard wanted.isSubset(of: Set(all.map(\.id))) else { throw error("Le compte Mail choisi est introuvable. Choisissez-le à nouveau.", "The selected Mail account is unavailable. Select it again.") }
            selected = all.filter { wanted.contains($0.id) }
        } else if icloudOnly {
            selected = all.filter(\.iCloud)
            guard !selected.isEmpty else { throw error("Aucun compte iCloud n’est configuré dans Mail. Configurez Mail ou choisissez un export MBOX guidé.", "Mail has no configured iCloud account. Configure Mail or choose the guided MBOX export.") }
        } else { selected = all }
        guard !selected.isEmpty else { throw error("Aucun compte accessible dans Mail.", "No accessible Mail accounts.") }
        let parent = folder.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let pending = parent.appendingPathComponent(".sauvilo-mail-\(UUID().uuidString)")
        try fm.createDirectory(at: pending, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: pending) }
        let registry = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sauvilo/MailIdentity/Registry.json")
        let scope = try PhotoIdentityStore.localLibraryScope(registryURL: registry)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        var mailboxes: [Mailbox] = []
        var issues: [String] = []
        var count = 0
        for account in selected {
            try await progress(account.name)
            let listing = try await readMailboxes(accountID: account.id)
            issues += listing.issues.map { "\(account.name): " + $0 }
            let rows = listing.rows
            var seenPaths = Set<[String]>()
            for row in rows {
                try Task.checkCancellation()
                let components = row.components
                guard !components.isEmpty, seenPaths.insert(components).inserted else { throw malformed }
                let boxIdentity = account.id + "/mailbox/" + components.map { Data($0.utf8).base64EncodedString() }.joined(separator: "/")
                let boxRecord = try PhotoIdentityStore.resolve([PhotoIdentityInput(localIdentifier: boxIdentity)], registryURL: registry, localScope: scope)
                guard let boxID = boxRecord[boxIdentity]?.id else { throw malformed }
                let messageIDs = row.messageIDs
                guard Set(messageIDs).count == messageIDs.count else { throw malformed }
                let box = Mailbox(id: boxID, accountID: account.id, components: components, messageCount: messageIDs.count)
                mailboxes.append(box)
                let inputs = messageIDs.map { PhotoIdentityInput(localIdentifier: account.id + "/message/\($0)") }
                let identities = try PhotoIdentityStore.resolve(inputs, registryURL: registry, localScope: scope)
                let directory = pending.appendingPathComponent("Mailboxes/\(boxID.uuidString)")
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                try encoder.encode(box).write(to: directory.appendingPathComponent("Mailbox.json"), options: .atomic)
                for messageID in messageIDs {
                    try await progress(components.joined(separator: " / ") + " · \(count + 1)")
                    guard let ownID = identities[account.id + "/message/\(messageID)"]?.id else { throw malformed }
                    let messageFolder = directory.appendingPathComponent(ownID.uuidString)
                    try fm.createDirectory(at: messageFolder, withIntermediateDirectories: false)
                    do {
                        let value = try await readMessage(accountID: account.id, path: components, messageID: messageID)
                        let rawData = try messageData(value.source)
                        try rawData.write(to: messageFolder.appendingPathComponent("Message.eml"), options: .atomic)
                        var attachments: [Attachment] = []
                        for (index, attachment) in value.attachments.enumerated() {
                            let offset = index + 1
                            let identifier = attachment.id
                            let name = attachment.name
                            let mime = attachment.mimeType
                            let downloaded = attachment.downloaded
                            let filename = "Attachment-\(offset)-" + safeName(name)
                            let target = messageFolder.appendingPathComponent(filename)
                            var record = Attachment(id: identifier, name: name, mimeType: mime, downloaded: downloaded)
                            do {
                                try await progress(components.joined(separator: " / ") + " · " + name)
                                try await saveAttachment(accountID: account.id, path: components, messageID: messageID, attachmentID: identifier, to: target)
                                let attrs = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                                guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { throw malformed }
                                record.storedFile = filename
                                record.checksum = try ArchiveCrypto.checksum(target)
                                record.downloaded = true
                            } catch is CancellationError { throw CancellationError() }
                            catch {
                                try? fm.removeItem(at: target)
                                issues.append("\(account.name)/\(components.joined(separator: "/"))/\(messageID)/\(name): \(error.localizedDescription)")
                            }
                            attachments.append(record)
                        }
                        let record = Message(id: ownID, localIdentifier: messageID, messageIdentifier: value.messageIdentifier, mailboxID: boxID,
                            subject: value.subject, sender: value.sender, received: value.received, sent: value.sent,
                            read: value.read, flagged: value.flagged,
                            attachments: attachments, sourceChecksum: sha(rawData))
                        try encoder.encode(record).write(to: messageFolder.appendingPathComponent("Message.json"), options: .atomic)
                        if let date = value.received ?? value.sent { try fm.setAttributes([.modificationDate: date], ofItemAtPath: messageFolder.appendingPathComponent("Message.eml").path) }
                        count += 1
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        issues.append("\(account.name)/\(components.joined(separator: "/"))/\(messageID): \(error.localizedDescription)")
                        try? fm.removeItem(at: messageFolder)
                    }
                }
            }
        }
        try encoder.encode(MailArchive(accounts: selected, mailboxes: mailboxes, messageCount: count, issues: issues))
            .write(to: pending.appendingPathComponent("Mail-Catalog.json"), options: .atomic)
        try Data(instructions.utf8).write(to: pending.appendingPathComponent("README-Mail.txt"), options: .atomic)
        try Task.checkCancellation()
        // The containing directory is engine-owned staging, never a Mail data directory.
        if fm.fileExists(atPath: folder.path) {
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw malformed }
            let old = parent.appendingPathComponent(".sauvilo-mail-old-\(UUID().uuidString)")
            try fm.moveItem(at: folder, to: old)
            do { try fm.moveItem(at: pending, to: folder) }
            catch { try? fm.moveItem(at: old, to: folder); throw error }
            try? fm.removeItem(at: old)
        } else { try fm.moveItem(at: pending, to: folder) }
        return issues
    }

    @MainActor private static func accounts() throws -> [Account] {
        let value = try execute(accountsScript)
        var result: [Account] = []
        for index in indexes(value) {
            guard let row = value.atIndex(index), row.numberOfItems == 3,
                  let id = row.atIndex(1)?.stringValue, !id.isEmpty,
                  let name = row.atIndex(2)?.stringValue else { throw malformed }
            result.append(Account(id: id, name: name, iCloud: row.atIndex(3)?.booleanValue ?? false))
        }
        guard Set(result.map(\.id)).count == result.count else { throw malformed }
        return result.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
    @MainActor private static func readMailboxes(accountID: String) throws -> MailboxEnumeration {
        try decodeMailboxes(execute(mailboxesScript(accountID: accountID)), accountID: accountID)
    }

    /// Failed mailbox reads have their own structured channel. An inaccessible box is never an empty box.
    static func decodeMailboxes(_ response: NSAppleEventDescriptor, accountID: String) throws -> MailboxEnumeration {
        guard response.numberOfItems == 2, let rows = response.atIndex(1), let failed = response.atIndex(2) else { throw malformed }
        let decodedRows = try indexes(rows).map { index -> RawMailbox in
            guard let row = rows.atIndex(index), row.numberOfItems == 2,
                  let path = row.atIndex(1), let messages = row.atIndex(2) else { throw malformed }
            let components = try strings(path)
            guard !components.isEmpty else { throw malformed }
            let identifiers = try indexes(messages).map { position -> Int in
                guard let item = messages.atIndex(position) else { throw malformed }
                return try messageID(item)
            }
            return RawMailbox(components: components, messageIDs: identifiers)
        }
        let issues = try indexes(failed).map { index -> String in
            guard let row = failed.atIndex(index), row.numberOfItems == 4,
                  let path = row.atIndex(1), let operation = row.atIndex(2)?.stringValue,
                  let number = row.atIndex(3), let message = row.atIndex(4)?.stringValue else { throw malformed }
            let components = try strings(path)
            guard !components.isEmpty, !operation.isEmpty else { throw malformed }
            let code = try signedInteger(number)
            return "[\(accountID)] / \(components.joined(separator: " / ")) / \(operation) [\(code)]: \(message)"
        }
        return MailboxEnumeration(rows: decodedRows, issues: issues)
    }

    /// AppleEvent numeric payloads use native integer representation. Validate the complete payload
    /// rather than coercing a 64-bit descriptor through int32Value (which silently truncates).
    static func messageID(_ descriptor: NSAppleEventDescriptor) throws -> Int {
        let value = try signedInteger(descriptor)
        guard value > 0 else { throw malformed }
        return value
    }

    private static func signedInteger(_ descriptor: NSAppleEventDescriptor) throws -> Int {
        let bytes = descriptor.data
        let value: Int64
        switch descriptor.descriptorType {
        case typeSInt32:
            guard bytes.count == MemoryLayout<Int32>.size else { throw malformed }
            value = Int64(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        case typeSInt64:
            guard bytes.count == MemoryLayout<Int64>.size else { throw malformed }
            value = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) }
        default:
            // Do not round floating-point values or trust numeric-looking text/unsigned overflow.
            throw malformed
        }
        guard let result = Int(exactly: value) else { throw malformed }
        return result
    }

    @MainActor private static func readMessage(accountID: String, path: [String], messageID: Int) throws -> RawMessage {
        let value = try execute(messageScript(accountID: accountID, path: path, messageID: messageID))
        guard value.numberOfItems == 10, let raw = value.atIndex(1)?.stringValue,
              let subject = value.atIndex(2)?.stringValue, let sender = value.atIndex(3)?.stringValue,
              let messageIdentifier = value.atIndex(6)?.stringValue, let attachmentValue = value.atIndex(10) else { throw malformed }
        let attachments = try indexes(attachmentValue).map { offset -> Attachment in
            guard let item = attachmentValue.atIndex(offset), item.numberOfItems == 4,
                  let identifier = item.atIndex(1)?.stringValue, let name = item.atIndex(2)?.stringValue,
                  let mime = item.atIndex(3)?.stringValue else { throw malformed }
            return Attachment(id: identifier, name: name, mimeType: mime, downloaded: item.atIndex(4)?.booleanValue ?? false)
        }
        return RawMessage(source: raw, subject: subject, sender: sender, received: value.atIndex(4)?.dateValue,
            sent: value.atIndex(5)?.dateValue, messageIdentifier: messageIdentifier,
            read: value.atIndex(7)?.booleanValue ?? false, flagged: value.atIndex(8)?.booleanValue ?? false, attachments: attachments)
    }
    @MainActor private static func saveAttachment(accountID: String, path: [String], messageID: Int, attachmentID: String, to file: URL) throws {
        _ = try execute(attachmentScript(accountID: accountID, path: path, messageID: messageID, attachmentID: attachmentID, to: file))
    }
    private static func indexes(_ descriptor: NSAppleEventDescriptor) -> Range<Int> { 1..<(descriptor.numberOfItems + 1) }
    private static func strings(_ descriptor: NSAppleEventDescriptor) throws -> [String] {
        try indexes(descriptor).map { guard let text = descriptor.atIndex($0)?.stringValue else { throw malformed }; return text }
    }
    @MainActor private static func execute(_ source: String) throws -> NSAppleEventDescriptor {
        try Task.checkCancellation()
        guard let script = NSAppleScript(source: source) else { throw malformed }
        var details: NSDictionary?
        let result = script.executeAndReturnError(&details)
        if let details {
            let code = (details[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            if code == -1743 { throw error("Autorisez Sauvilo à lire Mail dans Réglages Système > Confidentialité et sécurité > Automatisation.", "Allow Sauvilo to read Mail in System Settings > Privacy & Security > Automation.") }
            let message = details[NSAppleScript.errorMessage] as? String ?? "AppleEvent"
            throw error("Export Mail incomplet (\(code)) : \(message)", "Mail export incomplete (\(code)): \(message)")
        }
        try Task.checkCancellation()
        return result
    }

    static let accountsScript = """
    tell application id "com.apple.mail"
        set output to {}
        repeat with a in accounts
            set end of output to {id of a, name of a, (account type of a is iCloud)}
        end repeat
        return output
    end tell
    """
    static func mailboxesScript(accountID: String) -> String {
        """
        on collectBoxes(boxList, prefixParts)
            set output to {}
            set readIssues to {}
            set boxIndex to 0
            tell application id "com.apple.mail"
                repeat with b in boxList
                    set boxIndex to boxIndex + 1
                    set currentPath to prefixParts & {"[inaccessible mailbox " & boxIndex & "]"}
                    set readableName to true
                    try
                        set currentPath to prefixParts & {name of b}
                    on error failureMessage number failureNumber
                        set end of readIssues to {currentPath, "name", failureNumber, failureMessage}
                        set readableName to false
                    end try
                    if readableName then
                        try
                            set messageIDs to id of every message of b
                            set end of output to {currentPath, messageIDs}
                        on error failureMessage number failureNumber
                            set end of readIssues to {currentPath, "messages", failureNumber, failureMessage}
                        end try
                        -- A virtual parent may reject its own messages but still contain readable descendants.
                        try
                            set nestedBoxes to mailboxes of b
                            if (count of nestedBoxes) > 0 then
                                set nestedResult to my collectBoxes(nestedBoxes, currentPath)
                                set output to output & (item 1 of nestedResult)
                                set readIssues to readIssues & (item 2 of nestedResult)
                            end if
                        on error failureMessage number failureNumber
                            set end of readIssues to {currentPath, "children", failureNumber, failureMessage}
                        end try
                    end if
                end repeat
            end tell
            return {output, readIssues}
        end collectBoxes
        with timeout of 120 seconds
            tell application id "com.apple.mail"
                set selectedAccount to account id \(literal(accountID))
                set boxes to mailboxes of selectedAccount
            end tell
            return my collectBoxes(boxes, {})
        end timeout
        """
    }
    private static func reference(accountID: String, path: [String], messageID: Int) -> String {
        var box = "account id " + literal(accountID)
        for component in path { box = "mailbox " + literal(component) + " of (" + box + ")" }
        return "«class mssg» id \(messageID) of (\(box))"
    }
    static func messageScript(accountID: String, path: [String], messageID: Int) -> String {
        """
        with timeout of 120 seconds
            tell application id "com.apple.mail"
                set m to \(reference(accountID: accountID, path: path, messageID: messageID))
                set attachmentsInfo to {}
                repeat with a in mail attachments of m
                    set end of attachmentsInfo to {id of a, name of a, MIME type of a, downloaded of a}
                end repeat
                set messageIdentifier to message id of m
                if messageIdentifier is missing value then set messageIdentifier to ""
                return {source of m, subject of m, sender of m, date received of m, date sent of m, messageIdentifier, read status of m, flagged status of m, message size of m, attachmentsInfo}
            end tell
        end timeout
        """
    }
    static func attachmentScript(accountID: String, path: [String], messageID: Int, attachmentID: String, to file: URL) -> String {
        """
        with timeout of 120 seconds
            tell application id "com.apple.mail"
                set m to \(reference(accountID: accountID, path: path, messageID: messageID))
                save (mail attachment id \(literal(attachmentID)) of m) in (POSIX file \(literal(file.path)))
            end tell
        end timeout
        """
    }
    static func literal(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\n", with: "\\n") + "\""
    }
    static func safeName(_ name: String) -> String {
        let safe = name.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))).joined(separator: "-")
        var value = ""
        for c in safe { if (value + String(c)).utf8.count > 150 { break }; value.append(c) }
        return value.isEmpty || value == "." || value == ".." ? "Attachment" : value
    }
    static func messageData(_ source: String) throws -> Data {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard !source.contains("\0"), let separator = normalized.range(of: "\n\n"),
              normalized[..<separator.lowerBound].split(separator: "\n").contains(where: { $0.lowercased().hasPrefix("from:") || $0.lowercased().hasPrefix("date:") || $0.lowercased().hasPrefix("message-id:") }),
              normalized.utf8.count <= 512 * 1024 * 1024 else {
            throw error("Mail n’a pas fourni une source RFC 822 complète et lisible. Téléchargez le message dans Mail puis réessayez ou utilisez MBOX.", "Mail did not provide a readable RFC 822 source. Download the message in Mail and retry, or use MBOX.")
        }
        return Data(normalized.replacingOccurrences(of: "\n", with: "\r\n").utf8)
    }
    private static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static var malformed: SillageError { error("Réponse Mail incomplète ou format non reconnu.", "Incomplete Mail response or unsupported format.") }
    private static func error(_ fr: String, _ en: String) -> SillageError { SillageError(fr, en) }
    private static let instructions = """
    SAUVILO — MAIL

    FR
    Cette archive contient les messages visibles dans les comptes et boîtes autorisés de Mail, sans envoyer ni déplacer de messages.
    Message.eml est une représentation UTF-8 du texte source RFC 822 fourni par Mail. Les octets originaux du serveur ne sont pas garantis.
    Message.json conserve identifiants, dates, expéditeur, objet, états lu/marqué et références des pièces jointes enregistrées.
    Les pièces jointes exposées sont sauvegardées séparément avec leur nom, MIME et SHA-256. Les refus, sources vides et pièces jointes introuvables sont signalés comme copie partielle.
    L’exhaustivité du compte iCloud, des anciennes pièces jointes, règles, signatures et préférences n’est pas attestée par les API Mail.
    Laissez Mail finir sa synchronisation et télécharger ses pièces jointes ; l’export guidé MBOX reste une solution de repli.
    Ouvrez les EML dans Mail ou un lecteur compatible. Sauvilo restaure vers un dossier et ne recrée pas automatiquement les boîtes ou états dans le serveur Mail.

    EN
    This archive contains messages visible in authorized Mail accounts/mailboxes without sending or moving messages.
    Message.eml is a UTF-8 representation of the RFC 822 source text exposed by Mail. Original server octets are not guaranteed.
    Message.json preserves identifiers, dates, sender, subject, read/flagged states and saved attachment references.
    Exposed attachments are saved separately with their name, MIME and SHA-256. Refusals, empty sources and unavailable attachments produce a partial result.
    Mail APIs do not attest complete iCloud account contents, old attachments, rules, signatures or preferences.
    Let Mail finish syncing and download attachments first; guided MBOX export remains a fallback.
    Open EML files in Mail or a compatible reader. Sauvilo restores to a folder without automatically rebuilding server mailboxes or states.
    """
}
