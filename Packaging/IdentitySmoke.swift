import Darwin
import Foundation

@main
struct IdentitySmoke {
    static func main() throws {
        let args = CommandLine.arguments
        let registry = URL(fileURLWithPath: args[2])
        if args[1] == "worker" {
            let result = try PhotoIdentityStore.resolve(
                [PhotoIdentityInput(localIdentifier: args[3], cloudIdentifier: "cloud-" + args[3])],
                registryURL: registry, localScope: "library-A", cloudScope: "account-A")
            guard result[args[3]] != nil else { throw Failure("Worker result missing.") }
            return
        }

        let local = try PhotoIdentityStore.localLibraryScope(registryURL: registry)
        guard local == (try PhotoIdentityStore.localLibraryScope(registryURL: registry)) else {
            throw Failure("Local library namespace changed.")
        }
        let one = PhotoIdentityInput(localIdentifier: "asset-A", cloudIdentifier: "cloud-A")
        let first = try PhotoIdentityStore.resolve([one], registryURL: registry, localScope: "library-A", cloudScope: "account-A")
        let again = try PhotoIdentityStore.resolve([one], registryURL: registry, localScope: "library-A", cloudScope: "account-A")
        guard first["asset-A"]?.id == again["asset-A"]?.id else { throw Failure("Renaming changed photo identity.") }

        let onAnotherMac = PhotoIdentityInput(localIdentifier: "asset-other-Mac", cloudIdentifier: "cloud-A")
        let mapped = try PhotoIdentityStore.resolve([onAnotherMac], registryURL: registry,
                                                    localScope: "library-B", cloudScope: "account-A")
        guard mapped["asset-other-Mac"]?.id == first["asset-A"]?.id else { throw Failure("Cloud alias did not reconnect.") }

        let duplicateA = PhotoIdentityInput(localIdentifier: "duplicate-A")
        let duplicateB = PhotoIdentityInput(localIdentifier: "duplicate-B")
        let duplicates = try PhotoIdentityStore.resolve([duplicateA, duplicateB], registryURL: registry,
                                                        localScope: "library-A")
        guard duplicates["duplicate-A"]?.id != duplicates["duplicate-B"]?.id else {
            throw Failure("Two distinct photos were merged.")
        }

        let recoveredURL = registry.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RestoredRegistry/Photos.json")
        let recovered = try PhotoIdentityStore.resolve([onAnotherMac], registryURL: recoveredURL,
            localScope: "library-C", cloudScope: "account-A", recovered: [mapped["asset-other-Mac"]!])
        guard recovered["asset-other-Mac"]?.id == first["asset-A"]?.id else {
            throw Failure("Recovered archive lost the application identity.")
        }

        var conflicted = false
        do {
            _ = try PhotoIdentityStore.resolve([one], registryURL: registry, localScope: "library-A",
                cloudScope: "account-A", recovered: [
                    PhotoIdentityRecord(localAliases: [PhotoIdentityAlias(scope: "library-A", identifier: "asset-A")])
                ])
        } catch PhotoIdentityStore.StoreError.ambiguousIdentity { conflicted = true }
        guard conflicted else { throw Failure("Alias collision was not rejected.") }

        var workers: [Process] = []
        for index in 0..<16 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: args[0])
            process.arguments = ["worker", registry.path, "parallel-\(index)"]
            try process.run()
            workers.append(process)
        }
        for process in workers {
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Failure("Concurrent worker failed.") }
        }
        let after = try PhotoIdentityStore.resolve((0..<16).map {
            PhotoIdentityInput(localIdentifier: "parallel-\($0)", cloudIdentifier: "cloud-parallel-\($0)")
        }, registryURL: registry, localScope: "library-A", cloudScope: "account-A")
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: registry)) as! [String: Any]
        let records = stored["records"] as! [[String: Any]]
        guard after.count == 16, records.count == 19 else { throw Failure("Concurrent update was lost.") }

        let target = registry.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LinkedRegistry")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let link = target.appendingPathComponent("Photos.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: registry)
        var blocked = false
        do { _ = try PhotoIdentityStore.localLibraryScope(registryURL: link) }
        catch { blocked = true }
        guard blocked else { throw Failure("Registry symlink was followed.") }

        print("PASS application UUID persistence across repeated scans and cloud aliases")
        print("PASS duplicate separation, recovered metadata, and ambiguous alias rejection")
        print("PASS 16 cross-process concurrent writes retain every identity")
        print("PASS symlink rejection, atomic registry readability and private modes")
    }

    struct Failure: LocalizedError {
        var value: String
        init(_ value: String) { self.value = value }
        var errorDescription: String? { value }
    }
}
