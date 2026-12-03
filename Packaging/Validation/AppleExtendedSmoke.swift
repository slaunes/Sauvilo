import CoreGraphics
import Foundation

/// Synthetic fixtures only: scripts compile but never execute; no personal stores, credentials or account reads.
@main
struct AppleExtendedSmoke {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Sauvilo-AppleExtended-Fixture-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var failures: [String] = []
        var checks = 0
        func check(_ condition: Bool, _ name: String) { checks += 1; if !condition { failures.append(name) } }
        func rejects(_ name: String, _ body: () throws -> Void) {
            checks += 1
            do { try body(); failures.append(name + " (accepted invalid input)") } catch { }
        }
        func write(_ relative: String, _ data: Data) throws -> URL {
            let file = root.appendingPathComponent(relative)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
            return file
        }
        func text(_ relative: String, _ value: String) throws -> URL { try write(relative, Data(value.utf8)) }
        func outsideLiterals(_ script: String) -> String {
            var quoted = false, escaped = false
            var result = ""
            for scalar in script.unicodeScalars {
                if quoted {
                    if escaped { escaped = false }
                    else if scalar == "\\" { escaped = true }
                    else if scalar == "\"" { quoted = false }
                    if scalar == "\n" { result += "\n" } else { result += " " }
                } else if scalar == "\"" { quoted = true; result += " " }
                else { result.unicodeScalars.append(scalar) }
            }
            return result
        }
        let injection = "Account \\\"\r\nend tell\r\ndo shell script \"never-run\"\r\ntell application \"Mail\""
        let mailboxPath = ["Boîte 📬", "nested \"quoted\" \\ path", injection]
        let scripts = [MailSources.accountsScript,
            MailSources.mailboxesScript(accountID: injection),
            MailSources.messageScript(accountID: injection, path: mailboxPath, messageID: 42),
            MailSources.attachmentScript(accountID: injection, path: mailboxPath, messageID: 42,
                attachmentID: injection, to: root.appendingPathComponent("attachment \"quoted\".bin")),
            MailSources.messageScript(accountID: "fixture-account", path: ["Inbox"], messageID: 42),
            MailSources.attachmentScript(accountID: "fixture-account", path: ["Inbox"], messageID: 42,
                attachmentID: "fixture-attachment", to: root.appendingPathComponent("attachment.bin"))]
        for (index, source) in scripts.enumerated() {
            var error: NSDictionary?
            let script = NSAppleScript(source: source)
            check(script?.compileAndReturnError(&error) == true, "Mail script \(index) compile-only: \(error?[NSAppleScript.errorNumber] ?? 0) \(error?[NSAppleScript.errorMessage] ?? "") \(error?[NSAppleScript.errorRange] ?? "")")
            let code = outsideLiterals(source)
            let forbidden = #"(?im)^\s*(send|move|delete|do\s+shell\s+script|make\s+new)\b|\b(password|credentials)\b|\bset\s+(read\s+status|flagged\s+status)\s+of\b"#
            check(code.range(of: forbidden, options: .regularExpression) == nil, "Mail script \(index) contains no library/credential mutation command")
        }
        check(scripts[1].contains("my collectBoxes") && scripts[1].contains("mailboxes of b"), "Mail traverses nested mailboxes")
        for field in ["source of m", "subject of m", "sender of m", "date received of m", "date sent of m", "read status of m", "flagged status of m", "MIME type of a", "downloaded of a"] {
            check(scripts[2].contains(field), "Mail message field \(field)")
        }
        check(outsideLiterals(scripts[3]).contains("save (mail attachment id"), "Mail attachment export saves a local attachment")
        func signed64(_ value: Int64) -> NSAppleEventDescriptor {
            var native = value
            let bytes = withUnsafeBytes(of: &native) { Data($0) }
            return NSAppleEventDescriptor(descriptorType: typeSInt64, data: bytes)!
        }
        check(try MailSources.messageID(NSAppleEventDescriptor(int32: Int32.max)) == Int(Int32.max), "Mail preserves signed 32-bit IDs")
        for value: Int64 in [2_147_483_648, 4_294_967_297, 9_007_199_254_740_993, Int64.max] {
            let descriptor = signed64(value)
            // Foundation's independent descriptor-to-text conversion confirms our fixture uses AppleEvent's native byte representation.
            check(descriptor.stringValue == String(value), "Mail 64-bit fixture agrees with Foundation for \(value)")
            check(try MailSources.messageID(descriptor) == Int(value), "Mail preserves every bit of 64-bit ID \(value)")
        }
        if let coerced = NSAppleEventDescriptor(int32: 123456).coerce(toDescriptorType: typeSInt64) {
            check(try MailSources.messageID(coerced) == 123456, "Mail reads Foundation-created SInt64 coercion")
        } else { check(false, "Foundation SInt64 fixture coercion") }
        for value: Int64 in [0, -1, Int64.min] {
            rejects("Mail rejects nonpositive 64-bit message ID \(value)") { _ = try MailSources.messageID(signed64(value)) }
        }
        rejects("Mail rejects negative 32-bit message ID") { _ = try MailSources.messageID(NSAppleEventDescriptor(int32: -1)) }
        rejects("Mail rejects zero 32-bit message ID") { _ = try MailSources.messageID(NSAppleEventDescriptor(int32: 0)) }
        for count in [0, 7, 9, 16] {
            let malformed = NSAppleEventDescriptor(descriptorType: typeSInt64, data: Data(repeating: 1, count: count))!
            rejects("Mail rejects malformed/overflow 64-bit payload length \(count)") { _ = try MailSources.messageID(malformed) }
        }
        rejects("Mail rejects unsigned 64-bit overflow") {
            let descriptor = NSAppleEventDescriptor(descriptorType: typeUInt64, data: Data(repeating: 255, count: 8))!
            _ = try MailSources.messageID(descriptor)
        }
        rejects("Mail rejects decimal overflow text rather than coercing") { _ = try MailSources.messageID(NSAppleEventDescriptor(string: "9223372036854775808")) }
        rejects("Mail rejects floating-point message IDs rather than rounding") { _ = try MailSources.messageID(NSAppleEventDescriptor(double: 42.5)) }
        func descriptorList(_ values: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
            let result = NSAppleEventDescriptor.list()
            for (index, value) in values.enumerated() { result.insert(value, at: index + 1) }
            return result
        }
        func stringList(_ values: [String]) -> NSAppleEventDescriptor {
            descriptorList(values.map { NSAppleEventDescriptor(string: $0) })
        }
        let availableRows = descriptorList([
            descriptorList([stringList(["Inbox"]), descriptorList([NSAppleEventDescriptor(int32: 42), signed64(4_294_967_297)])]),
            descriptorList([stringList(["Readable Empty"]), descriptorList([])]),
            descriptorList([stringList(["Virtual Parent", "Readable Child"]), descriptorList([NSAppleEventDescriptor(int32: 99)])])])
        let exactMailError = "Mail got an error: Can't get every message of mailbox Notes of account fixture-account."
        let mailboxErrors = descriptorList([
            descriptorList([stringList(["Notes"]), NSAppleEventDescriptor(string: "messages"), NSAppleEventDescriptor(int32: -1728), NSAppleEventDescriptor(string: exactMailError)]),
            descriptorList([stringList(["Virtual Parent"]), NSAppleEventDescriptor(string: "children"), NSAppleEventDescriptor(int32: -10000), NSAppleEventDescriptor(string: "The AppleEvent handler failed.")])])
        let partialMailboxes = try MailSources.decodeMailboxes(descriptorList([availableRows, mailboxErrors]), accountID: "fixture-account")
        check(partialMailboxes.rows.count == 3 && partialMailboxes.rows[0].messageIDs == [42, 4_294_967_297], "Mail inaccessible sibling does not hide successful mailbox IDs")
        check(partialMailboxes.rows[1].components == ["Readable Empty"] && partialMailboxes.rows[1].messageIDs.isEmpty, "Mail explicitly readable empty mailbox remains distinct")
        check(!partialMailboxes.rows.contains { $0.components == ["Notes"] }, "Mail inaccessible mailbox is never represented as empty")
        check(partialMailboxes.rows[2].components == ["Virtual Parent", "Readable Child"], "Mail readable descendants survive a parent issue")
        check(partialMailboxes.issues.count == 2 && partialMailboxes.issues[0].contains("[fixture-account] / Notes / messages [-1728]") && partialMailboxes.issues[0].contains(exactMailError), "Mail issue preserves account, exact path, operation, code and original error")
        check(partialMailboxes.issues[1].contains("Virtual Parent / children [-10000]"), "Mail child-enumeration errors are explicitly partial")
        let whollyInaccessible = try MailSources.decodeMailboxes(descriptorList([descriptorList([]), mailboxErrors]), accountID: "fixture-account")
        check(whollyInaccessible.rows.isEmpty && !whollyInaccessible.issues.isEmpty, "Mail all-inaccessible response remains a failure report, not an empty successful account")
        let genuinelyEmpty = try MailSources.decodeMailboxes(descriptorList([descriptorList([]), descriptorList([])]), accountID: "fixture-account")
        check(genuinelyEmpty.rows.isEmpty && genuinelyEmpty.issues.isEmpty, "Mail genuinely empty response stays distinguishable")
        rejects("Mail rejects malformed issue channel") {
            _ = try MailSources.decodeMailboxes(descriptorList([availableRows, descriptorList([descriptorList([stringList(["Notes"]), NSAppleEventDescriptor(string: "messages")])])]), accountID: "fixture-account")
        }
        rejects("Mail rejects legacy/ambiguous mailbox response") { _ = try MailSources.decodeMailboxes(availableRows, accountID: "fixture-account") }
        let raw = "From: fixture@example.test\nDate: Tue, 17 Nov 2026 10:00:00 +0000\r\nSubject: Café 📷\r\n\r\nBody 1\rBody 2\n"
        let normalized = try MailSources.messageData(raw)
        let normalizedText = String(data: normalized, encoding: .utf8)!
        check(normalizedText == "From: fixture@example.test\r\nDate: Tue, 17 Nov 2026 10:00:00 +0000\r\nSubject: Café 📷\r\n\r\nBody 1\r\nBody 2\r\n", "Mail normalizes mixed newlines to RFC CRLF, retaining UTF-8")
        check(try MailSources.messageData(normalizedText) == normalized, "Mail normalization is idempotent")
        for (label, value) in [("empty", ""), ("no header/body separator", "From: x\nSubject: x"),
            ("NUL", "From: x\n\nbody\0tail"), ("body-only header impostor", "Subject: x\n\nFrom: body"), ("arbitrary text", "hello\n\nworld")] {
            rejects("Mail rejects \(label)") { _ = try MailSources.messageData(value) }
        }
        for value in ["", ".", ".."] { check(MailSources.safeName(value) == "Attachment", "Mail safe fallback \(value)") }
        let unsafeName = MailSources.safeName("../a:b\\c\"d\0é📷")
        check(!unsafeName.contains("/") && !unsafeName.contains(":") && !unsafeName.contains("\\") && !unsafeName.contains("\0"), "Mail attachment filename removes path separators and control characters")
        check(MailSources.safeName(String(repeating: "é📷", count: 100)).utf8.count <= 150, "Mail attachment UTF-8 byte bound")

