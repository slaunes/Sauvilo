import AppKit
import Foundation

/// Pure synthetic reader plus AppleScript compilation. Never executes an AppleEvent or reads Notes data.
@main struct NotesSmoke {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
    actor Fixture: NotesSources.Reader {
        let partial: Bool
        var reads: [String] = []
        var saved: [String] = []
        var renamed = false
        init(partial: Bool = false) { self.partial = partial }
        func rename() { renamed = true }
        func accounts() -> [NotesSources.Account] {
            [.init(id: "icloud-account", name: "iCloud", upgraded: true), .init(id: "other-account", name: "Other", upgraded: false)]
        }
        func folders(accountID: String) -> NotesSources.FolderListing {
            precondition(accountID == "icloud-account", "An unselected account was accessed")
            return .init(folders: [.init(id: "folder-parent", name: "Projets / Été", parentID: accountID, shared: false),
                .init(id: "folder-child", name: "../Privé: 📷", parentID: "folder-parent", shared: true)])
        }
        func noteIDs(accountID: String, folderID: String?) -> [String] {
            precondition(accountID == "icloud-account")
            if folderID == "folder-parent" { return [] }
            return partial ? ["note-1", "note-2", "locked", "unavailable"] : ["note-1", "note-2"]
        }
        func note(accountID: String, noteID: String) throws -> NotesSources.Note {
            reads.append(accountID + "/" + noteID)
            precondition(accountID == "icloud-account")
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            if noteID == "unavailable" { throw Failure("fixture: note unavailable") }
            if noteID == "locked" {
                return .init(id: noteID, name: "Locked fixture", folderID: "folder-child", created: date, modified: date,
                    passwordProtected: true, shared: false, attachments: [], issues: ["fixture: note is locked"])
            }
            let name = renamed ? "Nouveau titre" : "Même titre \" \\ 📷"
            var attachments = [NotesSources.Attachment(id: "attachment-1", name: "../image:é.png", contentIdentifier: "cid:first-image",
                created: date.addingTimeInterval(-3600), modified: date, shared: false)]
            if partial {
                attachments.append(.init(id: "attachment-fails", name: "partial.bin", contentIdentifier: "cid:missing",
                    shared: false))
                attachments.append(.init(id: "attachment-symlink", name: "linked.bin", contentIdentifier: "cid:linked", shared: false))
            }
            let html = "<h1>" + name + "</h1><div>Texte &amp; café<br><img src=\"cid:first-image\" onerror=\"alert(1)\"></div>" +
                "<script>DO_NOT_EXECUTE()</script><meta http-equiv=\"refresh\" content=\"0;url=https://invalid.example\">" +
                (partial ? "<img src=\"cid:missing\"><img src=\"https://invalid.example/tracker\">" : "")
            return .init(id: noteID, name: name, folderID: "folder-child", created: date.addingTimeInterval(-86400),
                modified: date, passwordProtected: false, shared: true, html: html, plaintext: "Texte & café 📷", attachments: attachments,
                issues: [], expectedAttachmentCount: attachments.count)
        }
        func saveAttachment(accountID: String, noteID: String, attachmentID: String, to file: URL) throws {
            precondition(accountID == "icloud-account")
            saved.append(noteID + "/" + attachmentID)
            if attachmentID == "attachment-symlink" {
                try FileManager.default.createSymbolicLink(at: file, withDestinationURL: file.deletingLastPathComponent().appendingPathComponent("not-a-real-target"))
                return
            }
            try Data(("synthetic attachment bytes / " + attachmentID).utf8).write(to: file)
            if attachmentID == "attachment-fails" { throw Failure("fixture: interrupted attachment") }
        }
    }
    actor ContainerHintFixture: NotesSources.Reader {
        let base = Fixture()
        let brokenMetadata: Bool
        let simulateMove: Bool
        var folderReads: [String: Int] = [:]
        init(brokenMetadata: Bool = false, simulateMove: Bool = false) {
            self.brokenMetadata = brokenMetadata; self.simulateMove = simulateMove
        }
        func accounts() async -> [NotesSources.Account] { await base.accounts() }
        func folders(accountID: String) async -> NotesSources.FolderListing { await base.folders(accountID: accountID) }
        func noteIDs(accountID: String, folderID: String?) async -> [String] {
            if let folderID {
                folderReads[folderID, default: 0] += 1
                if simulateMove && folderID == "folder-child" && folderReads[folderID, default: 0] > 1 { return [] }
            }
            return await base.noteIDs(accountID: accountID, folderID: folderID)
        }
        func note(accountID: String, noteID: String) throws -> NotesSources.Note {
            throw Failure("Regression: legacy container/id getter is unavailable")
        }
        func note(accountID: String, noteID: String, folderIDHint: String?) async throws -> NotesSources.Note {
            var value = try await base.note(accountID: accountID, noteID: noteID)
            value.folderID = folderIDHint ?? ""
            if brokenMetadata {
                value.created = nil; value.modified = nil
                value.issues = ["fixture metadata [-1728] unavailable; body remains independently readable"]
            }
            return value
        }
        func saveAttachment(accountID: String, noteID: String, attachmentID: String, to file: URL) async throws {
            try await base.saveAttachment(accountID: accountID, noteID: noteID, attachmentID: attachmentID, to: file)
        }
    }
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data(("FAIL Notes: " + error.localizedDescription + "\n").utf8)); exit(1)
        }
    }
    static func run() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Sauvilo-Notes-Fixture-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        func check(_ condition: Bool, _ text: String) throws { if !condition { throw Failure(text) } }
        func metadata(in folder: URL) throws -> [(URL, [String: Any])] {
            let walk = files.enumerator(at: folder, includingPropertiesForKeys: nil)!
            return try walk.compactMap { value -> (URL, [String: Any])? in
                guard let url = value as? URL, url.lastPathComponent == "metadata.json" else { return nil }
                return (url, try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any])
            }
        }
        let fixture = Fixture()
        let export = root.appendingPathComponent("Complete")
        let issues = try await NotesSources.stage(into: export, icloudOnly: true, containerIDs: nil, reader: fixture, progress: { _ in })
        try check(issues.isEmpty, "Clean Notes export unexpectedly partial: \(issues)")
        let notes = try metadata(in: export)
        try check(notes.count == 2 && Set(notes.compactMap { $0.1["id"] as? String }).count == 2,
                  "Same-titled notes collided or lost their own identities")
        let expectedID = NotesSources.identity("note", "icloud-account", "note-1").uuidString
        guard let (metadataURL, note) = notes.first(where: { $0.1["id"] as? String == expectedID }) else { throw Failure("Missing stable note UUID") }
        try check(note["accountID"] as? String == "icloud-account" && note["folderID"] as? String == "folder-child" &&
                  note["shared"] as? Bool == true && note["originalPlaintext"] as? String == "Texte & café 📷", "Notes source metadata was lost")
        let bundle = metadataURL.deletingLastPathComponent()
        let preview = try String(contentsOf: bundle.appendingPathComponent("index.html"), encoding: .utf8)
        try check(preview.contains("Content-Security-Policy") && preview.contains("default-src &#39;none&#39;") &&
                  preview.contains("img-src &#39;self&#39; data:") && preview.contains("form-action &#39;none&#39;"), "Offline CSP was not present")
        try check(!preview.contains("DO_NOT_EXECUTE") && !preview.contains("onerror") && !preview.contains("http-equiv=\"refresh\"") &&
                  !preview.contains("src=\"cid:") && preview.contains("src=\"Attachments/"), "Unsafe HTML or unresolved CID leaked into preview")
        try check((note["originalHTML"] as? String)?.contains("DO_NOT_EXECUTE") == true,
                  "Original HTML must remain verbatim JSON data independently of the sanitized preview")
        let attachments = note["attachments"] as! [[String: Any]]
        let relative = attachments[0]["path"] as! String
        let actual = try Data(contentsOf: bundle.appendingPathComponent(relative))
        try check(actual == Data("synthetic attachment bytes / attachment-1".utf8), "Attachment bytes were not exported")
        let hashes = attachments[0]["files"] as! [String: String]
        try check(hashes[relative] == ArchiveCrypto.checksum(bundle.appendingPathComponent(relative)), "Attachment SHA-256 mismatch")
        try check(relative.hasPrefix("Attachments/") && !relative.contains("../") && relative.hasSuffix(".png"), "Attachment filename escaped the export")
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: export.appendingPathComponent("Notes-Manifest.json"))) as! [String: Any]
        let accounts = manifest["accounts"] as! [[String: Any]]
        let folders = accounts[0]["folders"] as! [[String: Any]]
        try check(accounts.count == 1 && folders.count == 2 && folders.contains { ($0["source"] as? [String: Any])?["parentID"] as? String == "folder-parent" }, "Account/folder hierarchy was not preserved")
        try check((try String(contentsOf: export.appendingPathComponent("Notes - README.txt"), encoding: .utf8)).contains("ENGLISH"), "Bilingual recovery instructions missing")
        print("PASS: Notes account selection, nested folders, stable own UUIDs, duplicate titles, HTML/plaintext/dates/metadata, native attachment bytes and SHA-256")
        print("PASS: offline CSP, CID rewrites, active HTML removal, original HTML retained only as JSON, safe attachment filenames")

        await fixture.rename()
        let again = try await NotesSources.stage(into: export, icloudOnly: false, containerIDs: ["icloud-account"], reader: fixture, progress: { _ in })
        let renamed = try metadata(in: export)
        try check(again.isEmpty && renamed.count == 2 && Set(renamed.compactMap { $0.1["id"] as? String }) == Set(notes.compactMap { $0.1["id"] as? String }),
                  "Staging retry or note rename duplicated/lost a note identity")
        try check(renamed.allSatisfy { $0.1["title"] as? String == "Nouveau titre" }, "Stale renamed bundles remained in inventory")
        let againUnchanged = try await NotesSources.stage(into: export, icloudOnly: true, containerIDs: nil, reader: fixture, progress: { _ in })
        try check(againUnchanged.isEmpty && (try metadata(in: export)).count == 2, "Same-path staging replacement failed")
        print("PASS: source staging retry replaces only owned bundles; renames preserve UUIDs and remove stale staged paths")

        let foreign = root.appendingPathComponent("Foreign")
        try files.copyItem(at: export, to: foreign)
        let foreignMetadata = try metadata(in: foreign).first { $0.1["id"] as? String == expectedID }!.0
        let foreignBody = foreignMetadata.deletingLastPathComponent().appendingPathComponent("note.txt")
        let beforeForeign = try Data(contentsOf: foreignBody)
        try Data("foreign-marker".utf8).write(to: foreignMetadata)
        do {
            _ = try await NotesSources.stage(into: foreign, icloudOnly: true, containerIDs: nil, reader: fixture, progress: { _ in })
            throw Failure("Foreign note folder was unexpectedly replaced")
        } catch let error as Failure { throw error }
        catch {}
        try check(try Data(contentsOf: foreignMetadata) == Data("foreign-marker".utf8) && Data(contentsOf: foreignBody) == beforeForeign,
                  "A foreign existing note folder was modified")
        let linked = root.appendingPathComponent("Linked export")
        try files.createSymbolicLink(at: linked, withDestinationURL: export)
        do {
            _ = try await NotesSources.stage(into: linked, icloudOnly: true, containerIDs: nil, reader: fixture, progress: { _ in })
            throw Failure("Notes followed a caller-supplied export symlink")
        } catch let error as Failure { throw error }
        catch {}
        print("PASS: foreign bundle ownership and export-directory symlink guards reject without changing existing files")

        let partial = root.appendingPathComponent("Partial")
        let partialIssues = try await NotesSources.stage(into: partial, icloudOnly: true, containerIDs: nil, reader: Fixture(partial: true), progress: { _ in })
        let partialNotes = try metadata(in: partial)
        try check(partialNotes.count == 4 && partialIssues.contains { $0.contains("locked") } &&
                  partialIssues.contains { $0.contains("unavailable") } && partialIssues.contains { $0.contains("attachment-fails") } &&
                  partialIssues.contains { $0.contains("attachment-symlink") }, "Locked/unavailable notes or failed attachments were silently accepted")
        let all = files.enumerator(at: partial, includingPropertiesForKeys: [.isSymbolicLinkKey])!
        for case let file as URL in all {
            try check((try file.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true, "Failed export retained a symlink")
            try check(!file.lastPathComponent.hasPrefix("partial ") && !file.lastPathComponent.hasPrefix("linked "), "A failed attachment fragment remained in inventory")
        }
        print("PASS: locked/missing Notes and attachment errors remain per-note partial results; interrupted attachment bytes and symlinks stay out of inventory")

        let cancelled = root.appendingPathComponent("Cancelled")
        do {
            _ = try await NotesSources.stage(into: cancelled, icloudOnly: true, containerIDs: nil, reader: fixture, progress: { detail in
                if detail.hasSuffix("note-2") { throw CancellationError() }
            })
            throw Failure("Expected Notes cancellation")
        } catch is CancellationError {}
        let resumed = try await NotesSources.stage(into: cancelled, icloudOnly: true, containerIDs: nil, reader: fixture, progress: { _ in })
        try check(resumed.isEmpty && (try metadata(in: cancelled)).count == 2, "Cancelled Notes staging could not resume")
        do {
            _ = try await NotesSources.stage(into: root.appendingPathComponent("Unavailable"), icloudOnly: true,
                containerIDs: ["missing-account"], reader: fixture, progress: { _ in })
            throw Failure("Missing explicit account silently fell back to iCloud")
        } catch let error as Failure { throw error }
        catch {}
        print("PASS: cancellation between Notes boundaries, staging resume, and strict explicit-account selection without fallback")

        let hints = root.appendingPathComponent("Container hint")
        let hintIssues = try await NotesSources.stage(into: hints, icloudOnly: true, containerIDs: nil,
            reader: ContainerHintFixture(), progress: { _ in })
        let hinted = try metadata(in: hints)
        try check(hintIssues.isEmpty && hinted.count == 2 && hinted.allSatisfy { $0.1["folderID"] as? String == "folder-child" },
                  "A broken container-id getter prevented export using the enumerated folder ID")
        let brokenMetadata = root.appendingPathComponent("Independent metadata")
        let metadataIssues = try await NotesSources.stage(into: brokenMetadata, icloudOnly: true, containerIDs: nil,
            reader: ContainerHintFixture(brokenMetadata: true), progress: { _ in })
        let independent = try metadata(in: brokenMetadata)
        try check(independent.count == 2 && !metadataIssues.isEmpty && independent.allSatisfy {
            $0.1["originalHTML"] as? String != nil && $0.1["originalPlaintext"] as? String == "Texte & café 📷"
        }, "Unavailable metadata prevented otherwise accessible HTML/plaintext/attachment export")
        let moved = root.appendingPathComponent("Concurrent move")
        let moveIssues = try await NotesSources.stage(into: moved, icloudOnly: true, containerIDs: nil,
            reader: ContainerHintFixture(simulateMove: true), progress: { _ in })
        try check(moveIssues.contains { $0.contains("note-1") && $0.contains("note-2") },
                  "Concurrent note moves were not detected through folder membership revalidation")
        let snapshotScript = NotesSources.noteScript(accountID: "account", noteID: "known-note-id", folderIDHint: "known-folder-id")
        try check(!snapshotScript.contains("id of container") && !snapshotScript.contains("set sourceID to id of sourceNote") &&
                  snapshotScript.contains("set sourceFolder to \"known-folder-id\"") &&
                  snapshotScript.contains("set htmlText to body of sourceNote") && snapshotScript.contains("set plainText to plaintext of sourceNote"),
                  "Snapshot script still makes a container/id getter a prerequisite for body export")
        print("PASS: unavailable Notes container/id getter uses enumerated folder IDs; metadata errors preserve accessible content; concurrent moves are revalidated")

        let hostile = NotesSources.safeHTML("<svg><foreignObject><iframe src='https://invalid.example'></iframe></foreignObject></svg><p style=\"background:url(https://invalid.example)\" onmouseover='bad()'>A &amp; B</p><img src='file:///not-a-real-file'><a href='javascript:bad()'>x</a>",
            title: "<unsafe>", attachmentLinks: [:], attachments: [])
        try check(!hostile.html.contains("<iframe") && !hostile.html.contains("javascript:") && !hostile.html.contains("file:///") &&
                  !hostile.html.contains("onmouseover") && !hostile.html.contains("background:url") && hostile.html.contains("A &amp; B") && !hostile.issues.isEmpty,
                  "HTML sanitizer accepted active content or failed to report an inaccessible resource")
        let injected = "account\" & do shell script \"never-execute\" --\\\n"
        let scripts = [NotesSources.accountsScript, NotesSources.foldersScript(accountID: injected),
            NotesSources.noteIDsScript(accountID: injected, folderID: "folder\"\\\n"),
            NotesSources.noteScript(accountID: injected, noteID: "note\"\\\n", folderIDHint: "folder\"\\\n"),
            NotesSources.attachmentMetadataScript(accountID: injected, noteID: "note", first: 1, last: 40),
            NotesSources.attachmentScript(accountID: injected, noteID: "note", attachmentID: "attachment\"\\\n", to: root.appendingPathComponent("not-executed.bin"))]
        for scriptText in scripts {
            try await MainActor.run {
                var error: NSDictionary?
                guard let script = NSAppleScript(source: scriptText), script.compileAndReturnError(&error) else {
                    throw Failure("Notes AppleScript compile failed: \(error ?? [:])")
                }
            }
        }
        print("PASS: Notes scripting dictionary supports all six generated script variants; hostile IDs are quoted; compilation only, no AppleEvents executed")
        print("NOTES SYNTHETIC ALL PASSED")
    }
}
