import CryptoKit
import Foundation

/// Portable recovery files written inside a pending local/NAS version before publication.
enum PortableManifest {
    private static let plainManifest = "manifest.jsonl"
    private static let encryptedManifest = "manifest.jsonl.encrypted.json"
    private static let checksumsName = "SHA256SUMS"
    private static let readmeName = "README-Recovery.txt"
    private static let reservedNames: Set<String> = [
        plainManifest, encryptedManifest, checksumsName, readmeName, ".sauvilo-version"
    ]
    private static let files = FileManager.default

    private struct Header: Encodable {
        let record = "header"
        let schema = "com.sauvilo.portable-manifest"
        let schemaVersion = 1
        let dateEncoding = "secondsSince1970"
        let checksumAlgorithm = "SHA-256"
        let storedPathBase = "archiveRoot"
        let snapshotID: UUID
        let started: Date
        let finished: Date?
        let mode: BackupMode
        let status: RunStatus
        let entryCount: Int
        let encrypted: Bool
    }

    private struct Payload {
        let relativePath: String
        let url: URL
    }

    /// The folder must be unpublished. Any error must abort publication of this version.
    static func write(_ snapshot: Snapshot, into folder: URL, salt: Data?, key: SymmetricKey?) throws {
        try Task.checkCancellation()
        let encrypted = key != nil
        guard encrypted == (salt != nil),
              encrypted || !snapshot.entries.contains(where: { $0.salt != nil }),
              !encrypted || snapshot.entries.allSatisfy({ $0.isDirectory || $0.salt != nil })
        else { throw invalidArchive }

        let folderValues = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard folderValues.isDirectory == true, folderValues.isSymbolicLink != true else { throw invalidArchive }
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let versionName = snapshot.localFolder ?? snapshot.run.id.uuidString
        guard safeComponents(versionName)?.count == 1 else { throw invalidArchive }
        let storagePrefix = snapshot.trashFolder ?? "Versions/\(versionName)"
        guard let prefixComponents = safeComponents(storagePrefix) else { throw invalidArchive }

        var payloads: [Payload] = []
        var seen: Set<String> = []
        for entry in snapshot.entries {
            try Task.checkCancellation()
            let relative = try relativePath(for: entry, prefix: prefixComponents)
            guard let first = safeComponents(relative)?.first,
                  !reservedNames.contains(first) else { throw invalidArchive }
            if entry.isDirectory {
                if !encrypted { _ = try existingNode(relative, in: root, directory: true) }
                continue
            }
            guard seen.insert(relative).inserted else { throw invalidArchive }
            let url = try existingNode(relative, in: root, directory: false)
            payloads.append(Payload(relativePath: relative, url: url))
        }

        let manifestName = try writeManifest(snapshot, in: root, salt: salt, key: key)
        let readme = recoveryInstructions(encrypted: encrypted, storagePrefix: storagePrefix)
        try writeAtomically(readmeName, in: root) { writer in
            try writer.write(contentsOf: Data(readme.utf8))
        }
        payloads.append(Payload(relativePath: manifestName, url: root.appendingPathComponent(manifestName)))
        payloads.append(Payload(relativePath: readmeName, url: root.appendingPathComponent(readmeName)))
        try writeAtomically(checksumsName, in: root) { writer in
            for payload in payloads.sorted(by: { $0.relativePath < $1.relativePath }) {
                try Task.checkCancellation()
                let checksum = try ArchiveCrypto.checksum(payload.url)
                try writer.write(contentsOf: Data(checksumLine(checksum, relativePath: payload.relativePath).utf8))
            }
        }
    }

