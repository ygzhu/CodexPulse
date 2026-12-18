import CryptoKit
import Foundation

@main
struct SoftwareUpdateTests {
    static func expectRejection(_ operation: () throws -> Void) throws {
        do {
            try operation()
            fatalError("Accepted an invalid update")
        } catch is UpdateError {}
    }

    static func main() throws {
        let minor = try PulseRelease(version: "0.10.0")
        let newer = try minor.isNewer(than: "0.9.10")
        let equal = try minor.isNewer(than: "0.10.0")
        let older = try minor.isNewer(than: "1.0.0")
        precondition(newer && !equal && !older)
        for value in ["0.9.0-beta", "0.8", "1.2.3/..", "1..2.3", "01.2.3", "-1.2.3"] {
            try expectRejection { _ = try PulseRelease(version: value) }
        }

        let changelog = """
        ## [0.10.1](https://github.com/ygzhu/CodexPulse/releases/tag/v0.10.1)
        - Newer release
        ## [0.10.0](\(minor.page)) · 2026-12-18

        - First change
        - Second change
        ## [0.9.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.9.0)
        - Older release
        """
        precondition(minor.changelogNotes(changelog) == "- First change\n- Second change")
        precondition(minor.changelogNotes("## [0.10.0](https://example.invalid)\n- Wrong tag") == nil)
        precondition(minor.changelogNotes("## [0.10.0](\(minor.page))") == nil)

        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let source = URL(fileURLWithPath: ".build/Codex Pulse.app")
        let bundle = try requireBundle(source)
        let release = try PulseRelease(version: bundle)
        let archive = directory.appendingPathComponent(release.filename)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--norsrc", "--keepParent", source.path, archive.path]
        try ditto.run()
        ditto.waitUntilExit()
        precondition(ditto.terminationStatus == 0)

        let key = Curve25519.Signing.PrivateKey()
        let digest = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        let checksum = Data("\(digest)  \(release.filename)\n".utf8)
        let signature = try key.signature(for: checksum).base64EncodedData()
        func verify(_ version: PulseRelease, using publicKey: Curve25519.Signing.PublicKey) throws -> SignedUpdate {
            try SignedUpdate(release: version, checksum: checksum,
                               signature: signature, publicKey: publicKey.rawRepresentation)
        }
        try expectRejection { _ = try verify(release, using: Curve25519.Signing.PrivateKey().publicKey) }
        let relabeled = try PulseRelease(version: "999.0.0")
        let otherVersion = try verify(relabeled, using: key.publicKey)
        let verified = try verify(release, using: key.publicKey)
        let tampered = directory.appendingPathComponent("tampered.zip")
        try Data("tampered".utf8).write(to: tampered)

        let installed = directory.appendingPathComponent("Codex Pulse.app")
        let contents = installed.appendingPathComponent("Contents")
        try manager.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = contents.appendingPathComponent("Info.plist")
        func writeVersion(_ version: String) throws {
            let values = ["CFBundleIdentifier": "io.github.ygzhu.codex-pulse", "CFBundleShortVersionString": version]
            try PropertyListEncoder().encode(values).write(to: plist)
        }
        try writeVersion("0.0.0")
        try expectRejection { try otherVersion.install(archive: archive, over: installed) }
        try expectRejection { try verified.install(archive: tampered, over: installed) }
        try writeVersion(relabeled.version)
        try expectRejection { try verified.install(archive: archive, over: installed) }
        let original = try requireBundle(installed)
        precondition(original == relabeled.version)
        try writeVersion("0.0.0")
        try verified.install(archive: archive, over: installed)
        let result = try requireBundle(installed)
        precondition(result == release.version)
        print("Update version, signature, checksum and installation tests passed")
    }

    static func requireBundle(_ app: URL) throws -> String {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard let version = info?["CFBundleShortVersionString"] as? String else {
            throw UpdateError("Missing test bundle version")
        }
        return version
    }
}
