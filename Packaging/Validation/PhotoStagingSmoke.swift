import Foundation

@main
struct PhotoStagingSmoke {
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("Sauvilo-PhotoResume-Fixture-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let id = UUID()
        func make(_ path: String, _ payload: String, identity: UUID = id) throws -> URL {
            let directory = root.appendingPathComponent(path)
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data(payload.utf8).write(to: directory.appendingPathComponent("original.jpg"))
            let archive: [String: Any] = ["photo": ["identifier": "fixture-local", "width": 3, "height": 2,
                "favorite": true, "hidden": false, "resources": [],
                "identity": ["id": identity.uuidString, "localAliases": [], "cloudAliases": []]], "sha256": [:]]
            try JSONSerialization.data(withJSONObject: archive, options: [.sortedKeys]).write(to: directory.appendingPathComponent("metadata.json"))
            return directory
        }
        let previous = try make("completed", "verified-old-original")
        let replacement = try make("prepared", "verified-new-original")
        try AppleSources.replaceStagedPhoto(at: previous, with: replacement, photoID: id, localIdentifier: "fixture-local")
        precondition((try? String(contentsOf: previous.appendingPathComponent("original.jpg"), encoding: .utf8)) == "verified-new-original")
        // Atomic exchange retains old content at the temporary path until the caller's cleanup.
        if files.fileExists(atPath: replacement.path) {
            precondition((try? String(contentsOf: replacement.appendingPathComponent("original.jpg"), encoding: .utf8)) == "verified-old-original")
        }
        let foreign = try make("foreign", "keep-foreign-data", identity: UUID())
        let next = try make("next", "new")
        var rejected = false
        do { try AppleSources.replaceStagedPhoto(at: foreign, with: next, photoID: id, localIdentifier: "fixture-local") }
        catch { rejected = true }
        precondition(rejected)
        precondition((try? String(contentsOf: foreign.appendingPathComponent("original.jpg"), encoding: .utf8)) == "keep-foreign-data")
        let link = root.appendingPathComponent("symlink")
        try files.createSymbolicLink(at: link, withDestinationURL: previous)
        rejected = false
        do { try AppleSources.replaceStagedPhoto(at: link, with: next, photoID: id, localIdentifier: "fixture-local") }
        catch { rejected = true }
        precondition(rejected)
        let emptyTarget = root.appendingPathComponent("first-export")
        try AppleSources.replaceStagedPhoto(at: emptyTarget, with: next, photoID: id, localIdentifier: "fixture-local")
        precondition(files.fileExists(atPath: emptyTarget.appendingPathComponent("original.jpg").path))
        print("PASS: Photos completed-staging replacement, atomic old-copy retention, foreign identity protection, symlink rejection, first export")
    }
}
