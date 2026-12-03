# Local S3 verification

Run from the Sauvilo project:

```sh
python3 Packaging/S3Fixture/run.py
```

The test compiles the production cloud client into an isolated temporary executable,
opens an HTTP service on loopback, and uses synthetic credentials. It never reads
Sauvilo settings, user libraries, Keychain credentials, or real cloud accounts.

The fixture independently validates AWS Signature Version 4 and payload hashes.
It exercises a custom endpoint path and port, region `rbx`, UTF-8 object keys,
virtual-host URL construction, listing/pagination, upload/download checksums,
range downloads, interrupted range recovery, servers ignoring Range, conditional
server-side copies, embedded HTTP-200 errors, and protected delete paths.

A real 257 MiB file is backed up with multipart upload, restored in ranges, and
compared using SHA-256. The >5 GiB multipart-copy branch is exercised with virtual
object metadata and server range validation; it does not allocate a 6 GiB payload.
This verifies the local protocol fixture, not credentials or compatibility with a
particular remote provider. Provider access is checked separately through Sauvilo.

Generated binaries, object payloads, and credentials are temporary and removed.