        let leaf: (String, String, String) -> [String: Any] = { title, url, id in
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "URIDictionary": ["title": title], "URLString": url, "WebBookmarkUUID": id]
        }
        var reading = leaf("Lecture été", "https://example.test/lecture", "reading-id")
        reading["ReadingList"] = ["DateAdded": Date(timeIntervalSince1970: 1_600_000_000)]
        let title = "Été & <script>alert('fixture')</script> 📷"
        let plist: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeList", "Title": "Root", "WebBookmarkUUID": "root-id", "Children": [
            ["WebBookmarkType": "WebBookmarkTypeList", "Title": "Dossier café", "WebBookmarkUUID": "folder-id", "Children": [
                leaf(title, "https://example.test/?q=\"&x=<fixture>", "web-id"),
                leaf("Unsafe JS", "javascript:alert('fixture')", "js-id"), leaf("Unsafe Data", "data:text/html,<script>fixture</script>", "data-id")]],
            ["WebBookmarkType": "WebBookmarkTypeList", "Title": "com.apple.ReadingList", "WebBookmarkUUID": "reading-folder", "Children": [reading]]]]
        let original = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let source = try write("Safari/Bookmarks.plist", original)
        let historical = Date(timeIntervalSince1970: 1_600_001_234)
        try fm.setAttributes([.modificationDate: historical], ofItemAtPath: source.path)
        let parsed = try SafariBookmarksSource.parse(original)
        check(parsed.identifier == "root-id" && parsed.children[0].identifier == "folder-id", "Safari preserves folder hierarchy and IDs")
        check(parsed.children[0].children[0].title == title && parsed.children[0].children[0].identifier == "web-id", "Safari preserves UTF-8 title and leaf ID")
        check(parsed.children[1].readingList && parsed.children[1].children[0].readingList, "Safari marks reading-list folder and entries")
        check(SafariBookmarksSource.count(parsed) == 4, "Safari counts links, not folders")
        let destination = root.appendingPathComponent("SafariExport")
        try SafariBookmarksSource.stage(from: source, into: destination)
        check(try Data(contentsOf: destination.appendingPathComponent("Original-Bookmarks.plist")) == original, "Safari preserves source bytes exactly")
        let archive = try JSONDecoder().decode(SafariBookmarksSource.Archive.self, from: Data(contentsOf: destination.appendingPathComponent("Bookmarks.json")))
        check(archive.bookmarks == parsed && archive.bookmarkCount == 4, "Safari JSON round-trip tree and identifiers")
        let html = try String(contentsOf: destination.appendingPathComponent("Bookmarks.html"), encoding: .utf8)
        check(html.contains("charset=UTF-8") && html.contains("Content-Security-Policy") && html.contains("default-src 'none'"), "Safari UTF-8 and restrictive CSP")
        check(html.contains("&lt;script&gt;") && !html.contains("<script>"), "Safari escapes title/URL markup")
        check(!html.lowercased().contains("href=\"javascript:") && !html.lowercased().contains("href=\"data:"), "Safari unsafe schemes remain inert")
        check(archive.bookmarks.children[0].children[1].url?.hasPrefix("javascript:") == true, "Safari retains inactive original URLs in JSON")
        for name in ["Original-Bookmarks.plist", "Bookmarks.json", "Bookmarks.html"] {
            let date = try destination.appendingPathComponent(name).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
            check(abs(date.timeIntervalSince(historical)) < 0.01, "Safari source modification date preserved: \(name)")
        }
        for (name, object) in [("missing root Children", ["Unknown": true]), ("unknown node schema", ["Children": [], "WebBookmarkType": "Unknown"]),
            ("leaf missing URL", ["Children": [["WebBookmarkType": "WebBookmarkTypeLeaf"]]])] as [(String, [String: Any])] {
            let bytes = try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
            rejects("Safari rejects \(name)") { _ = try SafariBookmarksSource.parse(bytes) }
        }
        rejects("Safari rejects truncated plist") { _ = try SafariBookmarksSource.parse(original.prefix(12)) }
        let safariLink = root.appendingPathComponent("SafariLink.plist")
        try fm.createSymbolicLink(at: safariLink, withDestinationURL: source)
        rejects("Safari rejects source symlink") { try SafariBookmarksSource.stage(from: safariLink, into: root.appendingPathComponent("not-created")) }

        let pdf = root.appendingPathComponent("Exports/note.pdf")
        try fm.createDirectory(at: pdf.deletingLastPathComponent(), withIntermediateDirectories: true)
        var page = CGRect(x: 0, y: 0, width: 100, height: 100)
        guard let consumer = CGDataConsumer(url: pdf as CFURL), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw NSError(domain: "AppleExtendedSmoke.PDF", code: 1)
        }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 10, y: 10, width: 30, height: 30))
        context.endPDFPage()
        context.closePDF()
        let note = try GuidedExportValidator.validate(url: pdf, category: "notes")
        check(note.fileCount == 1 && note.bytes > 0 && note.kindDescription.contains("PDF"), "Guided PDF notes metadata")
        check(!note.warnings.isEmpty, "Guided rendered notes explain fidelity limits")
        rejects("Guided rejects PDF magic-header impostor") {
            _ = try GuidedExportValidator.validate(url: text("Exports/header-only.pdf", "%PDF-1.7\nnot a document\n%%EOF\n"), category: "notes")
        }
        let csvValue = "Title,URL,Username,Password\nFixture,https://example.test,FIXTURE_USERNAME_DO_NOT_PREVIEW,FIXTURE_SECRET_DO_NOT_PREVIEW\n"
        let csv = try text("Exports/passwords.csv", csvValue)
        let password = try GuidedExportValidator.validate(url: csv, category: "passwords")
        let described = String(describing: password)
        check(password.previewPaths == ["passwords.csv"] && !described.contains("FIXTURE_SECRET_DO_NOT_PREVIEW") && !described.contains("FIXTURE_USERNAME_DO_NOT_PREVIEW"), "Password CSV inspection previews metadata, never values")
        rejects("Guided rejects password CSV missing password column") { _ = try GuidedExportValidator.validate(url: text("Exports/not-passwords.csv", "Name,URL\nFixture,https://example.test\n"), category: "passwords") }
        rejects("Guided rejects header-only password CSV") { _ = try GuidedExportValidator.validate(url: text("Exports/header.csv", "URL,Username,Password\n"), category: "passwords") }
        let eml = try text("Exports/message.eml", "From: fixture@example.test\nDate: Tue, 17 Nov 2026 10:00:00 +0000\n\nFixture body\n")
        check(try GuidedExportValidator.validate(url: eml, category: "mail").kindDescription == "EML", "Guided EML recognition")
        let mbox = try text("Exports/archive.mbox/mbox", "From fixture@example.test Tue Nov 17 10:00:00 2026\nFrom: fixture@example.test\n\nFixture\n")
        check(try GuidedExportValidator.validate(url: mbox.deletingLastPathComponent(), category: "mail").fileCount == 1, "Guided MBOX package recognition")
        let shortcut = try write("Exports/test.shortcut", PropertyListSerialization.data(fromPropertyList: ["WFWorkflowActions": []], format: .binary, options: 0))
        check(try GuidedExportValidator.validate(url: shortcut, category: "shortcuts").kindDescription == "SHORTCUT", "Guided shortcut plist recognition without execution")
        rejects("Guided rejects shortcut action-schema impostor") {
            let fake = try write("Exports/fake.shortcut", PropertyListSerialization.data(fromPropertyList: ["WFWorkflowActions": "not-an-array"], format: .binary, options: 0))
            _ = try GuidedExportValidator.validate(url: fake, category: "shortcuts")
        }
        rejects("Guided rejects plain-text shortcut") { _ = try GuidedExportValidator.validate(url: text("Exports/text.shortcut", "never execute this fixture"), category: "shortcuts") }
        _ = try write("Exports/Document.pages/Index/Document.iwa", Data([0, 1, 2, 3]))
        let pages = root.appendingPathComponent("Exports/Document.pages")
        check(try GuidedExportValidator.validate(url: pages, category: "pages").fileCount == 1, "Guided iWork package-folder recognition")
        rejects("Guided rejects iWork extension-only impostor") {
            _ = try text("Exports/Fake.pages/unrelated.txt", "not an iWork document")
            _ = try GuidedExportValidator.validate(url: root.appendingPathComponent("Exports/Fake.pages"), category: "pages")
        }
        let m4a = try write("Exports/recording.m4a", Data([0, 0, 0, 20]) + Data("ftypM4A ".utf8) + Data(repeating: 0, count: 12))
        check(try GuidedExportValidator.validate(url: m4a, category: "voiceMemos").kindDescription == "M4A", "Guided audio container recognition")
        try fm.setAttributes([.modificationDate: historical], ofItemAtPath: m4a.path)
        let dated = try GuidedExportValidator.validate(url: m4a, category: "voiceMemos")
        check(abs(dated.lastModified.timeIntervalSince(historical)) < 0.01, "Guided retains stale export date rather than stamping it current")
        rejects("Guided rejects empty export file") { _ = try GuidedExportValidator.validate(url: write("Exports/empty.pdf", Data()), category: "notes") }
        let empty = root.appendingPathComponent("Empty")
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        rejects("Guided rejects empty export directory") { _ = try GuidedExportValidator.validate(url: empty, category: "notes") }
        rejects("Guided rejects unknown category") { _ = try GuidedExportValidator.validate(url: pdf, category: "unknown-category") }
        let exportLink = root.appendingPathComponent("note-link.pdf")
        try fm.createSymbolicLink(at: exportLink, withDestinationURL: pdf)
        rejects("Guided rejects export root symlink") { _ = try GuidedExportValidator.validate(url: exportLink, category: "notes") }
        let links = root.appendingPathComponent("LinkedExport")
        try fm.createDirectory(at: links, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: links.appendingPathComponent("note.pdf"), withDestinationURL: pdf)
        rejects("Guided rejects nested export symlink") { _ = try GuidedExportValidator.validate(url: links, category: "notes") }

        let zip = try write("Exports/Safari.zip", zipData([("Bookmarks.html", Data("<!DOCTYPE html><html>fixture</html>".utf8), 0o100644)]))
        check(try GuidedExportValidator.zipPaths(zip) == ["Bookmarks.html"], "ZIP central-directory inventory")
        let safari = try GuidedExportValidator.validate(url: zip, category: "safari")
        check(safari.previewPaths == ["Bookmarks.html"] && !safari.warnings.isEmpty, "Guided Safari ZIP metadata and sensitive-data warning")
        let pass = try write("Exports/Fixture.pkpass", zipData([("pass.json", Data("{\"formatVersion\":1}".utf8), 0o100644),
            ("manifest.json", Data("{}".utf8), 0o100644), ("signature", Data([1, 2, 3]), 0o100644)]))
        check(try GuidedExportValidator.validate(url: pass, category: "wallet").kindDescription == "PKPASS", "Guided Wallet pass shape recognition")
        for path in ["../escape.html", "/absolute.html", "..\\escape.html", "C:/absolute.html", "a/./file.html"] {
            let unsafe = try write("BadZIP/\(UUID().uuidString).zip", zipData([(path, Data("fixture".utf8), 0o100644)]))
            rejects("ZIP rejects unsafe entry \(path)") { _ = try GuidedExportValidator.zipPaths(unsafe) }
        }
        let symlinkZip = try write("BadZIP/symlink.zip", zipData([("link.html", Data("target".utf8), 0o120777)]))
        rejects("ZIP rejects symbolic-link entry") { _ = try GuidedExportValidator.zipPaths(symlinkZip) }
        let truncated = try write("BadZIP/truncated.zip", Data(try Data(contentsOf: zip).dropLast(5)))
        rejects("ZIP rejects truncated central-directory footer") { _ = try GuidedExportValidator.zipPaths(truncated) }
        rejects("Guided rejects unsafe Safari archive") { _ = try GuidedExportValidator.validate(url: symlinkZip, category: "safari") }
        let missingSignature = try write("BadZIP/missing.pkpass", zipData([("pass.json", Data("{}".utf8), 0o100644)]))
        rejects("Guided rejects incomplete Wallet package") { _ = try GuidedExportValidator.validate(url: missingSignature, category: "wallet") }
        if !failures.isEmpty {
            try FileHandle.standardError.write(contentsOf: Data((failures.map { "FAIL: " + $0 }.joined(separator: "\n") + "\n").utf8))
            throw NSError(domain: "AppleExtendedSmoke", code: failures.count)
        }
        print("PASS: \(checks) synthetic Mail compile-only/RFC, Safari tree/HTML/plist, guided formats, credential-preview isolation and unsafe ZIP/export checks; no personal reads, script execution or extraction")
    }

    /// A tiny valid stored-ZIP writer. Entry names are logical bytes only and never become filesystem paths.
    private static func zipData(_ entries: [(String, Data, UInt32)]) -> Data {
        func crc32(_ data: Data) -> UInt32 {
            var value: UInt32 = 0xffff_ffff
            for byte in data { value ^= UInt32(byte); for _ in 0..<8 { value = value & 1 == 1 ? (value >> 1) ^ 0xedb8_8320 : value >> 1 } }
            return value ^ 0xffff_ffff
        }
        func u16(_ value: UInt16) -> Data { Data([UInt8(value & 255), UInt8((value >> 8) & 255)]) }
        func u32(_ value: UInt32) -> Data { Data([UInt8(value & 255), UInt8((value >> 8) & 255), UInt8((value >> 16) & 255), UInt8((value >> 24) & 255)]) }
        var body = Data(), directory = Data()
        for (name, payload, mode) in entries {
            let bytes = Data(name.utf8), crc = crc32(payload), offset = UInt32(body.count), size = UInt32(payload.count)
            let local: [Data] = [u32(0x04034b50), u16(20), u16(0x0800), u16(0), u16(0), u16(0), u32(crc), u32(size), u32(size), u16(UInt16(bytes.count)), u16(0), bytes, payload]
            for chunk in local { body.append(chunk) }
            let central: [Data] = [u32(0x02014b50), u16(0x0314), u16(20), u16(0x0800), u16(0), u16(0), u16(0), u32(crc), u32(size), u32(size), u16(UInt16(bytes.count)), u16(0), u16(0), u16(0), u16(0), u32(mode << 16), u32(offset), bytes]
            for chunk in central { directory.append(chunk) }
        }
        let count = UInt16(entries.count)
        let footer: [Data] = [u32(0x06054b50), u16(0), u16(0), u16(count), u16(count), u32(UInt32(directory.count)), u32(UInt32(body.count)), u16(0)]
        var output = body
        output.append(directory)
        for chunk in footer { output.append(chunk) }
        return output
    }
}
