import Foundation

/// Exports only the Safari bookmark file explicitly authorized by the user.
/// It never reads history, cookies, passwords or other browser databases.
enum SafariBookmarksSource {
    struct Bookmark: Codable, Equatable {
        var title: String
        var url: String?
        var identifier: String?
        var readingList: Bool
        var children: [Bookmark]
    }
    struct Archive: Codable {
        var schemaVersion = 1
        var source = "Safari authorized Bookmarks.plist"
        var bookmarks: Bookmark
        var bookmarkCount: Int
        var limitations = "Bookmarks and Reading List links available in the selected local file; no offline Reading List pages, history, tabs, passwords, cookies or iCloud sync completeness guarantee."
    }

    static func stage(from file: URL, into folder: URL) throws {
        let fm = FileManager.default
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let bytes = values.fileSize, bytes > 0, bytes <= 128 * 1024 * 1024 else {
            throw SillageError("Choisissez un fichier Bookmarks.plist Safari lisible, de moins de 128 Mio.",
                               "Choose a readable Safari Bookmarks.plist smaller than 128 MiB.")
        }
        let data = try Data(contentsOf: file)
        let bookmark = try parse(data)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent("Original-Bookmarks.plist"), options: .atomic)
        try encoder.encode(Archive(bookmarks: bookmark, bookmarkCount: count(bookmark)))
            .write(to: folder.appendingPathComponent("Bookmarks.json"), options: .atomic)
        try Data(html(bookmark).utf8).write(to: folder.appendingPathComponent("Bookmarks.html"), options: .atomic)
        let instructions = """
        SAUVILO — SIGNETS SAFARI / SAFARI BOOKMARKS

        FR
        Bookmarks.html peut être importé depuis le menu Fichier de Safari.
        Bookmarks.json conserve la structure, les identifiants disponibles et les liens de la liste de lecture.
        Original-Bookmarks.plist conserve les octets du fichier autorisé ; ne le recopiez pas sur une base Safari active.
        Seuls les signets et liens présents dans ce fichier local sont couverts. La synchronisation iCloud doit être terminée dans Safari.
        Les pages hors ligne de la liste de lecture, onglets, historique, mots de passe et cookies ne sont pas inclus.
        Pour les autres données exportables, utilisez l’export guidé Safari et une destination chiffrée.
        Les URL javascript/data sont conservées en JSON/plist et rendues inactives dans le HTML.

        EN
        Import Bookmarks.html using Safari’s File menu.
        Bookmarks.json preserves the tree, available identifiers and Reading List links.
        Original-Bookmarks.plist preserves the authorized file bytes; do not overwrite a running Safari database with it.
        Only bookmarks and links in this local file are covered. Let Safari finish iCloud synchronization first.
        Offline Reading List pages, tabs, history, passwords and cookies are not included.
        Use the guided Safari export and an encrypted destination for other exportable data.
        javascript/data URLs remain in JSON/plist and are inactive in the HTML rendering.
        """
        try Data(instructions.utf8).write(to: folder.appendingPathComponent("README-Safari.txt"), options: .atomic)
        if let modified = values.contentModificationDate {
            for name in ["Original-Bookmarks.plist", "Bookmarks.json", "Bookmarks.html"] {
                try fm.setAttributes([.modificationDate: modified], ofItemAtPath: folder.appendingPathComponent(name).path)
            }
        }
    }

    static func parse(_ data: Data) throws -> Bookmark {
        guard let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              object["Children"] is [Any] else { throw invalid }
        var visited = 0
        func read(_ value: [String: Any], depth: Int) throws -> Bookmark {
            visited += 1
            guard depth < 128, visited <= 200_000 else { throw invalid }
            let kind = value["WebBookmarkType"] as? String ?? "WebBookmarkTypeList"
            let title = value["Title"] as? String ?? (value["URIDictionary"] as? [String: Any])?["title"] as? String ?? ""
            let link = value["URLString"] as? String
            guard ["WebBookmarkTypeLeaf", "WebBookmarkTypeList", "WebBookmarkTypeProxy"].contains(kind) else { throw invalid }
            var children: [Bookmark] = []
            if let raw = value["Children"] {
                guard let items = raw as? [[String: Any]] else { throw invalid }
                children = try items.map { try read($0, depth: depth + 1) }
            }
            guard kind != "WebBookmarkTypeLeaf" || link?.isEmpty == false else { throw invalid }
            return Bookmark(title: title, url: link, identifier: value["WebBookmarkUUID"] as? String,
                readingList: value["ReadingList"] != nil || title == "com.apple.ReadingList", children: children)
        }
        return try read(object, depth: 0)
    }

    static func count(_ node: Bookmark) -> Int { (node.url == nil ? 0 : 1) + node.children.reduce(0) { $0 + count($1) } }

    static func html(_ node: Bookmark) -> String {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&#39;")
        }
        func lines(_ item: Bookmark) -> String {
            if let url = item.url {
                let scheme = URLComponents(string: url)?.scheme?.lowercased() ?? ""
                if ["http", "https", "ftp", "mailto"].contains(scheme) {
                    return "<DT><A HREF=\"\(escape(url))\">\(escape(item.title))</A>\n"
                }
                return "<DT><H3>\(escape(item.title))</H3><DD>\(escape(url))\n"
            }
            return "<DT><H3>\(escape(item.title))</H3>\n<DL><p>\n" + item.children.map(lines).joined() + "</DL><p>\n"
        }
        return """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <META HTTP-EQUIV="Content-Security-Policy" CONTENT="default-src 'none'; base-uri 'none'; form-action 'none'">
        <TITLE>Sauvilo — Safari</TITLE><H1>Safari</H1>
        <DL><p>
        \(node.children.map(lines).joined())</DL><p>
        """
    }
    private static var invalid: SillageError { SillageError("Le fichier Safari n’a pas une structure de signets reconnue.", "The Safari file has an unsupported bookmark structure.") }
}
