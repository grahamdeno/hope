import Foundation
import CoreML
import CryptoKit
import Security
import HopeCore

enum PrivateModelInstall {
    /// His private repository. The model's files are release assets there; it is never public.
    static let defaultRepo = "grahamdeno/hope-models"
    static let readyMarker = ".ready"

    enum Status: Equatable {
        case working(String, Double)
        case failed(String)
        case installed
    }
}

/// The GitHub token for his private model release. Kept only in this phone's Keychain (this device
/// only, not synced, readable after first unlock); never written to a file, a log or UserDefaults.
enum PrivateModelToken {
    private static let service = "com.grahamdeno.hope.private-model"
    private static let account = "github-token"

    static var isSaved: Bool { read() != nil }

    static func save(_ token: String) -> Bool {
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let data = clean.data(using: .utf8) else { return false }
        remove()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: data,
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func remove() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Downloads a private model from the latest release of his private GitHub repository, checks every
/// file against the release manifest, compiles the Core ML packages on the phone and leaves a folder
/// the Stable Diffusion pipeline can load. Nothing is uploaded; the token only authorizes the download.
struct PrivateModelInstaller {
    enum InstallError: LocalizedError {
        case noToken, badRepo, refused, notFound, noManifest, badManifest(String), checksum(String), http(Int)
        var errorDescription: String? {
            switch self {
            case .noToken: "Add your GitHub token in Settings first."
            case .badRepo: "The repository should look like owner/name."
            case .refused: "GitHub refused the token. Check that it can read this repository's contents and hasn't expired."
            case .notFound: "No release found. Check the repository name and that the token has access to it."
            case .noManifest: "The release has no manifest.json."
            case .badManifest(let why): "The release manifest can't be used: \(why)."
            case .checksum(let name): "\(name) didn't match its checksum. Try again."
            case .http(let code): "GitHub answered \(code). Try again."
            }
        }
    }

    struct Asset: Decodable { let id: Int; let name: String; let size: Int64 }
    private struct Release: Decodable { let tag_name: String; let assets: [Asset] }

    let repo: String
    let token: String

    private func apiRequest(_ path: String, accept: String = "application/vnd.github+json") -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)\(path)")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.timeoutInterval = 60
        return request
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200..<400: return
        case 401, 403: throw InstallError.refused
        case 404: throw InstallError.notFound
        default: throw InstallError.http(http.statusCode)
        }
    }

    func latestAssets() async throws -> (tag: String, assets: [Asset]) {
        guard PrivateModelManifest.isValidRepo(repo) else { throw InstallError.badRepo }
        let (data, response) = try await URLSession.shared.data(for: apiRequest("/releases/latest"))
        try Self.check(response)
        let release = try JSONDecoder().decode(Release.self, from: data)
        return (release.tag_name, release.assets)
    }

    /// A release by its fixed tag (shape packs, chat models), never "latest".
    func assets(tag: String) async throws -> [Asset] {
        guard PrivateModelManifest.isValidRepo(repo) else { throw InstallError.badRepo }
        let (data, response) = try await URLSession.shared.data(for: apiRequest("/releases/tags/\(tag)"))
        try Self.check(response)
        return try JSONDecoder().decode(Release.self, from: data).assets
    }

    /// Reads a small JSON asset (a manifest) from a release.
    func json<T: Decodable>(_ type: T.Type, asset name: String, in assets: [Asset]) async throws -> T {
        guard let asset = assets.first(where: { $0.name == name }) else { throw InstallError.noManifest }
        let (data, response) = try await URLSession.shared.data(from: try await signedURL(for: asset))
        try Self.check(response)
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// GitHub answers an asset request with a redirect to short-lived signed storage. The token must
    /// not follow it there, so the redirect is read here and the file is fetched from it without it.
    private func signedURL(for asset: Asset) async throws -> URL {
        let (_, response) = try await URLSession.shared.data(for: apiRequest("/releases/assets/\(asset.id)", accept: "application/octet-stream"),
                                                            delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw InstallError.http(0) }
        if (300..<400).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location"), let url = URL(string: location) {
            return url
        }
        try Self.check(response)
        throw InstallError.http(http.statusCode)
    }

    func manifest(from assets: [Asset]) async throws -> PrivateModelManifest {
        guard let asset = assets.first(where: { $0.name == "manifest.json" }) else { throw InstallError.noManifest }
        let (data, response) = try await URLSession.shared.data(from: try await signedURL(for: asset))
        try Self.check(response)
        let manifest = try JSONDecoder().decode(PrivateModelManifest.self, from: data)
        if let problem = manifest.problems.first { throw InstallError.badManifest(problem) }
        return manifest
    }

    /// Free space on the phone for downloads, in bytes (important-usage capacity, as the system counts it).
    static var freeSpace: Int64 {
        let values = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? Int64.max
    }

    /// Downloads one file to `target` (skipped when it's already there and matches).
    func fetch(_ file: PrivateModelManifest.File, assets: [Asset], to target: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        if (try? Self.sha256(of: target)) == file.sha256 { progress(file.size); return }
        guard let asset = assets.first(where: { $0.name == file.asset }) else { throw InstallError.badManifest("missing asset \(file.asset)") }
        let url = try await signedURL(for: asset)
        let reporter = DownloadProgress(progress)
        let (temporary, response) = try await URLSession.shared.download(from: url, delegate: reporter)
        try Self.check(response)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temporary, to: target)
        guard try Self.sha256(of: target) == file.sha256 else {
            try? FileManager.default.removeItem(at: target)
            throw InstallError.checksum(file.asset)
        }
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        // Each chunk is freed before the next is read. Without the pool the chunks of a multi-GB file
        // piled up in memory until the system closed the app (build 14's model-download crash).
        while true {
            let chunk: Data? = try autoreleasepool { try handle.read(upToCount: 8 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Compiles `Name.mlpackage` into `Name.mlmodelc` inside `folder`, then removes the package.
    static func compile(package name: String, in staging: URL, to folder: URL) async throws {
        let source = staging.appending(path: name, directoryHint: .isDirectory)
        let compiled = try await MLModel.compileModel(at: source)
        let target = folder.appending(path: name.replacingOccurrences(of: ".mlpackage", with: ".mlmodelc"), directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: compiled, to: target)
        try? FileManager.default.removeItem(at: source)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: @Sendable (Int64) -> Void
    init(_ report: @escaping @Sendable (Int64) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        report(totalBytesWritten)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
