import CryptoKit
import Foundation

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct PulseRelease: Equatable {
    static let repository = "https://github.com/ygzhu/CodexPulse"
    let version: String
    let components: [Int]
    var tag: String { "v" + version }
    var page: URL { URL(string: "\(Self.repository)/releases/tag/\(tag)")! }
    var filename: String { "Codex-Pulse-\(tag)-arm64.zip" }

    init(version: String) throws {
        let numbers = version.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init).joined(separator: ".") == version else {
            throw UpdateError("版本格式无效，仅支持正式版。")
        }
        self.version = version
        components = numbers
    }

    func isNewer(than installed: String) throws -> Bool {
        try PulseRelease(version: installed).components.lexicographicallyPrecedes(components)
    }

    static func latest(using session: URLSession) async throws -> PulseRelease {
        // The public redirect also works when the unauthenticated API quota is exhausted.
        let url = URL(string: "\(repository)/releases/latest")!
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let destination = response.url else {
            throw UpdateError("无法读取 GitHub 正式版，请稍后重试。")
        }
        let release = try PulseRelease(version: String(destination.lastPathComponent.dropFirst()))
        guard destination == release.page else { throw UpdateError("GitHub 返回的版本地址无效。") }
        return release
    }

    func notes(using session: URLSession) async throws -> String {
        struct Notes: Decodable { let body: String }
        let url = URL(string: "https://api.github.com/repos/ygzhu/CodexPulse/releases/tags/\(tag)")!
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 12))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError("暂时无法获取更新说明，请查看发布页。")
        }
        return try JSONDecoder().decode(Notes.self, from: data).body
    }

    func downloadAndInstall(using session: URLSession, publicKey: Data, over installed: URL,
                            progress: @escaping @Sendable (Double) -> Void) async throws {
        let url = URL(string: "\(Self.repository)/releases/download/\(tag)/\(filename)")!
        func sidecar(_ suffix: String) async throws -> Data {
            let (bytes, response) = try await session.bytes(from: url.appendingPathExtension(suffix))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw UpdateError("未能下载 .\(suffix) 校验文件，已停止更新。")
            }
            var data = Data()
            let sidecarLimit = 1024
            for try await byte in bytes {
                guard data.count < sidecarLimit else { throw UpdateError("校验文件过大。") }
                data.append(byte)
            }
            return data
        }
        let checksum = try await sidecar("sha256")
        let signature = try await sidecar("sig")
        let update = try SignedUpdate(release: self, checksum: checksum, signature: signature, publicKey: publicKey)
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let task = session.downloadTask(with: url) { archive, response, error in
                do {
                    if let error { throw error }
                    guard let archive, (response as? HTTPURLResponse)?.statusCode == 200 else {
                        throw UpdateError("安装包下载失败，请稍后重试。")
                    }
                    // URLSession owns the temporary file until this callback returns.
                    progress(1)
                    try update.install(archive: archive, over: installed)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            observation = task.progress.observe(\.fractionCompleted) { status, _ in
                progress(status.fractionCompleted)
            }
            task.resume()
        }
    }
}

struct SignedUpdate: Sendable {
    private let release: PulseRelease
    private let checksum: Data

    init(release: PulseRelease, checksum: Data, signature: Data, publicKey: Data) throws {
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        guard let raw = Data(base64Encoded: signature), key.isValidSignature(raw, for: checksum) else {
            throw UpdateError("发布签名无效，已拒绝安装。")
        }
        self.release = release
        self.checksum = checksum
    }

    private func checkArchive(_ file: URL) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        let chunkSize = 1024 * 1024
        while let chunk = try input.read(upToCount: chunkSize) {
            hash.update(data: chunk)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard checksum == Data("\(digest)  \(release.filename)\n".utf8) else {
            throw UpdateError("安装包的版本或 SHA-256 不匹配，已拒绝安装。")
        }
    }

    func install(archive: URL, over installed: URL) throws {
        let manager = FileManager.default
        let directory = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: installed, create: true)
        defer { try? manager.removeItem(at: directory) }
        let file = directory.appendingPathComponent(release.filename)
        try manager.copyItem(at: archive, to: file)
        try checkArchive(file)
        try run("/usr/bin/ditto", ["-x", "-k", file.path, directory.path])
        let candidate = directory.appendingPathComponent("Codex Pulse.app")
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", candidate.path])
        let current = try version(of: installed)
        guard try version(of: candidate) == release.version, try release.isNewer(than: current) else {
            throw UpdateError("安装包版本不符或已安装更新版本。")
        }
        // On the same volume a failed swap leaves the original app untouched.
        guard renamex_np(candidate.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError("无法替换 Codex Pulse，请检查应用目录的写入权限。")
        }
    }

    private func version(of app: URL) throws -> String {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard info?["CFBundleIdentifier"] as? String == "io.github.ygzhu.codex-pulse",
              let version = info?["CFBundleShortVersionString"] as? String else {
            throw UpdateError("应用标识不匹配，已拒绝安装。")
        }
        return version
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError("解压或应用签名验证失败，已停止更新。")
        }
    }
}