    /// Portable metadata for a cloud archive. Stored payloads are already remote;
    /// this method never downloads them or substitutes plaintext hashes for ciphertext hashes.
    static func writeRemote(_ snapshot: Snapshot, into folder: URL, salt: Data?, key: SymmetricKey?) throws {
        try Task.checkCancellation()
        let encrypted = key != nil
        guard encrypted == (salt != nil),
              encrypted || !snapshot.entries.contains(where: { $0.salt != nil }),
              !encrypted || snapshot.entries.allSatisfy({ $0.isDirectory || $0.salt != nil })
        else { throw invalidArchive }
        let folderValues = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard folderValues.isDirectory == true, folderValues.isSymbolicLink != true else { throw invalidArchive }
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        var plaintextChecksums: [String: String] = [:]
        for entry in snapshot.entries {
            try Task.checkCancellation()
            guard let components = safeComponents(entry.storedPath),
                  let first = components.first,
                  first != "Manifests", first != "Catalog", !reservedNames.contains(first)
            else { throw invalidArchive }
            if entry.isDirectory { continue }
            guard entry.checksum.utf8.count == 64,
                  entry.checksum.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
            else { throw invalidArchive }
            if let existing = plaintextChecksums[entry.storedPath], existing != entry.checksum { throw invalidArchive }
            plaintextChecksums[entry.storedPath] = entry.checksum
        }
        let manifestName = try writeManifest(snapshot, in: root, salt: salt, key: key)
        let manifestPrefix = "Manifests/\(snapshot.run.id.uuidString)"
        let readme = remoteRecoveryInstructions(encrypted: encrypted, manifestPrefix: manifestPrefix)
        try writeAtomically(readmeName, in: root) { writer in
            try writer.write(contentsOf: Data(readme.utf8))
        }
        // Ciphertext payload digests are unknown here. Their plaintext digests remain
        // inside the encrypted JSONL, where recovery tools can use them after decryption.
        var checksums = encrypted ? [:] : plaintextChecksums
        checksums["\(manifestPrefix)/\(manifestName)"] = try ArchiveCrypto.checksum(root.appendingPathComponent(manifestName))
        checksums["\(manifestPrefix)/\(readmeName)"] = try ArchiveCrypto.checksum(root.appendingPathComponent(readmeName))
        try writeAtomically(checksumsName, in: root) { writer in
            for (path, checksum) in checksums.sorted(by: { $0.key < $1.key }) {
                try Task.checkCancellation()
                try writer.write(contentsOf: Data(checksumLine(checksum, relativePath: path).utf8))
            }
        }
    }

