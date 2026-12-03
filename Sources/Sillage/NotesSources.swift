import AppKit
import CryptoKit
import Foundation

/// Reads Notes through its shipped public scripting dictionary. Never reads Notes' databases or cache.
/// Attachment `save` writes only into our private export workspace; it does not change a note.
enum NotesSources {
    struct Account: Codable, Sendable { var id: String; var name: String; var upgraded: Bool }
    struct Folder: Codable, Sendable {
        var id: String; var name: String; var parentID: String; var shared: Bool
    }
    struct FolderListing: Sendable { var folders: [Folder]; var issues: [String] = [] }
    struct Attachment: Codable, Sendable {
        var id: String; var name: String; var contentIdentifier: String
        var created: Date?; var modified: Date?; var url: String?; var shared: Bool
        var issue: String?
    }
    struct Note: Sendable {
        var id: String; var name: String; var folderID: String
        var created: Date?; var modified: Date?; var passwordProtected: Bool; var shared: Bool
        var html: String?; var plaintext: String?; var attachments: [Attachment]; var issues: [String]
        var expectedAttachmentCount: Int?
    }
    protocol Reader {
        func accounts() async throws -> [Account]
        func folders(accountID: String) async throws -> FolderListing
        func noteIDs(accountID: String, folderID: String?) async throws -> [String]
        func note(accountID: String, noteID: String) async throws -> Note
        func note(accountID: String, noteID: String, folderIDHint: String?) async throws -> Note
        func saveAttachment(accountID: String, noteID: String, attachmentID: String, to file: URL) async throws
    }
    private struct SavedAttachment: Codable {
        var id: UUID; var source: Attachment; var path: String?; var files: [String: String]; var issue: String?
    }
    private struct NoteArchive: Codable {
        var schema = "com.sauvilo.notes.note"
        var version = 1
        var id: UUID; var sourceID: String; var accountID: String; var folderID: String; var title: String
        var created: Date?; var modified: Date?; var passwordProtected: Bool; var shared: Bool
        var originalHTML: String?; var originalPlaintext: String?
        var expectedAttachmentCount: Int?
        var attachments: [SavedAttachment]; var issues: [String]
    }
    private struct FolderArchive: Codable {
        var id: UUID; var source: Folder; var path: String; var noteSourceIDs: [String]
    }
    private struct AccountArchive: Codable {
        var id: UUID; var source: Account; var path: String; var folders: [FolderArchive]; var noteSourceIDs: [String]
    }
    private struct ExportArchive: Codable {
        var schema = "com.sauvilo.notes.export"
        var version = 1
        var accounts: [AccountArchive]; var noteCount: Int; var readableNotes: Int; var issues: [String]
    }

