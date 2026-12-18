import CryptoKit
import Foundation

// Keep the private key out of the source tree, application bundle and CI.
let directory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/codex-pulse-release", isDirectory: true)
let keyURL = directory.appendingPathComponent("ed25519")
let arguments = CommandLine.arguments.dropFirst()

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

do {
    if arguments.elementsEqual(["generate"]) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let key = Curve25519.Signing.PrivateKey()
        umask(0o077)
        try key.rawRepresentation.write(to: keyURL, options: .withoutOverwriting)
        print(key.publicKey.rawRepresentation.base64EncodedString())
    } else if arguments.count == 1, let path = arguments.first, path.hasSuffix(".zip") {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: keyURL))
        let plist = try Data(contentsOf: URL(fileURLWithPath: "src/launcher/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        guard info?["PulseUpdatePublicKey"] as? String == key.publicKey.rawRepresentation.base64EncodedString() else {
            fail("The signing key does not match this checkout.")
        }
        let archive = URL(fileURLWithPath: path)
        let digest = SHA256.hash(data: try Data(contentsOf: archive, options: .mappedIfSafe))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let checksum = try Data(contentsOf: archive.appendingPathExtension("sha256"))
        guard checksum == Data("\(hex)  \(archive.lastPathComponent)\n".utf8) else {
            fail("Checksum or filename mismatch.")
        }
        let signature = try key.signature(for: checksum)
        try signature.base64EncodedData().write(to: archive.appendingPathExtension("sig"), options: .atomic)
        print("Signed \(archive.lastPathComponent).sha256")
    } else {
        fail("Usage: swift scripts/sign-update.swift generate | dist/Codex-Pulse-vX.Y.Z-arm64.zip")
    }
} catch {
    fail(error.localizedDescription)
}