    private static func writeManifest(_ snapshot: Snapshot, in root: URL, salt: Data?, key: SymmetricKey?) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        let header = Header(snapshotID: snapshot.run.id, started: snapshot.run.started,
                            finished: snapshot.run.finished, mode: snapshot.run.mode, status: snapshot.run.status,
                            entryCount: snapshot.entries.count, encrypted: key != nil)
        let manifestName = key == nil ? plainManifest : encryptedManifest
        if let salt, let key {
            var plaintext = try encoder.encode(header)
            plaintext.append(0x0a)
            for entry in snapshot.entries {
                try Task.checkCancellation()
                plaintext.append(try encoder.encode(entry))
                plaintext.append(0x0a)
            }
            guard let sealed = try AES.GCM.seal(plaintext, using: key).combined else { throw invalidArchive }
            let envelope = try encoder.encode(StoredCatalog(salt: salt, payload: sealed))
            try writeAtomically(manifestName, in: root) { writer in
                try writer.write(contentsOf: envelope)
            }
        } else {
            try writeAtomically(manifestName, in: root) { writer in
                try writer.write(contentsOf: encoder.encode(header))
                try writer.write(contentsOf: Data([0x0a]))
                for entry in snapshot.entries {
                    try Task.checkCancellation()
                    try writer.write(contentsOf: encoder.encode(entry))
                    try writer.write(contentsOf: Data([0x0a]))
                }
            }
        }
        return manifestName
    }

    private static var invalidArchive: Error {
        SillageError("Le manifeste portable contient un chemin ou un fichier invalide.",
                     "The portable manifest contains an invalid path or file.")
    }

    private static func relativePath(for entry: BackupEntry, prefix: [String]) throws -> String {
        guard let components = safeComponents(entry.storedPath), components.count > prefix.count,
              Array(components.prefix(prefix.count)) == prefix else { throw invalidArchive }
        return components.dropFirst(prefix.count).joined(separator: "/")
    }

    private static func safeComponents(_ path: String) -> [String]? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return components
    }

    private static func existingNode(_ relativePath: String, in root: URL, directory: Bool) throws -> URL {
        guard let components = safeComponents(relativePath) else { throw invalidArchive }
        var candidate = root
        for (index, component) in components.enumerated() {
            candidate.appendPathComponent(component)
            let attributes = try candidate.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isSymbolicLink != true else { throw invalidArchive }
            if index < components.count - 1 {
                guard attributes.isDirectory == true else { throw invalidArchive }
            } else {
                guard directory ? attributes.isDirectory == true : attributes.isRegularFile == true else { throw invalidArchive }
            }
        }
        return candidate
    }

    private static func writeAtomically(_ name: String, in root: URL,
                                        body: (FileHandle) throws -> Void) throws {
        let target = root.appendingPathComponent(name)
        guard !files.fileExists(atPath: target.path),
              (try? target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
        else { throw invalidArchive }
        let temporary = root.appendingPathComponent(".portable-\(UUID().uuidString)")
        guard files.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw invalidArchive }
        defer { try? files.removeItem(at: temporary) }
        let writer = try FileHandle(forWritingTo: temporary)
        do {
            try body(writer)
            try writer.synchronize()
            try writer.close()
            try files.moveItem(at: temporary, to: target)
        } catch {
            try? writer.close()
            throw error
        }
    }

    private static func checksumLine(_ checksum: String, relativePath: String) -> String {
        let path = "./" + relativePath
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
        let prefix = path.contains("\\") || path.contains("\n") ? "\\" : ""
        return "\(prefix)\(checksum)  \(escaped)\n"
    }

    private static func remoteRecoveryInstructions(encrypted: Bool, manifestPrefix: String) -> String {
        let common = """
        SAUVILO — RECUPERATION CLOUD / CLOUD RECOVERY

        FRANÇAIS
        Téléchargez les objets en conservant leurs chemins depuis la racine Sauvilo.
        Ouvrez Terminal dans cette racine, au-dessus des dossiers Versions et Manifests.
        Vérification macOS :
          /usr/bin/shasum -a 256 -c \(manifestPrefix)/SHA256SUMS
        Vérification Linux :
          sha256sum -c \(manifestPrefix)/SHA256SUMS
        Tous les chemins de SHA256SUMS sont relatifs à cette racine.
        Conservez la liste des sommes avec une copie de confiance.

        Le manifeste commence par une ligne d’en-tête JSON, suivie d’un objet
        BackupEntry par ligne (schéma com.sauvilo.portable-manifest, version 1).
        Les dates sont des secondes depuis le 1er janvier 1970 UTC. storedPath est
        relatif à la racine Sauvilo. path est le chemin d’origine dans la source.
        checksum est le SHA-256 du contenu original en clair, jamais du contenu chiffré.
        Les entrées isDirectory sont des métadonnées de dossier sans contenu à hacher.
        Ces enregistrements « directoryMetadata » utilisent isDirectory=true, sans
        champ JSON directoryMetadata : recréez les dossiers puis appliquez les dates
        created/modified, sans télécharger d’objet pour ces entrées.
        Conservez ensemble les originaux, rendus retouchés, composants photo/vidéo
        des Live Photos et leurs métadonnées. Les retouches modifiables de Photos
        nécessitent un test distinct. Les exports ICS conservent les séries et leurs
        exceptions exposées par Calendrier/EventKit. Consultez leur rapport d’omissions.
        Un statut partial signale une copie partielle à examiner avant récupération.

        ENGLISH
        Download objects while preserving their paths relative to the Sauvilo root.
        Open Terminal at that root, above the Versions and Manifests directories.
        macOS verification:
          /usr/bin/shasum -a 256 -c \(manifestPrefix)/SHA256SUMS
        Linux verification:
          sha256sum -c \(manifestPrefix)/SHA256SUMS
        Every SHA256SUMS path is relative to this root. Keep the list with a trusted copy.

        The manifest begins with a JSON header followed by one BackupEntry JSON object
        per line (com.sauvilo.portable-manifest schema, version 1). Dates are seconds
        since 1 January 1970 UTC. storedPath is relative to the Sauvilo root; path is
        the original source path. checksum is the original plaintext SHA-256 digest,
        never a ciphertext digest. isDirectory entries are directory metadata with
        no payload to hash. These "directoryMetadata" records use isDirectory=true,
        without a separate directoryMetadata JSON field: recreate directories and
        apply created/modified dates without downloading an object.
        Keep originals, edited renders, Live Photo still/video components and their
        metadata together. Editable Photos adjustments need a separate fidelity test.
        ICS exports preserve series and exceptions exposed by Calendar/EventKit.
        Consult their omission report. A partial status requires review before recovery.

        """
        if !encrypted {
            return common + """

            FICHIERS EN CLAIR / UNENCRYPTED FILES
            FRANÇAIS
            SHA256SUMS contrôle les fichiers originaux référencés par storedPath, ainsi
            que le manifeste et ce document. Copiez les fichiers sélectionnés vers un
            dossier de récupération distinct en utilisant path et sourceName pour
            reconstruire leur arborescence. Appliquez les dates created/modified.
            ENGLISH
            SHA256SUMS verifies original files at their storedPath, plus the manifest
            and this document. Copy selected files into a separate recovery folder,
            rebuilding their layout using path and sourceName. Apply created/modified.

            """
        }
        // Include the documented encryption format without claiming cloud ciphertext
        // payloads were hashed locally. Local archives retain their full ciphertext list.
        let localFormat = recoveryInstructions(encrypted: true, storagePrefix: "Versions/<version>")
        let marker = "FORMAT CHIFFRE / ENCRYPTED FORMAT"
        let format = localFormat.range(of: marker).map { String(localFormat[$0.lowerBound...]) } ?? ""
        let correctedFormat = format
            .replacingOccurrences(of: "SHA256SUMS contrôle ici les fichiers chiffrés réellement présents sur disque.",
                                  with: "SHA256SUMS couvre uniquement le manifeste chiffré et ce document. Aucun SHA-256 des objets chiffrés n’est disponible ici. Après déchiffrement de chaque objet, comparez son contenu clair au checksum du manifeste.")
            .replacingOccurrences(of: "SHA256SUMS verifies the\nactual encrypted files stored on disk.",
                                  with: "SHA256SUMS covers only the encrypted manifest and this document. Ciphertext object hashes are unavailable here. Decrypt each object and compare its plaintext with checksum in the manifest.")
        return common + "\n" + correctedFormat
    }

    private static func recoveryInstructions(encrypted: Bool, storagePrefix: String) -> String {
        let common = """
        SAUVILO — RECUPERATION / RECOVERY

        FRANÇAIS
        Ouvrez Terminal dans le dossier de cette version pour contrôler les fichiers.
        Commande macOS :
          /usr/bin/shasum -a 256 -c SHA256SUMS
        Commande Linux :
          sha256sum -c SHA256SUMS

        SHA256SUMS couvre les fichiers stockés de cette version, le manifeste et ce
        document. Il suit le format shasum/sha256sum, avec les chemins relatifs et
        l’échappement standard des retours à la ligne et des barres obliques inverses.
        Ces empreintes détectent une modification des fichiers. Le fichier de sommes
        lui-même doit être conservé avec une copie de confiance.

        Le manifeste commence par une ligne d’en-tête JSON, suivie d’un objet
        BackupEntry par ligne. Le schéma com.sauvilo.portable-manifest est en version 1.
        Les dates JSON sont des nombres de secondes depuis le 1er janvier 1970 UTC.
        Le champ path est le chemin logique dans la source. sourceName et sourceID
        identifient la source. storedPath part de la racine Sauvilo. Pour retrouver
        un fichier depuis ce dossier, retirez le préfixe \(storagePrefix)/ de storedPath.
        checksum contient l’empreinte SHA-256 du contenu original en clair.
        Les entrées isDirectory décrivent les dossiers et n’ont pas de contenu à hacher.
        Les enregistrements « directoryMetadata » sont identifiés par isDirectory=true
        (aucun champ JSON directoryMetadata) : recréez le dossier puis appliquez ses
        dates created/modified, sans chercher de fichier associé.

        ENGLISH
        Open Terminal in this version folder to verify its files.
        macOS command:
          /usr/bin/shasum -a 256 -c SHA256SUMS
        Linux command:
          sha256sum -c SHA256SUMS

        SHA256SUMS covers this version’s stored payloads, its manifest and this document.
        It uses the shasum/sha256sum format, with relative paths and standard escaping
        of newlines and backslashes. The hashes detect changes in files. Keep the
        checksum list itself with a trusted copy.

        The manifest begins with one JSON header, followed by one BackupEntry JSON
        object per line. The com.sauvilo.portable-manifest schema is at version 1.
        JSON dates are seconds since 1 January 1970 UTC. path is the logical source path.
        sourceName and sourceID identify the source. storedPath starts at the Sauvilo
        archive root. From this folder, remove the \(storagePrefix)/ prefix from
        storedPath to locate a stored file.
        checksum is the SHA-256 digest of the original plaintext content.
        isDirectory entries describe folders and have no payload to hash.
        Directory metadata ("directoryMetadata") records use isDirectory=true; there
        is no separate directoryMetadata JSON field or payload. Recreate the directory,
        then apply its recorded created/modified dates.

        """
        if !encrypted {
            return common + """

            RESTAURATION DES FICHIERS NON CHIFFRES / RECOVERING UNENCRYPTED FILES

            FRANÇAIS
            Copiez le dossier de source ou les fichiers voulus vers un dossier de
            récupération distinct. Vous pouvez utiliser le Finder ou cette commande
            macOS, en remplaçant les chemins entre guillemets :
              /usr/bin/ditto "dossier source choisi" "/chemin/du/dossier de récupération"
            Les fichiers sont lisibles avec leurs applications habituelles. Consultez
            created, modified et les fichiers de métadonnées pour les dates d’origine.
            La restauration de Sauvilo applique ces dates lorsqu’elles sont archivées.

            Pour Photos, conservez ensemble les composants photo et vidéo d’une Live
            Photo, les originaux, les rendus retouchés et les métadonnées associés.
            Le retour de retouches modifiables dans Photos doit être vérifié séparément.
            Les exports ICS conservent les séries et exceptions exposées par Calendrier
            et EventKit. Consultez leur rapport pour les informations non accessibles.
            Le résultat de l’exécution et les problèmes sont consignés dans le catalogue
            de Sauvilo. status partial indique une copie partielle à examiner.

            ENGLISH
            Copy the required source folder or files to a separate recovery folder.
            Use Finder or the following macOS command, replacing the quoted paths:
              /usr/bin/ditto "selected source folder" "/path/to/recovery folder"
            Files open in their usual applications. Consult created, modified and
            accompanying metadata files for original dates. Sauvilo recovery applies
            those dates when they were recorded.

            For Photos, keep a Live Photo’s still and video components, originals,
            edited rendered resources and related metadata together. Restoring
            editable adjustments into Photos requires a separate fidelity test.
            ICS exports preserve series and exceptions exposed by Calendar and EventKit.
            Consult their report for information unavailable to the export APIs.
            The execution result and issues are held in Sauvilo’s catalogue.
            A partial status indicates a partial copy requiring review.

            """
        }
        return common + """

        FORMAT CHIFFRE / ENCRYPTED FORMAT

        FRANÇAIS
        manifest.jsonl.encrypted.json est une enveloppe JSON StoredCatalog :
        salt et payload sont encodés en Base64. La clé de 32 octets est dérivée du
        mot de passe UTF-8 et du sel par PBKDF2-HMAC-SHA256, 600000 itérations.
        payload est un bloc AES-256-GCM combiné (nonce de 12 octets, texte chiffré,
        étiquette de 16 octets), sans données d’authentification additionnelles.
        Après déchiffrement, son contenu est le manifeste JSONL décrit ci-dessus.
        Les chemins et les noms d’origine figurent dans ce manifeste chiffré.

        Chaque fichier stocké chiffré commence par les huit octets ASCII SILLAGE1.
        Viennent ensuite des blocs précédés de leur longueur sur quatre octets,
        entier non signé big-endian. Chaque bloc est un AES-GCM combiné. La clé
        du fichier est dérivée par le même PBKDF2 avec le salt de son BackupEntry.
        Les données additionnelles authentifiées sont l’indice du bloc sur huit
        octets non signés big-endian, à partir de zéro. Les blocs clairs contiennent
        jusqu’à 1048576 octets. Un dernier bloc clair vide, authentifié, termine le
        fichier ; aucun octet ne doit suivre. Comparez le SHA-256 du texte clair
        récupéré au checksum du manifeste avant de publier un fichier restauré.
        Conservez le mot de passe avec votre procédure de récupération.
        SHA256SUMS contrôle ici les fichiers chiffrés réellement présents sur disque.

        ENGLISH
        manifest.jsonl.encrypted.json is a StoredCatalog JSON envelope: salt and
        payload are Base64 encoded. Derive the 32-byte key from the UTF-8 password
        and salt with PBKDF2-HMAC-SHA256 at 600000 iterations. payload is an AES-256-GCM
        combined block (12-byte nonce, ciphertext, 16-byte tag), with no additional
        authenticated data. Decrypting it yields the JSONL manifest described above.
        Original paths and names are inside this encrypted manifest.

        Each encrypted stored file starts with the eight ASCII bytes SILLAGE1.
        Each following block has a four-byte unsigned big-endian length prefix,
        then an AES-GCM combined block. Derive its key using the same PBKDF2 and the
        salt from its BackupEntry. The additional authenticated data is the unsigned
        eight-byte big-endian block index, starting at zero. Plaintext blocks contain
        at most 1048576 bytes. A final authenticated empty plaintext block marks EOF;
        trailing bytes are invalid. Compare the recovered plaintext SHA-256 with
        checksum in the manifest before publishing a recovered file.
        Keep the password with your recovery procedure. SHA256SUMS verifies the
        actual encrypted files stored on disk.

        """
    }
}
