import Foundation
import PDFKit

struct GuidedExportInspection {
    var fileCount: Int
    var bytes: Int64
    var lastModified: Date
    var kindDescription: String
    var warnings: [String]
    var previewPaths: [String]
}

/// Inspects user-chosen files without executing shortcuts, extracting archives or reading credential values into the UI.
enum GuidedExportValidator {
    private static var files: FileManager { FileManager.default }
    private static let documentTypes: [String: Set<String>] = ["pages": ["pages"], "numbers": ["numbers"], "keynote": ["key"]]

    static func validate(url: URL, category: String) throws -> GuidedExportInspection {
        let root = url.standardizedFileURL
        let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard rootValues.isSymbolicLink != true else { throw failure("Sélectionnez les fichiers réels, pas un lien symbolique.", "Choose actual files, not a symbolic link.") }
        var candidates: [URL] = []
        var documentContainers: [URL] = []
        if rootValues.isDirectory == true {
            if documentTypes[category]?.contains(root.pathExtension.lowercased()) == true { documentContainers.append(root) }
            var enumerationFailure: Error?
            guard let walker = files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                errorHandler: { _, error in enumerationFailure = error; return false }) else { throw invalid }
            for case let file as URL in walker {
                try Task.checkCancellation()
                guard candidates.count < 100_000 else { throw failure("Choisissez un dossier d’export plus précis (100 000 fichiers maximum).", "Choose a narrower export folder (100,000 files maximum).") }
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { throw failure("Le dossier contient un lien symbolique. Sélectionnez un export autonome.", "The folder contains a symbolic link. Choose a self-contained export.") }
                if values.isDirectory == true, documentTypes[category]?.contains(file.pathExtension.lowercased()) == true {
                    documentContainers.append(file)
                }
                if values.isRegularFile == true && ![".DS_Store", ".localized"].contains(file.lastPathComponent) { candidates.append(file) }
            }
            if let enumerationFailure { throw enumerationFailure }
        } else if rootValues.isRegularFile == true { candidates = [root] }
        else { throw invalid }
        guard !candidates.isEmpty else { throw failure("Ce dossier ne contient aucun fichier à sauvegarder.", "This folder contains no files to back up.") }

