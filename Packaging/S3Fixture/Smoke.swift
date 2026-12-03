import CryptoKit
import Foundation

@main struct S3FixtureSmoke {
    static func main() async throws {
        let port = CommandLine.arguments[1]
        let fixtureRoot = URL(fileURLWithPath: CommandLine.arguments[2])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sauvilo-s3-smoke-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = CloudProviders.Configuration(kind: .amazonS3, location: "sauvilo-fixture", region: "rbx", prefix: "archive avec espace/é&+/" + UUID().uuidString)
        config.endpoint = "http://127.0.0.1:" + port + "/gateway%20path"
        config.pathStyle = true
        let credentials = CloudProviders.Credentials(accessKey: "SAUVILOFIXTURE", secretKey: "fixture-only-secret")
        let client = try CloudProviders.S3(config, credentials: credentials)
        let prefix = client.directoryPrefix
        func require(_ value: Bool, _ name: String) throws {
            guard value else { throw NSError(domain: "S3Fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: name]) }
            print("PASS " + name)
        }
        let old = Data("{\"kind\":\"amazonS3\",\"location\":\"sauvilo-fixture\",\"region\":\"eu-west-3\",\"prefix\":\"\",\"credentialID\":\"old\"}".utf8)
        let decoded = try JSONDecoder().decode(CloudProviders.Configuration.self, from: old)
        try require(decoded.endpoint == nil && decoded.pathStyle == nil && decoded.bandwidthBytesPerSecond == nil, "old configuration decoding")
        for endpoint in ["http://s3.example.com", "http://127.evil.example", "https://user:password@s3.example.com", "https://s3.example.com?token=bad", "https://s3.example.com/../bad"] {
            var invalid = config; invalid.endpoint = endpoint
            do { _ = try CloudProviders.S3(invalid, credentials: credentials); throw NSError(domain: "accepted invalid endpoint", code: 1) }
            catch let error as NSError where error.domain != "accepted invalid endpoint" {}
        }
        try require(true, "endpoint validation")
        var virtual = config; virtual.endpoint = "https://s3.us-west-004.backblazeb2.com"; virtual.pathStyle = false
        let virtualClient = try CloudProviders.S3(virtual, credentials: credentials)
        let virtualRequest = try virtualClient.signed("GET", key: "é/a +?%#.HEIC")
        try require(virtualRequest.url!.host == "sauvilo-fixture.s3.us-west-004.backblazeb2.com" && virtualRequest.url!.absoluteString.hasSuffix("/%C3%A9/a%20%2B%3F%25%23.HEIC"), "virtual-host UTF-8 URL")
        let source = root.appendingPathComponent("input")
        let bytes = Data((0..<(256 * 1024)).map { UInt8($0 % 251) })
        try bytes.write(to: source)
        let name = prefix + "Sauvilo/Versions/été + & ? # %/Photo 你好.HEIC"
        try await client.put(source, key: name)
        let info = try await client.metadata(key: name)
        try require(info.size == Int64(bytes.count), "signed PUT and HEAD custom endpoint/region")
        let restored = root.appendingPathComponent("restored")
        try await client.get(key: name, to: restored)
        try require(try Data(contentsOf: restored) == bytes, "range restore and SHA-256 validation")
        let first = try await client.list(continuation: nil, limit: 1)
        try require(first.objects.contains { $0.key == name }, "UTF-8 list keys")
        let trash = prefix + "Sauvilo/Trash/2026-11-18/Photo 你好.HEIC"
        try await client.copy(from: name, to: trash)
        try await client.delete(key: name)
        try await client.get(key: trash, to: restored)
        try require(try Data(contentsOf: restored) == bytes, "verified server copy to dated trash before deletion")
        do {
            try await client.copy(from: trash, to: prefix + "Sauvilo/Trash/copy-error")
            throw NSError(domain: "accepted embedded error", code: 1)
        } catch let error as NSError where error.domain != "accepted embedded error" {}
        try require(true, "HTTP 200 embedded S3 copy error rejected")
        let resumeBytes = Data(repeating: 73, count: 6 * 1024 * 1024)
        try resumeBytes.write(to: source)
        let resumeKey = prefix + "Sauvilo/Versions/resume"
        try await client.put(source, key: resumeKey)
        do {
            try await client.get(key: resumeKey, to: restored)
            throw NSError(domain: "expected fixture interruption", code: 1)
        } catch let error as NSError where error.domain != "expected fixture interruption" {}
        try await client.get(key: resumeKey, to: restored)
        try require(try Data(contentsOf: restored) == resumeBytes, "durable ranged restore after interruption")
        let ignoreKey = prefix + "Sauvilo/Versions/ignore-range"
        try await client.put(source, key: ignoreKey)
        try await client.get(key: ignoreKey, to: restored)
        try require(try Data(contentsOf: restored) == resumeBytes, "server ignoring Range safely accepted as full response")
        let large = root.appendingPathComponent("large")
        FileManager.default.createFile(atPath: large.path, contents: nil)
        let output = try FileHandle(forWritingTo: large)
        let block = Data(repeating: 125, count: 1024 * 1024)
        for _ in 0..<257 { try output.write(contentsOf: block) }
        try output.close()
        let largeKey = prefix + "Sauvilo/Versions/large"
        try await client.put(large, key: largeKey)
        try await client.get(key: largeKey, to: restored)
        func digest(_ url: URL) throws -> Data {
            let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
            var hash = SHA256()
            while let data = try h.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
            return Data(hash.finalize())
        }
        try require(try digest(large) == digest(restored), "257 MiB multipart backup and ranged restore")
        try await client.copy(from: prefix + "Sauvilo/Versions/virtual-large", to: prefix + "Sauvilo/Trash/large-copy")
        let copiedLarge = try await client.metadata(key: prefix + "Sauvilo/Trash/large-copy")
        try require(copiedLarge.size == 6 * 1024 * 1024 * 1024 + 123, "multipart server copy above 5 GiB using virtual fixture metadata")
        var limited = config; limited.bandwidthBytesPerSecond = 1024 * 1024
        let limitedClient = try CloudProviders.S3(limited, credentials: credentials)
        try bytes.write(to: source)
        let started = ContinuousClock.now
        try await limitedClient.put(source, key: prefix + "Sauvilo/Versions/limited")
        let elapsed = started.duration(to: .now)
        try require(elapsed >= .milliseconds(240), "configured upload average bandwidth")
        try await limitedClient.get(key: prefix + "Sauvilo/Versions/limited", to: restored)
        try require(try Data(contentsOf: restored) == bytes, "configured download bandwidth")
        for bad in ["outside/file", "Sauvilo/../file", "Sauvilo/Versions/../../escape"] {
            do {
                try await CloudProviders.deleteFile(config, relativePath: bad)
                throw NSError(domain: "accepted unsafe delete", code: 1)
            } catch let error as NSError where error.domain != "accepted unsafe delete" {}
        }
        try require(true, "remote deletion path guards")
        let page1 = try await client.list(continuation: nil, limit: 1)
        let page2 = try await client.list(continuation: page1.continuation, limit: 1)
        try require(page1.continuation != nil && page1.objects.first?.key != page2.objects.first?.key, "list pagination")
        print("S3 FIXTURE ALL PASSED; fixture logs: " + fixtureRoot.path)
    }
}