    static func availableAccounts() async throws -> [AppleAccountOption] {
        try await ScriptingReader().accounts().map { AppleAccountOption(id: $0.id, name: $0.name) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    static func stage(into folder: URL, icloudOnly: Bool, containerIDs: [String]?,
                      progress: @escaping (String) async throws -> Void) async throws -> [String] {
        try await stage(into: folder, icloudOnly: icloudOnly, containerIDs: containerIDs,
                        reader: ScriptingReader(), progress: progress)
    }

    /// Injection point for synthetic fixtures; production always uses the public Notes scripting reader.
    static func stage(into folder: URL, icloudOnly: Bool, containerIDs: [String]?, reader: any Reader,
                      progress: @escaping (String) async throws -> Void) async throws -> [String] {
        try Task.checkCancellation()
        let available = try await reader.accounts()
        guard Set(available.map(\.id)).count == available.count else { throw failure("Réponse Notes ambiguë.", "Ambiguous Notes response.") }
        let selected: [Account]
        if let containerIDs, !containerIDs.isEmpty {
            let identifiers = Set(containerIDs)
            guard identifiers.isSubset(of: Set(available.map(\.id))) else {
                throw failure("Le compte Notes choisi est introuvable. Sélectionnez à nouveau le compte.",
                              "The selected Notes account is unavailable. Select the account again.")
            }
            selected = available.filter { identifiers.contains($0.id) }
        } else if icloudOnly {
            let matches = available.filter { $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")) == "icloud" }
            guard matches.count == 1 else {
                throw failure("Impossible d’identifier le compte iCloud dans Notes. Choisissez explicitement son compte.",
                              "Could not identify the iCloud account in Notes. Select its account explicitly.")
            }
            selected = matches
        } else { selected = available }
        guard !selected.isEmpty else { throw failure("Aucun compte Notes disponible.", "No Notes account is available.") }
        try ensureSafeDirectory(folder)
        // Hidden transfer files never enter the source inventory, including after cancellation.
        let scratch = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Sauvilo-Notes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let previousBundles = try ownedBundles(in: folder)
        var published = Set<String>()
        var problems: [String] = []
        var accounts: [AccountArchive] = []
        var noteCount = 0
        var readableCount = 0
        for account in selected.sorted(by: { $0.id < $1.id }) {
            try Task.checkCancellation()
            try await progress(account.name)
            let accountPath = component(account.name, id: identity("account", account.id))
            let accountFolder = try safeURL(accountPath, in: folder)
            try ensureSafeDirectory(accountFolder)
            let listing: FolderListing
            do { listing = try await reader.folders(accountID: account.id) }
            catch is CancellationError { throw CancellationError() }
            catch { listing = FolderListing(folders: [], issues: [error.localizedDescription]) }
            problems += listing.issues.map { account.name + " [" + account.id + "]: " + $0 }
            var byID: [String: Folder] = [:]
            for item in listing.folders {
                if byID.updateValue(item, forKey: item.id) != nil {
                    problems.append(account.name + ": " + message("Identifiant de dossier dupliqué : ", "Duplicate folder identifier: ") + item.id)
                }
            }
            var paths: [String: String] = [:]
            func folderPath(_ id: String, visiting: Set<String> = []) throws -> String {
                if let known = paths[id] { return known }
                guard let item = byID[id], !visiting.contains(id), visiting.count < 128 else {
                    throw failure("Hiérarchie Notes invalide ou dossier inaccessible : \(id)",
                                  "Invalid Notes hierarchy or inaccessible folder: \(id)")
                }
                var next = visiting; next.insert(id)
                let leaf = component(item.name, id: identity("folder", account.id, item.id))
                let path: String
                if item.parentID == account.id { path = leaf }
                else { path = try folderPath(item.parentID, visiting: next) + "/" + leaf }
                paths[id] = path
                return path
            }
            var memberships: [String: [String]] = [:]
            var identifiers = Set<String>()
            do { identifiers.formUnion(try await reader.noteIDs(accountID: account.id, folderID: nil)) }
            catch is CancellationError { throw CancellationError() }
            catch { problems.append(account.name + " [" + account.id + "]: " + error.localizedDescription) }
            for item in listing.folders.sorted(by: { $0.id < $1.id }) {
                try Task.checkCancellation()
                try await progress(account.name + " · " + item.name)
                do {
                    let path = try folderPath(item.id)
                    try ensureSafeDirectory(try safeURL(path, in: accountFolder))
                    let notes = try await reader.noteIDs(accountID: account.id, folderID: item.id)
                    memberships[item.id] = Array(Set(notes)).sorted()
                    identifiers.formUnion(notes)
                } catch is CancellationError { throw CancellationError() }
                catch { problems.append(account.name + "/" + item.name + " [" + item.id + "]: " + error.localizedDescription) }
            }
            for noteID in identifiers.sorted() {
                try Task.checkCancellation()
                try await progress(account.name + " · " + noteID)
                noteCount += 1
                let knownFolders = memberships.keys.filter { memberships[$0]?.contains(noteID) == true }.sorted()
                let folderHint = knownFolders.first
                var note: Note
                do {
                    note = try await reader.note(accountID: account.id, noteID: noteID, folderIDHint: folderHint)
                    if note.folderID.isEmpty, let folderHint { note.folderID = folderHint }
                    guard note.id == noteID else { throw failure("Identifiant de note incohérent.", "Inconsistent note identifier.") }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    note = Note(id: noteID, name: "Note", folderID: "", passwordProtected: false, shared: false,
                                attachments: [], issues: [error.localizedDescription])
                }
                var issues = note.issues
                if knownFolders.count > 1 {
                    issues.append(message("La note appartient à plusieurs collections exposées ; leurs appartenances sont conservées dans le manifeste.",
                                          "The note belongs to multiple exposed collections; their memberships are retained in the manifest."))
                }
                if note.passwordProtected && (note.html?.isEmpty ?? true) && (note.plaintext?.isEmpty ?? true) {
                    note.html = nil; note.plaintext = nil
                    issues.append(message("Note protégée : Notes n’a exposé aucun contenu déverrouillé.",
                                          "Protected note: Notes did not expose any unlocked content."))
                }
                if note.html == nil || note.plaintext == nil {
                    issues.append(message("Le contenu de cette note n’est pas intégralement accessible.",
                                          "This note's content is not fully accessible."))
                }
                let parent: String
                do { parent = try folderPath(note.folderID) }
                catch {
                    parent = component("Unfiled", id: identity("unfiled", account.id, note.folderID))
                    issues.append(error.localizedDescription)
                }
                let uuid = identity("note", account.id, note.id)
                let bundle = scratch.appendingPathComponent(UUID().uuidString)
                try ensureSafeDirectory(bundle)
                let attachmentsFolder = bundle.appendingPathComponent("Attachments")
                try ensureSafeDirectory(attachmentsFolder)
                var saved: [SavedAttachment] = []
                var links: [String: String] = [:]
                var ambiguousCIDs = Set<String>()
                var attachmentIDs = Set<String>()
                for item in note.attachments {
                    try Task.checkCancellation()
                    try await progress(account.name + " · " + note.name + " · " + item.name)
                    let attachmentID = identity("attachment", account.id, note.id, item.id)
                    var exported = SavedAttachment(id: attachmentID, source: item, files: [:])
                    var attempted: URL?
                    do {
                        if let issue = item.issue { throw failure(issue, issue) }
                        guard attachmentIDs.insert(item.id).inserted else {
                            throw failure("Identifiant de pièce jointe dupliqué.", "Duplicate attachment identifier.")
                        }
                        let name = attachmentComponent(item.name, id: attachmentID)
                        let target = try safeURL(name, in: attachmentsFolder)
                        attempted = target
                        try await reader.saveAttachment(accountID: account.id, noteID: note.id, attachmentID: item.id, to: target)
                        try Task.checkCancellation()
                        exported.files = try attachmentChecksums(target, relative: "Attachments/" + name)
                        exported.path = "Attachments/" + name
                        try applyDates(created: item.created, modified: item.modified, to: target)
                        if !item.contentIdentifier.isEmpty {
                            let cid = normalizedCID(item.contentIdentifier)
                            if cid.isEmpty || (links[cid] != nil && links[cid] != exported.path) {
                                links.removeValue(forKey: cid); ambiguousCIDs.insert(cid)
                                issues.append(message("Identifiant CID de pièce jointe ambigu.", "Ambiguous attachment CID."))
                            } else if !ambiguousCIDs.contains(cid) { links[cid] = exported.path }
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        if let attempted { try? FileManager.default.removeItem(at: attempted) }
                        exported.path = nil; exported.files = [:]
                        exported.issue = error.localizedDescription
                        issues.append(message("Pièce jointe indisponible", "Attachment unavailable") + " [" + item.id + "]: " + error.localizedDescription)
                    }
                    saved.append(exported)
                }
                if let body = note.html {
                    let rendered = safeHTML(body, title: note.name, attachmentLinks: links, attachments: saved.compactMap(\.path))
                    issues += rendered.issues
                    try Data(rendered.html.utf8).write(to: bundle.appendingPathComponent("index.html"), options: .atomic)
                }
                if let text = note.plaintext { try Data(text.utf8).write(to: bundle.appendingPathComponent("note.txt"), options: .atomic) }
                // Re-reading only public metadata prevents publication of a mixed-version note.
                if note.html != nil || note.plaintext != nil {
                    do {
                        let current = try await reader.note(accountID: account.id, noteID: note.id, folderIDHint: folderHint)
                        if current.modified != note.modified || current.html != note.html || current.plaintext != note.plaintext {
                            issues.append(message("La note a changé pendant son export ; relancez la sauvegarde.",
                                                  "The note changed during export; run the backup again."))
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { issues.append(error.localizedDescription) }
                    readableCount += 1
                }
                let archive = NoteArchive(id: uuid, sourceID: note.id, accountID: account.id, folderID: note.folderID,
                    title: note.name, created: note.created, modified: note.modified, passwordProtected: note.passwordProtected,
                    shared: note.shared, originalHTML: note.html, originalPlaintext: note.plaintext,
                    expectedAttachmentCount: note.expectedAttachmentCount, attachments: saved, issues: issues)
                try writeJSON(archive, to: bundle.appendingPathComponent("metadata.json"))
                for file in try FileManager.default.contentsOfDirectory(at: bundle, includingPropertiesForKeys: nil) {
                    try applyDates(created: note.created, modified: note.modified, to: file)
                }
                let relative = parent + "/" + component(note.name, id: uuid)
                let output = try safeURL(relative, in: accountFolder)
                try ensureSafeDirectory(output.deletingLastPathComponent())
                try publish(bundle, to: output, matching: archive, scratch: scratch)
                published.insert(output.standardizedFileURL.path)
                try applyDates(created: note.created, modified: note.modified, to: output)
                problems += issues.map { account.name + "/" + note.name + " [" + note.id + "]: " + $0 }
            }
            // Revalidate the enumerated membership, rather than Notes' unreliable container-id getter.
            // One bounded query per folder detects concurrent moves without quadratic per-note queries.
            for (folderID, originalIDs) in memberships.sorted(by: { $0.key < $1.key }) {
                try Task.checkCancellation()
                try await progress(account.name + " · " + (byID[folderID]?.name ?? folderID))
                do {
                    let current = Set(try await reader.noteIDs(accountID: account.id, folderID: folderID))
                    let changed = current.symmetricDifference(Set(originalIDs)).sorted()
                    if !changed.isEmpty {
                        problems.append(account.name + " [" + folderID + "]: " +
                            message("Des notes ont changé de collection pendant l’export : ", "Notes changed collection during export: ") + changed.joined(separator: ", "))
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { problems.append(account.name + " [" + folderID + "]: " + error.localizedDescription) }
            }
            let archivedFolders = listing.folders.compactMap { item -> FolderArchive? in
                guard let path = paths[item.id] else { return nil }
                return FolderArchive(id: identity("folder", account.id, item.id), source: item, path: accountPath + "/" + path,
                                     noteSourceIDs: memberships[item.id] ?? [])
            }
            accounts.append(AccountArchive(id: identity("account", account.id), source: account, path: accountPath,
                                           folders: archivedFolders, noteSourceIDs: identifiers.sorted()))
        }
        // Remove only prior, positively identified staging bundles after all accounts have been read.
        // Cancellation leaves completed bundles reusable; no temporary bytes enter the source inventory.
        for previous in previousBundles where !published.contains(previous.url.standardizedFileURL.path) &&
            selected.contains(where: { $0.id == previous.accountID }) {
            try Task.checkCancellation()
            try FileManager.default.removeItem(at: previous.url)
        }
        try writeJSON(ExportArchive(accounts: accounts, noteCount: noteCount, readableNotes: readableCount, issues: problems),
                      to: folder.appendingPathComponent("Notes-Manifest.json"))
        try Data(readme.utf8).write(to: folder.appendingPathComponent("Notes - README.txt"), options: .atomic)
        return problems
    }

    static func identity(_ components: String...) -> UUID {
        var data = Data("com.sauvilo.notes.identity.v1".utf8)
        for item in components {
            var length = UInt64(item.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(contentsOf: item.utf8)
        }
        var bytes = Array(SHA256.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0],bytes[1],bytes[2],bytes[3],bytes[4],bytes[5],bytes[6],bytes[7],
                           bytes[8],bytes[9],bytes[10],bytes[11],bytes[12],bytes[13],bytes[14],bytes[15]))
    }
    private static func component(_ name: String, id: UUID) -> String {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        let clean = name.components(separatedBy: forbidden).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        var prefix = ""
        for character in clean {
            guard prefix.utf8.count + String(character).utf8.count <= 100 else { break }
            prefix.append(character)
        }
        if prefix.isEmpty || prefix == "." || prefix == ".." { prefix = "Untitled" }
        return prefix + " [" + id.uuidString + "]"
    }
    private static func attachmentComponent(_ name: String, id: UUID) -> String {
        let raw = name as NSString
        let ext = raw.pathExtension
        let allowed = !ext.isEmpty && ext.utf8.count <= 20 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return component(allowed ? raw.deletingPathExtension : name, id: id) + (allowed ? "." + ext : "")
    }
    private static func safeURL(_ relative: String, in root: URL) throws -> URL {
        var result = root
        for item in relative.components(separatedBy: "/") {
            guard !item.isEmpty, item != ".", item != "..", !item.contains("\0") else { throw failure("Chemin Notes invalide.", "Invalid Notes path.") }
            result.appendPathComponent(item)
            if (try? result.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw failure("Lien symbolique interdit dans l’export Notes.", "Symlinks are not allowed in Notes exports.")
            }
        }
        return result
    }
    private static func ensureSafeDirectory(_ folder: URL) throws {
        var path = URL(fileURLWithPath: "/", isDirectory: true)
        for item in folder.standardizedFileURL.pathComponents.dropFirst() {
            path.appendPathComponent(item)
            if (try? path.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                // Foundation canonicalizes macOS' root-owned /private aliases back to /var and /tmp.
                let systemTargets = ["/var": "private/var", "/tmp": "private/tmp"]
                let actual = try FileManager.default.destinationOfSymbolicLink(atPath: path.path)
                guard let expected = systemTargets[path.path], actual == expected || actual == "/" + expected else {
                    throw failure("Lien symbolique interdit dans l’export Notes.", "Symlinks are not allowed in Notes exports.")
                }
            }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    private struct OwnedBundle { var url: URL; var accountID: String }
    private static func ownedBundles(in root: URL) throws -> [OwnedBundle] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        func read(_ folder: URL, depth: Int) throws -> [OwnedBundle] {
            try Task.checkCancellation()
            guard depth < 256 else { throw failure("Hiérarchie Notes trop profonde.", "Notes hierarchy is too deep.") }
            let metadata = folder.appendingPathComponent("metadata.json")
            if let values = try? metadata.resourceValues(forKeys: keys), values.isRegularFile == true, values.isSymbolicLink != true,
               let data = try? Data(contentsOf: metadata), let record = try? decoder.decode(NoteArchive.self, from: data),
               record.schema == "com.sauvilo.notes.note", record.version == 1,
               record.id == identity("note", record.accountID, record.sourceID) {
                return [OwnedBundle(url: folder, accountID: record.accountID)]
            }
            var result: [OwnedBundle] = []
            for child in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
                let values = try child.resourceValues(forKeys: keys)
                if values.isDirectory == true && values.isSymbolicLink != true { result += try read(child, depth: depth + 1) }
            }
            return result
        }
        return try read(root, depth: 0)
    }
    private static func publish(_ prepared: URL, to output: URL, matching note: NoteArchive, scratch: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: output.path) else { try files.moveItem(at: prepared, to: output); return }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        let metadata = try safeURL("metadata.json", in: output)
        guard let data = try? Data(contentsOf: metadata), let old = try? decoder.decode(NoteArchive.self, from: data),
              old.schema == "com.sauvilo.notes.note", old.version == 1,
              old.id == note.id, old.sourceID == note.sourceID, old.accountID == note.accountID else {
            throw failure("Le dossier Notes existant n’appartient pas à cette note. Aucun fichier n’a été remplacé.",
                          "The existing folder does not belong to this note. No files were replaced.")
        }
        let previous = scratch.appendingPathComponent("previous-" + UUID().uuidString)
        try files.moveItem(at: output, to: previous)
        do { try files.moveItem(at: prepared, to: output) }
        catch { try? files.moveItem(at: previous, to: output); throw error }
        try? files.removeItem(at: previous)
    }

    private static func attachmentChecksums(_ file: URL, relative: String) throws -> [String: String] {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw failure("Pièce jointe symbolique refusée.", "Attachment symlink rejected.") }
        if values.isRegularFile == true { return [relative: try ArchiveCrypto.checksum(file)] }
        guard values.isDirectory == true else { throw failure("Fichier joint absent ou illisible.", "Attachment file is missing or unreadable.") }
        var result: [String: String] = [:]
        for child in try FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) {
            result.merge(try attachmentChecksums(child, relative: relative + "/" + child.lastPathComponent)) { _, new in new }
        }
        guard !result.isEmpty else { throw failure("Paquet joint vide ou inaccessible.", "Attachment package is empty or inaccessible.") }
        return result
    }
    private static func applyDates(created: Date?, modified: Date?, to file: URL) throws {
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path) }
        if let created { try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: file.path) }
    }
    private static func writeJSON<T: Encodable>(_ value: T, to file: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(value).write(to: file, options: .atomic)
    }
    private static func message(_ french: String, _ english: String) -> String { SauviloLocale.french ? french : english }
    private static func failure(_ french: String, _ english: String) -> SillageError { SillageError(french, english) }

    private static let readme = """
    SAUVILO — NOTES / NOTES

    FRANÇAIS
    Export en lecture seule via le dictionnaire de scripting public de Notes. Chaque note contient
    index.html (aperçu hors ligne sécurisé), note.txt, metadata.json (HTML et texte originaux, dates,
    identifiants et correspondances CID) et les fichiers joints que Notes a réellement exposés.
    Les empreintes SHA-256 des pièces jointes sont dans metadata.json. Les dates JSON sont des secondes
    depuis le 1er janvier 1970 UTC. Notes-Manifest.json conserve comptes, hiérarchie et appartenances.
    Les UUID Sauvilo sont déterministes, indépendants des noms, à partir des identifiants publics Notes.
    Un changement de ces identifiants, notamment entre Macs, peut produire une nouvelle identité.
    Pour une réimportation manuelle, sélectionnez uniquement les index.html voulus (note.txt est une
    alternative, pas une deuxième note à importer). Recréez les dossiers d’après le manifeste et réinsérez
    les fichiers joints si Notes ne les importe pas. L’HTML original est conservé
    comme donnée JSON, sans chargement réseau ni exécution dans l’aperçu.
    Les notes verrouillées, pièces jointes indisponibles ou références non résolues sont signalées.
    Les règles de dossiers intelligents, membres de partage, historique collaboratif, mots de passe de
    verrouillage et autres attributs non exposés par Notes ne sont pas restaurés par ce format.
    Ne remplacez pas la bibliothèque Notes par cet export : contrôlez d’abord une importation de test.

    ENGLISH
    Read-only export through Notes' public scripting dictionary. Each note contains index.html (safe
    offline preview), note.txt, metadata.json (original HTML/plaintext, dates, identities and CID mappings),
    and attachment files actually supplied by Notes. Attachment SHA-256 hashes are in metadata.json.
    JSON dates are seconds since 1 January 1970 UTC. Notes-Manifest.json preserves accounts, hierarchy
    and collection memberships. Sauvilo UUIDs are deterministic and independent of names, using public
    Notes identifiers; identifier changes, including across Macs, can create a new identity.
    For manual import, select only the required index.html files; note.txt is an alternative, not another
    note to import. Recreate folders using the manifest and reattach saved files when necessary.
    Original HTML is JSON data; the preview executes no scripts and loads no network resources.
    Locked notes, unavailable attachments and unresolved resources are reported. Smart-folder rules,
    sharing members, collaboration history, lock passwords and attributes not exposed by Notes are not
    restored. Validate a test import before replacing any Notes library.
    """
}

extension NotesSources {
    struct RenderedHTML { var html: String; var issues: [String] }
    private static func normalizedCID(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.lowercased().hasPrefix("cid:") { result = String(result.dropFirst(4)) }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        return result.removingPercentEncoding ?? result
    }
    private static func escapedHTML(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
    private static func decodedEntities(_ value: String) -> String {
        let pattern = try! NSRegularExpression(pattern: "&(#(?:[xX][0-9A-Fa-f]+|[0-9]+)|[A-Za-z]+);")
        var output = value
        let entities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00a0}"]
        for match in pattern.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
            guard let range = Range(match.range, in: output), let tokenRange = Range(match.range(at: 1), in: value) else { continue }
            let token = String(value[tokenRange])
            var replacement = entities[token]
            if token.hasPrefix("#") {
                let hexadecimal = token.hasPrefix("#x") || token.hasPrefix("#X")
                if let number = UInt32(token.dropFirst(hexadecimal ? 2 : 1), radix: hexadecimal ? 16 : 10),
                   let scalar = UnicodeScalar(number), !CharacterSet.controlCharacters.contains(scalar) {
                    replacement = String(scalar)
                }
            }
            if let replacement { output.replaceSubrange(range, with: replacement) }
        }
        return output
    }
    private static func encodedRelativeURL(_ path: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/".utf8)
        return path.utf8.map { allowed.contains($0) ? String(UnicodeScalar($0)) : String(format: "%%%02X", Int($0)) }.joined()
    }
    /// An allowlist renderer, not a browser/HTML importer. The original body remains verbatim JSON data.
    static func safeHTML(_ original: String, title: String, attachmentLinks: [String: String], attachments: [String]) -> RenderedHTML {
        let dangerous = try! NSRegularExpression(pattern: #"<\s*(script|style|iframe|object|embed|template|noscript)\b[^>]*>.*?<\s*/\s*\1\s*>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
        let body = dangerous.stringByReplacingMatches(in: original, range: NSRange(original.startIndex..., in: original), withTemplate: "")
        let tags = try! NSRegularExpression(pattern: #"<!--[\s\S]*?-->|<![^>]*>|<\s*(/?)\s*([A-Za-z][A-Za-z0-9:-]*)([^>]*?)>"#)
        let attributes = try! NSRegularExpression(pattern: #"([A-Za-z][A-Za-z0-9:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s'"=<>`]+))"#)
        let allowed = Set(["p","div","span","br","h1","h2","h3","h4","h5","h6","strong","b","em","i","u","s","strike","del","blockquote","ul","ol","li","table","thead","tbody","tfoot","tr","th","td","pre","code","hr","a","img","audio","video","source"])
        let void = Set(["br","hr","img","source"])
        var rendered = ""
        var last = body.startIndex
        var unresolved = 0
        for match in tags.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
            guard let range = Range(match.range, in: body) else { continue }
            rendered += escapedHTML(decodedEntities(String(body[last..<range.lowerBound])))
            last = range.upperBound
            guard let nameRange = Range(match.range(at: 2), in: body),
                  let closingRange = Range(match.range(at: 1), in: body),
                  let attributeRange = Range(match.range(at: 3), in: body) else { continue }
            let name = body[nameRange].lowercased()
            guard allowed.contains(name) else { continue }
            if !body[closingRange].isEmpty {
                if !void.contains(name) { rendered += "</" + name + ">" }
                continue
            }
            let rawAttributes = String(body[attributeRange])
            var values: [String: String] = [:]
            for attribute in attributes.matches(in: rawAttributes, range: NSRange(rawAttributes.startIndex..., in: rawAttributes)) {
                guard let keyRange = Range(attribute.range(at: 1), in: rawAttributes) else { continue }
                for index in 2...4 {
                    if let valueRange = Range(attribute.range(at: index), in: rawAttributes) {
                        values[rawAttributes[keyRange].lowercased()] = decodedEntities(String(rawAttributes[valueRange]))
                        break
                    }
                }
            }
            var safe: [String: String] = [:]
            for key in ["alt", "title"] { if let value = values[key] { safe[key] = value } }
            for key in ["width","height","colspan","rowspan"] {
                if let value = values[key].flatMap(Int.init), (1...10000).contains(value) { safe[key] = String(value) }
            }
            if ["img", "audio", "video", "source"].contains(name) {
                if let source = values["src"], let path = attachmentLinks[normalizedCID(source)] {
                    safe["src"] = encodedRelativeURL(path)
                } else if name == "img", let source = values["src"],
                          source.range(of: #"^data:image/(png|jpeg|gif|webp|bmp|avif|heic|heif);base64,[A-Za-z0-9+/=\r\n]+$"#, options: .regularExpression) != nil {
                    safe["src"] = source
                } else if values["src"] != nil { unresolved += 1 }
                if name == "audio" || name == "video" { safe["controls"] = "controls" }
            }
            if name == "a", let href = values["href"] {
                if let path = attachmentLinks[normalizedCID(href)] { safe["href"] = encodedRelativeURL(path) }
                else if let url = URL(string: href), ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                    safe["href"] = href; safe["rel"] = "noopener noreferrer"
                }
            }
            rendered += "<" + name + safe.sorted { $0.key < $1.key }.map { " " + $0.key + "=\"" + escapedHTML($0.value) + "\"" }.joined() + ">"
        }
        rendered += escapedHTML(decodedEntities(String(body[last...])))
        let csp = "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; media-src 'self'; font-src 'self' data:; base-uri 'none'; form-action 'none'"
        let links = attachments.sorted().map { "<li><a href=\"" + escapedHTML(encodedRelativeURL($0)) + "\">" + escapedHTML(($0 as NSString).lastPathComponent) + "</a></li>" }.joined()
        let html = "<!doctype html><html><head><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"" + escapedHTML(csp) + "\"><meta name=\"referrer\" content=\"no-referrer\"><title>" + escapedHTML(title) + "</title><style>body{font:16px -apple-system,BlinkMacSystemFont,sans-serif;line-height:1.5;margin:40px;max-width:900px}img,video{max-width:100%;height:auto}table{border-collapse:collapse}td,th{border:1px solid #ddd;padding:6px}pre{white-space:pre-wrap}</style></head><body>" + rendered + (links.isEmpty ? "" : "<hr><h2>Attachments / Pièces jointes</h2><ul>" + links + "</ul>") + "</body></html>"
        return RenderedHTML(html: html, issues: unresolved == 0 ? [] : [message("Références de ressources non résolues dans l’HTML : \(unresolved). Les ressources externes sont bloquées hors ligne.", "Unresolved HTML resource references: \(unresolved). External resources are blocked offline.")])
    }

    static func scriptingLiteral(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t") + "\""
    }
    static var accountsScript: String { """
    with timeout of 20 seconds
        tell application id "com.apple.Notes"
            set exportedAccounts to {}
            repeat with sourceAccount in every account
                set end of exportedAccounts to {id of sourceAccount, name of sourceAccount, upgraded of sourceAccount}
            end repeat
            return exportedAccounts
        end tell
    end timeout
    """ }
    static func foldersScript(accountID: String) -> String { """
    global exportedFolders, exportedFolderIDs, exportProblems
    set exportedFolders to {}
    set exportedFolderIDs to {}
    set exportProblems to {}
    with timeout of 20 seconds
        tell application id "com.apple.Notes"
            set selectedAccount to account id \(scriptingLiteral(accountID))
        end tell
        my collectFolders(selectedAccount, \(scriptingLiteral(accountID)), 0)
    end timeout
    return {exportedFolders, exportProblems}
    on collectFolders(parentObject, parentIdentifier, nesting)
        global exportedFolders, exportedFolderIDs, exportProblems
        if nesting > 128 then error "Notes folder nesting exceeds the export limit" number -2700
        tell application id "com.apple.Notes"
            repeat with sourceFolder in folders of parentObject
                try
                    set folderID to id of sourceFolder
                    if folderID is not in exportedFolderIDs then
                        set end of exportedFolderIDs to folderID
                        set folderName to "Folder"
                        set folderShared to false
                        try
                            set folderName to name of sourceFolder
                        on error problemText number problemNumber
                            if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                            set end of exportProblems to "Folder name [" & folderID & "]: " & problemText
                        end try
                        try
                            set folderShared to shared of sourceFolder
                        on error problemText number problemNumber
                            if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                            set end of exportProblems to "Folder sharing [" & folderID & "]: " & problemText
                        end try
                        set end of exportedFolders to {folderID, folderName, parentIdentifier, folderShared}
                        my collectFolders(sourceFolder, folderID, nesting + 1)
                    end if
                on error problemText number problemNumber
                    if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                    set end of exportProblems to "Folder [" & problemNumber & "]: " & problemText
                end try
            end repeat
        end tell
    end collectFolders
    """ }
    static func noteIDsScript(accountID: String, folderID: String?) -> String {
        let container = folderID.map { "folder id " + scriptingLiteral($0) + " of selectedAccount" } ?? "selectedAccount"
        return """
        with timeout of 20 seconds
            tell application id "com.apple.Notes"
                set selectedAccount to account id \(scriptingLiteral(accountID))
                return id of every note of \(container)
            end tell
        end timeout
        """
    }
    static func noteScript(accountID: String, noteID: String, folderIDHint: String? = nil) -> String { """
    with timeout of 20 seconds
        tell application id "com.apple.Notes"
            set sourceNote to note id \(scriptingLiteral(noteID)) of account id \(scriptingLiteral(accountID))
            -- Notes can return a valid note reference whose container/id getter fails (-1728).
            -- Use identifiers from the public account/folder enumeration; never make metadata a prerequisite for body export.
            set sourceID to \(scriptingLiteral(noteID))
            set sourceFolder to \(scriptingLiteral(folderIDHint ?? ""))
            set sourceName to "Note"
            set createdDate to missing value
            set modifiedDate to missing value
            set protectedFlag to false
            set sharedFlag to false
            set exportProblems to {}
            try
                set sourceName to name of sourceNote
            on error problemText number problemNumber
                if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                set end of exportProblems to "Name [" & problemNumber & "]: " & problemText
            end try
            try
                set createdDate to creation date of sourceNote
            on error problemText number problemNumber
                if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                set end of exportProblems to "Creation date [" & problemNumber & "]: " & problemText
            end try
            try
                set modifiedDate to modification date of sourceNote
            on error problemText number problemNumber
                if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                set end of exportProblems to "Modification date [" & problemNumber & "]: " & problemText
            end try
            try
                set protectedFlag to password protected of sourceNote
            on error problemText number problemNumber
                if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                set end of exportProblems to "Protection [" & problemNumber & "]: " & problemText
            end try
            try
                set sharedFlag to shared of sourceNote
            on error problemText number problemNumber
                if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                set end of exportProblems to "Sharing [" & problemNumber & "]: " & problemText
            end try
            set htmlText to missing value
            set plainText to missing value
            try
                set htmlText to body of sourceNote
            on error problemText number problemNumber
                if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                set end of exportProblems to "HTML [" & problemNumber & "]: " & problemText
            end try
            try
                set plainText to plaintext of sourceNote
            on error problemText number problemNumber
                if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                set end of exportProblems to "Text [" & problemNumber & "]: " & problemText
            end try
            set numberOfAttachments to 0
            try
                set numberOfAttachments to count attachments of sourceNote
            on error problemText number problemNumber
                if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                set end of exportProblems to "Attachments [" & problemNumber & "]: " & problemText
            end try
            return {sourceID, sourceName, sourceFolder, createdDate, modifiedDate, protectedFlag, sharedFlag, htmlText, plainText, numberOfAttachments, exportProblems}
        end tell
    end timeout
    """ }
    static func attachmentMetadataScript(accountID: String, noteID: String, first: Int, last: Int) -> String {
        precondition(first >= 1 && last >= first && last - first < 40)
        return """
        with timeout of 20 seconds
            tell application id "com.apple.Notes"
                set sourceNote to note id \(scriptingLiteral(noteID)) of account id \(scriptingLiteral(accountID))
                set exportedAttachments to {}
                repeat with sourceAttachment in (attachments \(first) thru \(last) of sourceNote)
                    set attachmentID to "unavailable-" & (\(first) + (count exportedAttachments))
                    set attachmentName to "Attachment"
                    set attachmentCID to ""
                    set attachmentCreated to missing value
                    set attachmentModified to missing value
                    set attachmentURL to missing value
                    set attachmentShared to false
                    set attachmentProblem to missing value
                    try
                        set attachmentID to id of sourceAttachment
                        set attachmentName to name of sourceAttachment
                        set attachmentCID to content identifier of sourceAttachment
                        set attachmentCreated to creation date of sourceAttachment
                        set attachmentModified to modification date of sourceAttachment
                        set attachmentShared to shared of sourceAttachment
                        try
                            set attachmentURL to URL of sourceAttachment
                        on error problemText number problemNumber
                            if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                        end try
                    on error problemText number problemNumber
                        if problemNumber is -1712 or problemNumber is -1743 then error problemText number problemNumber
                        set attachmentProblem to "Attachment [" & problemNumber & "]: " & problemText
                    end try
                    set end of exportedAttachments to {attachmentID, attachmentName, attachmentCID, attachmentCreated, attachmentModified, attachmentURL, attachmentShared, attachmentProblem}
                end repeat
                return exportedAttachments
            end tell
        end timeout
        """
    }
    static func attachmentScript(accountID: String, noteID: String, attachmentID: String, to file: URL) -> String { """
    with timeout of 30 seconds
        tell application id "com.apple.Notes"
            set sourceNote to note id \(scriptingLiteral(noteID)) of account id \(scriptingLiteral(accountID))
            save (attachment id \(scriptingLiteral(attachmentID)) of sourceNote) in (POSIX file \(scriptingLiteral(file.path))) as native format
        end tell
    end timeout
    """ }

    private struct ScriptingReader: Reader {
        func accounts() async throws -> [Account] {
            try await MainActor.run {
                try rows(execute(accountsScript)).map { row in
                    guard row.numberOfItems == 3, let id = string(row, 1), let name = string(row, 2) else { throw malformed() }
                    return Account(id: id, name: name, upgraded: row.atIndex(3)?.booleanValue ?? false)
                }
            }
        }
        func folders(accountID: String) async throws -> FolderListing {
            try await MainActor.run {
                let result = try execute(foldersScript(accountID: accountID))
                guard result.numberOfItems == 2, let folders = result.atIndex(1), let issues = result.atIndex(2) else { throw malformed() }
                return FolderListing(folders: try rows(folders).map { row in
                    guard row.numberOfItems == 4, let id = string(row, 1), let name = string(row, 2), let parent = string(row, 3) else { throw malformed() }
                    return Folder(id: id, name: name, parentID: parent, shared: row.atIndex(4)?.booleanValue ?? false)
                }, issues: try strings(issues))
            }
        }
        func noteIDs(accountID: String, folderID: String?) async throws -> [String] {
            try await MainActor.run { try strings(execute(noteIDsScript(accountID: accountID, folderID: folderID))) }
        }
        func note(accountID: String, noteID: String) async throws -> Note {
            try await note(accountID: accountID, noteID: noteID, folderIDHint: nil)
        }
        func note(accountID: String, noteID: String, folderIDHint: String?) async throws -> Note {
            var note: Note = try await MainActor.run {
                let result = try execute(noteScript(accountID: accountID, noteID: noteID, folderIDHint: folderIDHint))
                guard result.numberOfItems == 11, let id = string(result, 1), let name = string(result, 2),
                      let folder = string(result, 3), let count = result.atIndex(10), let issues = result.atIndex(11),
                      count.int32Value >= 0, count.int32Value <= 1_000_000 else { throw malformed() }
                return Note(id: id, name: name, folderID: folder, created: date(result, 4), modified: date(result, 5),
                    passwordProtected: result.atIndex(6)?.booleanValue ?? false, shared: result.atIndex(7)?.booleanValue ?? false,
                    html: string(result, 8), plaintext: string(result, 9), attachments: [], issues: try strings(issues),
                    expectedAttachmentCount: Int(count.int32Value))
            }
            for first in stride(from: 1, through: note.expectedAttachmentCount ?? 0, by: 40) {
                try Task.checkCancellation()
                let last = min(first + 39, note.expectedAttachmentCount ?? 0)
                do {
                    let batch: [Attachment] = try await MainActor.run {
                        try rows(execute(attachmentMetadataScript(accountID: accountID, noteID: noteID, first: first, last: last))).map { row in
                            guard row.numberOfItems == 8, let id = string(row, 1), let name = string(row, 2) else { throw malformed() }
                            return Attachment(id: id, name: name, contentIdentifier: string(row, 3) ?? "", created: date(row, 4),
                                modified: date(row, 5), url: string(row, 6), shared: row.atIndex(7)?.booleanValue ?? false, issue: string(row, 8))
                        }
                    }
                    note.attachments += batch
                } catch is CancellationError { throw CancellationError() }
                catch { note.issues.append("Attachments \(first)-\(last): " + error.localizedDescription) }
            }
            if note.attachments.count != note.expectedAttachmentCount {
                note.issues.append(message("Certaines pièces jointes ne sont pas exposées par Notes.", "Some attachments are not exposed by Notes."))
            }
            return note
        }
        func saveAttachment(accountID: String, noteID: String, attachmentID: String, to file: URL) async throws {
            try await MainActor.run { _ = try execute(attachmentScript(accountID: accountID, noteID: noteID, attachmentID: attachmentID, to: file)) }
        }
        @MainActor private func execute(_ source: String) throws -> NSAppleEventDescriptor {
            try Task.checkCancellation()
            guard let script = NSAppleScript(source: source) else { throw malformed() }
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error)
            if let error {
                let code = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
                if code == -1743 {
                    throw failure("Autorisez Sauvilo à lire Notes dans Réglages Système > Confidentialité et sécurité > Automatisation.",
                                  "Allow Sauvilo to read Notes in System Settings > Privacy & Security > Automation.")
                }
                let detail = String((error[NSAppleScript.errorMessage] as? String ?? "Notes unavailable").prefix(500))
                throw failure("Notes [\(code)] : \(detail)", "Notes [\(code)]: \(detail)")
            }
            try Task.checkCancellation()
            return result
        }
        private func malformed() -> SillageError { failure("Réponse inattendue de Notes.", "Unexpected Notes response.") }
        private func string(_ row: NSAppleEventDescriptor, _ index: Int) -> String? {
            guard let item = row.atIndex(index), item.descriptorType != typeType,
                  item.descriptorType != typeNull else { return nil }
            return item.stringValue
        }
        private func date(_ row: NSAppleEventDescriptor, _ index: Int) -> Date? {
            guard let value = row.atIndex(index)?.dateValue, value.timeIntervalSinceReferenceDate.isFinite else { return nil }
            return value
        }
        private func rows(_ value: NSAppleEventDescriptor) throws -> [NSAppleEventDescriptor] {
            guard value.descriptorType == typeAEList else { throw malformed() }
            return (0..<value.numberOfItems).map { value.atIndex($0 + 1)! }
        }
        private func strings(_ value: NSAppleEventDescriptor) throws -> [String] {
            try rows(value).map { item in guard let text = item.stringValue else { throw malformed() }; return text }
        }
    }
}


extension NotesSources.Reader {
    func note(accountID: String, noteID: String, folderIDHint: String?) async throws -> NotesSources.Note {
        try await note(accountID: accountID, noteID: noteID)
    }
}