        var bytes: Int64 = 0
        var lastModified = Date.distantPast
        var recognized = false
        for container in documentContainers {
            if try validIWorkPackage(container) { recognized = true }
        }
        var warnings: [String] = []
        var preview: [String] = []
        var kinds = Set<String>()
        for file in candidates {
            try Task.checkCancellation()
            let attrs = try files.attributesOfItem(atPath: file.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            bytes += size
            lastModified = max(lastModified, attrs[.modificationDate] as? Date ?? .distantPast)
            let relative = rootValues.isDirectory == true ? String(file.path.dropFirst(root.path.count + 1)) : file.lastPathComponent
            if preview.count < 20 { preview.append(relative) }
            let ext = file.pathExtension.lowercased()
            let prefix = try readPrefix(file, count: 65_536)
            let isPDF = prefix.starts(with: Data("%PDF-".utf8)) && (PDFDocument(url: file)?.pageCount ?? 0) > 0
            let isZIP = prefix.starts(with: Data([0x50, 0x4b, 0x03, 0x04])) || prefix.starts(with: Data([0x50, 0x4b, 0x05, 0x06]))
            let text = String(data: prefix, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isHTML = ["<!doctype", "<html", "<meta", "<head"].contains { text.lowercased().hasPrefix($0) }
            let isText = !prefix.contains(0) && !text.isEmpty
            let audio = isAudio(prefix, ext: ext)
            let image = isImage(prefix)
            let video = prefix.count >= 12 && String(data: prefix[4..<8], encoding: .ascii) == "ftyp"
            var accepted = false
            switch category {
            case "notes": accepted = isPDF || (["md", "markdown", "txt"].contains(ext) && isText) || (["html", "htm"].contains(ext) && isHTML)
            case "messages":
                accepted = isPDF || audio || image || video || (["txt", "html", "htm"].contains(ext) && isText)
                if ["docx", "xlsx"].contains(ext), isZIP {
                    let paths = try zipPaths(file)
                    accepted = paths.contains("[Content_Types].xml") && paths.contains { $0.hasPrefix(ext == "docx" ? "word/" : "xl/") }
                }
            case "faceTime", "voiceMemos": accepted = audio || video
            case "freeform": accepted = isPDF
            case "safari":
                if ext == "zip", isZIP {
                    let paths = try zipPaths(file)
                    accepted = paths.contains { ["html", "htm", "json", "csv"].contains(($0 as NSString).pathExtension.lowercased()) }
                    if preview.count == 1 { preview = Array(paths.prefix(20)) }
                    warnings.append(local("Le ZIP est conservé sans extraction. Il peut contenir mots de passe ou cartes : une destination chiffrée est obligatoire.", "The ZIP is retained without extraction. It may include passwords or cards: an encrypted destination is required."))
                } else if isHTML { accepted = true }
                else if ext == "json" { accepted = try validJSON(file, size: size) }
                else if ext == "csv" { accepted = try validPasswordCSV(file, size: size) }
            case "passwords":
                if ext == "csv" { accepted = try validPasswordCSV(file, size: size) }
            case "mail":
                accepted = (ext == "eml" && text.contains(":") && (text.contains("\n\n") || text.contains("\r\n\r\n"))) ||
                    ((ext == "mbox" || file.lastPathComponent == "mbox") && text.hasPrefix("From "))
            case "shortcuts":
                if ext == "shortcut" {
                    if prefix.starts(with: Data("bplist00".utf8)) || text.hasPrefix("<?xml") {
                        if size <= 64 * 1024 * 1024,
                           let object = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), options: [], format: nil) as? [String: Any] {
                            accepted = object["WFWorkflowActions"] is [[String: Any]]
                        }
                    } else if prefix.starts(with: Data("AEA1".utf8)) || (prefix.first == 0x30 && size >= 32) {
                        accepted = true
                        warnings.append(local("Conteneur de raccourci signé opaque : sa signature sera vérifiée par Raccourcis à l’import. Sauvilo ne l’exécute pas.", "Opaque signed shortcut container: Shortcuts verifies its signature on import. Sauvilo never runs it."))
                    }
                }
            case "pages", "numbers", "keynote":
                if documentTypes[category]?.contains(ext) == true && isZIP {
                    accepted = recognizedIWorkPaths(try zipPaths(file))
                }
            case "wallet":
                if ext == "pkpass", isZIP {
                    let paths = Set(try zipPaths(file))
                    accepted = paths.contains("pass.json") && paths.contains("manifest.json") && paths.contains("signature")
                    warnings.append(local("Passe Wallet uniquement. La signature n’est pas validée par cet inventaire ; aucune carte Apple Pay n’est exportée.", "Wallet pass only. This inventory does not validate its signature; Apple Pay cards are not exported."))
                }
            case "photos": accepted = image || video
            case "contacts": accepted = ext == "vcf" && text.contains("BEGIN:VCARD")
            case "calendars", "reminders": accepted = ext == "ics" && text.contains("BEGIN:VCALENDAR")
            case "drive", "applePrivacy": accepted = size > 0
            default: throw failure("Cette catégorie ne dispose pas d’un export de fichier pris en charge. Consultez le guide avant de continuer.", "This category has no supported file export. Read the guide before continuing.")
            }
            if accepted { recognized = true; kinds.insert(ext.isEmpty ? "fichier" : ext.uppercased()) }
        }
        guard recognized, bytes > 0 else { throw failure("Aucun export correspondant à cette catégorie n’a été reconnu. Vérifiez le format indiqué dans le guide.", "No matching export was recognized. Check the format listed in the guide.") }
        if rootValues.isDirectory == true && candidates.count > 1 {
            warnings.append(local("Tous les fichiers de ce dossier seront copiés, y compris les pièces jointes et fichiers annexes. Vérifiez la liste avant d’ajouter la source.", "Every file in this folder will be copied, including attachments and sidecars. Review the list before adding the source."))
        }
        if ["notes", "messages", "freeform"].contains(category) {
            warnings.append(local("Un PDF ou rendu HTML est une archive de consultation. Il ne restitue pas automatiquement les fonctions modifiables, conversations ou droits de partage de l’app d’origine.", "A PDF or HTML rendering is a readable archive. It does not automatically restore editable features, conversations or sharing rights in the original app."))
        }
        if lastModified == .distantPast { throw invalid }
        return GuidedExportInspection(fileCount: candidates.count, bytes: bytes, lastModified: lastModified,
            kindDescription: kinds.sorted().joined(separator: ", "), warnings: Array(Set(warnings)).sorted(), previewPaths: preview)
    }

    private static func recognizedIWorkPaths(_ names: [String]) -> Bool {
        names.contains { $0 == "Index/Document.iwa" || $0 == "Document.iwa" || $0 == "index.xml" || $0 == "index.apxl" }
    }
    private static func validIWorkPackage(_ folder: URL) throws -> Bool {
        for relative in ["Index/Document.iwa", "index.xml", "index.apxl"] {
            let file = folder.appendingPathComponent(relative)
            if let attrs = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
               attrs.isRegularFile == true, attrs.isSymbolicLink != true, (attrs.fileSize ?? 0) > 0 { return true }
        }
        let index = folder.appendingPathComponent("Index.zip")
        if files.fileExists(atPath: index.path) { return try recognizedIWorkPaths(zipPaths(index)) }
        return false
    }

    private static func readPrefix(_ file: URL, count: Int) throws -> Data {
        let reader = try FileHandle(forReadingFrom: file); defer { try? reader.close() }
        return try reader.read(upToCount: count) ?? Data()
    }
    private static func validJSON(_ file: URL, size: Int64) throws -> Bool {
        guard size > 0 && size <= 64 * 1024 * 1024 else { throw invalid }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        return object is [String: Any] || object is [Any]
    }
    private static func validPasswordCSV(_ file: URL, size: Int64) throws -> Bool {
        guard size > 0 && size <= 64 * 1024 * 1024 else { throw invalid }
        let data = try Data(contentsOf: file)
        guard var text = String(data: data, encoding: .utf8), !text.contains("\0") else { return false }
        if text.first == "\u{feff}" { text.removeFirst() }
        let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard lines.count >= 2 else { return false }
        let header = lines[0].lowercased().replacingOccurrences(of: "\"", with: "")
        let columns = Set(header.components(separatedBy: CharacterSet(charactersIn: ",;")).map { $0.trimmingCharacters(in: .whitespaces) })
        return !columns.isDisjoint(with: ["password", "mot de passe"]) && !columns.isDisjoint(with: ["url", "username", "nom d’utilisateur", "nom d'utilisateur"])
    }
    private static func isAudio(_ data: Data, ext: String) -> Bool {
        if data.starts(with: Data("RIFF".utf8)) && data.count > 12 { return String(data: data[8..<12], encoding: .ascii) == "WAVE" }
        if data.starts(with: Data("FORM".utf8)) && data.count > 12 { return ["AIFF", "AIFC"].contains(String(data: data[8..<12], encoding: .ascii) ?? "") }
        if ["caff", "fLaC", "ID3"].contains(where: { data.starts(with: Data($0.utf8)) }) { return true }
        if data.count > 2 && data[0] == 0xff && data[1] & 0xe0 == 0xe0 && ["mp3", "aac"].contains(ext) { return true }
        return data.count >= 12 && String(data: data[4..<8], encoding: .ascii) == "ftyp" && ["m4a", "m4b", "mp4"].contains(ext)
    }
    private static func isImage(_ data: Data) -> Bool {
        data.starts(with: Data([0xff, 0xd8, 0xff])) || data.starts(with: Data([137, 80, 78, 71, 13, 10, 26, 10])) ||
            data.starts(with: Data("GIF8".utf8)) || data.starts(with: Data([0x49, 0x49, 0x2a, 0])) || data.starts(with: Data([0x4d, 0x4d, 0, 0x2a]))
    }

    /// Reads the ZIP central directory without decompressing or executing a payload. ZIP64 is rejected explicitly.
    static func zipPaths(_ file: URL) throws -> [String] {
        let reader = try FileHandle(forReadingFrom: file); defer { try? reader.close() }
        let size = try reader.seekToEnd()
        let tailSize = min(UInt64(65_557), size)
        try reader.seek(toOffset: size - tailSize)
        let tail = try reader.read(upToCount: Int(tailSize)) ?? Data()
        func u16(_ d: Data, _ i: Int) -> Int { Int(d[i]) | Int(d[i + 1]) << 8 }
        func u32(_ d: Data, _ i: Int) -> UInt64 { UInt64(d[i]) | UInt64(d[i + 1]) << 8 | UInt64(d[i + 2]) << 16 | UInt64(d[i + 3]) << 24 }
        guard tail.count >= 22 else { throw invalid }
        var end: Int?
        for index in stride(from: tail.count - 22, through: 0, by: -1) where tail[index..<index + 4] == Data([0x50, 0x4b, 0x05, 0x06]) {
            if index + 22 + u16(tail, index + 20) == tail.count { end = index; break }
        }
        guard let end, u16(tail, end + 4) == 0, u16(tail, end + 6) == 0,
              u16(tail, end + 8) == u16(tail, end + 10) else { throw invalid }
        let count = u16(tail, end + 10), length = u32(tail, end + 12), offset = u32(tail, end + 16)
        guard count != 65_535, length != 0xffff_ffff, offset != 0xffff_ffff,
              count <= 100_000, length <= 32 * 1024 * 1024, offset <= size, length <= size - offset else {
            throw failure("Le ZIP est trop volumineux, utilise ZIP64 ou présente un annuaire invalide. Choisissez les fichiers exportés décompressés.", "The ZIP is too large, uses ZIP64 or has an invalid directory. Choose the extracted export files instead.")
        }
        try reader.seek(toOffset: offset)
        let directory = try reader.read(upToCount: Int(length)) ?? Data()
        var position = 0
        var names: [String] = []
        for _ in 0..<count {
            guard position + 46 <= directory.count, directory[position..<position + 4] == Data([0x50, 0x4b, 0x01, 0x02]) else { throw invalid }
            let n = u16(directory, position + 28), extra = u16(directory, position + 30), comment = u16(directory, position + 32)
            guard n > 0, position + 46 + n + extra + comment <= directory.count else { throw invalid }
            let data = directory.subdata(in: position + 46..<position + 46 + n)
            guard let name = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
                  !name.hasPrefix("/"), !name.hasPrefix("\\"), !name.contains("\0"),
                  !name.replacingOccurrences(of: "\\", with: "/").split(separator: "/").contains(where: { $0 == ".." || $0 == "." || $0.contains(":") }) else { throw invalid }
            // Reject symbolic-link archive entries. Keeping them opaque is not a reason to call the export self-contained.
            let mode = UInt32(u32(directory, position + 38) >> 16)
            guard mode & 0xf000 != 0xa000 else { throw invalid }
            if !name.hasSuffix("/") { names.append(name) }
            position += 46 + n + extra + comment
        }
        guard position == directory.count else { throw invalid }
        return names
    }
    private static var invalid: SillageError { failure("Le fichier ne correspond pas à un export valide ou autonome.", "The file is not a valid, self-contained export.") }
    private static func local(_ fr: String, _ en: String) -> String { SauviloLocale.french ? fr : en }
    private static func failure(_ fr: String, _ en: String) -> SillageError { SillageError(fr, en) }
}
