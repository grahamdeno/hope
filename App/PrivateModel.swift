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
        case noToken, badRepo, refused, notFound, noManifest, badManifest(String), checksum(String), http(Int), stalled(String)
        var errorDescription: String? {
            switch self {
            case .noToken: "Add your GitHub token in her Info page > Her mind first."
            case .badRepo: "The repository should look like owner/name."
            case .refused: "GitHub refused the token. Check that it can read this repository's contents and hasn't expired."
            case .notFound: "No release found. Check the repository name and that the token has access to it."
            case .noManifest: "The release has no manifest.json."
            case .badManifest(let why): "The release manifest can't be used: \(why)."
            case .checksum(let name): "\(name) didn't match its checksum. Try again."
            case .http(let code): "GitHub answered \(code). Try again."
            case .stalled(let why): "The download didn't finish (\(why)). Tap Try again; it picks up where it stopped."
            }
        }
    }

    struct Asset: Decodable { let id: Int; let name: String; let size: Int64 }
    private struct Release: Decodable { let tag_name: String; let name: String?; let body: String?; let assets: [Asset] }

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

    /// `hasHer`: the release's tag, name or notes carry her trigger word (`PrivateModelLikeness`).
    /// Only a complete photo model release counts (`PrivateModelRelease.isPhotoModel`). When the
    /// release marked "latest" is something else (a training set, a chat model), the answer is the
    /// release already on the phone (`installedTag`), or `PrivateModelRelease.fallbackTag`, so the
    /// check reports "up to date" instead of an update that can't be installed.
    func latestAssets(installedTag: String? = nil) async throws -> (tag: String, assets: [Asset], hasHer: Bool) {
        guard PrivateModelManifest.isValidRepo(repo) else { throw InstallError.badRepo }
        let latest = try await self.release(path: "/releases/latest")
        if PrivateModelRelease.isPhotoModel(tag: latest.tag_name, assetNames: latest.assets.map(\.name)) {
            return Self.answer(latest)
        }
        for candidate in [installedTag, PrivateModelRelease.fallbackTag].compactMap({ $0 }) {
            guard let found = try? await release(path: "/releases/tags/\(candidate)"),
                  PrivateModelRelease.isPhotoModel(tag: found.tag_name, assetNames: found.assets.map(\.name)) else { continue }
            return Self.answer(found)
        }
        throw InstallError.noManifest
    }

    private func release(path: String) async throws -> Release {
        let (data, response) = try await URLSession.shared.data(for: apiRequest(path))
        try Self.check(response)
        return try JSONDecoder().decode(Release.self, from: data)
    }

    private static func answer(_ release: Release) -> (tag: String, assets: [Asset], hasHer: Bool) {
        (release.tag_name, release.assets,
         PrivateModelLikeness.hasHer(tag: release.tag_name, name: release.name, notes: release.body))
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
    ///
    /// The bytes go into `target.partial`, which is kept: after a stall (no bytes for
    /// `ResumableDownload.stallAfter`), a dropped connection, the app being stopped in the background
    /// or a relaunch, the next try asks for the rest with a Range request (a fresh signed link each
    /// time). Progress counts the bytes actually written. Build 16 used the async `download(from:delegate:)`,
    /// whose per-task delegate never got byte progress (it sat at 0% for a whole 1.6 GB part), and
    /// started every part over after any interruption.
    func fetch(_ file: PrivateModelManifest.File, assets: [Asset], to target: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        if FileManager.default.fileExists(atPath: target.path), (try? Self.sha256(of: target)) == file.sha256 { progress(file.size); return }
        guard let asset = assets.first(where: { $0.name == file.asset }) else { throw InstallError.badManifest("missing asset \(file.asset)") }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = target.appendingPathExtension("partial")
        var lastError: Error = InstallError.http(0)
        for _ in 0..<ResumableDownload.attempts {
            try Task.checkCancellation()
            do {
                let url = try await signedURL(for: asset)
                try await RangedFetch.run(url: url, into: partial, size: file.size, progress: progress)
                lastError = InstallError.http(0)
                break
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as InstallError {
                if case .http(let code) = error, code == 403 || code >= 500 || code == 0 { lastError = error } else { throw error }
            } catch {
                lastError = error
            }
            try await Task.sleep(for: .seconds(3))
        }
        let have = (try? FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? Int64) ?? 0
        guard have == file.size else {
            if let error = lastError as? RangedFetch.Stalled { throw error }
            throw InstallError.stalled(lastError.localizedDescription)
        }
        guard try Self.sha256(of: partial) == file.sha256 else {
            try? FileManager.default.removeItem(at: partial)
            throw InstallError.checksum(file.asset)
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partial, to: target)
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

/// One Range request streamed into the partial file, with a stall watchdog. Its own session (with
/// this object as the session delegate), so the byte callbacks really arrive.
final class RangedFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Stalled: LocalizedError {
        var errorDescription: String? { "The download stopped getting data. Check the connection and tap Try again; it picks up where it stopped." }
    }

    private let partial: URL
    private let size: Int64
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var handle: FileHandle?
    private var have: Int64
    private var lastByteAt = Date()
    private var lastReportAt = Date.distantPast
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?

    private let stallAfter: TimeInterval

    private init(partial: URL, size: Int64, have: Int64, stallAfter: TimeInterval, progress: @escaping @Sendable (Int64) -> Void) {
        self.stallAfter = stallAfter
        self.partial = partial
        self.size = size
        self.have = have
        self.progress = progress
    }

    #if DEBUG
    /// The Simulator test's stand-in server (see UITestHarness.RangedFetchHarness).
    nonisolated(unsafe) static var testProtocols: [AnyClass] = []
    #endif

    static func run(url: URL, into partial: URL, size: Int64, stallAfter: TimeInterval = ResumableDownload.stallAfter,
                    progress: @escaping @Sendable (Int64) -> Void) async throws {
        if !FileManager.default.fileExists(atPath: partial.path) {
            FileManager.default.createFile(atPath: partial.path, contents: nil)
        }
        // Writable while the phone is locked (model weights, not his data), and never backed up.
        Storage.protectModel(partial)
        var have = (try? FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? Int64) ?? 0
        if ResumableDownload.usable(have: have, size: size) != have {
            try? FileHandle(forWritingTo: partial).truncate(atOffset: 0)
            have = 0
        }
        progress(have)
        if have == size { return }
        var request = URLRequest(url: url)
        if let range = ResumableDownload.rangeHeader(have: have, size: size) { request.setValue(range, forHTTPHeaderField: "Range") }
        let fetch = RangedFetch(partial: partial, size: size, have: have, stallAfter: stallAfter, progress: progress)
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.waitsForConnectivity = false
        #if DEBUG
        if !testProtocols.isEmpty { config.protocolClasses = testProtocols + (config.protocolClasses ?? []) }
        #endif
        let session = URLSession(configuration: config, delegate: fetch, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        let watchdog = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(min(5, max(0.5, stallAfter / 3))))
                if fetch.stalled() { fetch.fail(Stalled()); task.cancel(); return }
            }
        }
        defer { watchdog.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                fetch.lock.withLock { fetch.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func stalled() -> Bool { lock.withLock { Date().timeIntervalSince(lastByteAt) > stallAfter } }
    private func fail(_ error: Error) { lock.withLock { if failure == nil { failure = error } } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return lock.withLock {
            lastByteAt = Date()
            switch ResumableDownload.reply(status: status, have: have, size: size) {
            case .append:
                handle = try? FileHandle(forWritingTo: partial)
                _ = try? handle?.seekToEnd()
            case .restart:
                handle = try? FileHandle(forWritingTo: partial)
                try? handle?.truncate(atOffset: 0)
                have = 0
            case .complete:
                return .cancel
            case .failed(let code):
                failure = status == 401 || status == 403 ? PrivateModelInstaller.InstallError.http(403) : PrivateModelInstaller.InstallError.http(code)
                return .cancel
            }
            return handle == nil ? .cancel : .allow
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let written: Int64? = lock.withLock {
            guard let handle else { return nil }
            do { try handle.write(contentsOf: data) } catch { failure = error; dataTask.cancel(); return nil }
            have += Int64(data.count)
            let now = Date()
            lastByteAt = now
            // A few updates a second is plenty (each chunk is only tens of KB).
            guard now.timeIntervalSince(lastReportAt) > 0.25 || have == size else { return nil }
            lastReportAt = now
            return have
        }
        if let written { progress(written) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, result): (CheckedContinuation<Void, Error>?, Error?) = lock.withLock {
            try? handle?.synchronize()
            try? handle?.close()
            handle = nil
            let c = self.continuation
            self.continuation = nil
            if let failure { return (c, failure) }
            if have == size { return (c, nil) }
            if let error { return (c, (error as? URLError)?.code == .cancelled ? CancellationError() : error) }
            return (c, have == size ? nil : Stalled())
        }
        if let result { continuation?.resume(throwing: result) } else { continuation?.resume() }
    }
}

#if DEBUG
extension RangedFetch {
    /// The Simulator test (`-HopeUITest rangedFetch`): a stand-in server drops the connection, then
    /// stalls, then finishes. The file must come out whole, picked up where it stopped each time,
    /// with byte progress along the way. Debug builds only.
    static func selfTest() async -> String {
        let partial = FileManager.default.temporaryDirectory.appending(path: "uitest-model.part.partial")
        try? FileManager.default.removeItem(at: partial)
        testProtocols = [StubServer.self]
        StubServer.requests = []
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = StubServer.host
        comps.path = "/part"
        let size = Int64(StubServer.body.count)
        let updates = Updates()
        var errors: [String] = []
        for _ in 0..<5 {
            do {
                try await run(url: comps.url!, into: partial, size: size, stallAfter: 3) { updates.add($0) }
                break
            } catch is Stalled {
                errors.append("stalled")
            } catch {
                errors.append((error as? URLError).map { "lost \($0.code.rawValue)" } ?? error.localizedDescription)
            }
        }
        testProtocols = []
        let data = (try? Data(contentsOf: partial)) ?? Data()
        try? FileManager.default.removeItem(at: partial)
        let ranges = StubServer.requests.map { $0 ?? "none" }.joined(separator: ", ")
        return "\(data == StubServer.body ? "RANGED OK" : "RANGED FAILED"): \(data.count >> 20) of \(StubServer.body.count >> 20) MB, "
            + "tries ended: [\(errors.joined(separator: ", "))], ranges asked: [\(ranges)], "
            + "\(updates.count) progress updates, first \(updates.first >> 20) MB"
    }

    final class Updates: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int64] = []
        func add(_ value: Int64) { lock.withLock { values.append(value) } }
        var count: Int { lock.withLock { values.count } }
        var first: Int64 { lock.withLock { values.first { $0 > 0 } ?? -1 } }
    }

    /// Serves a 12 MB file: the first request drops after 5 MB, the second (from 5 MB) stalls
    /// after 3 MB more, the third sends the rest. Honors Range like GitHub's storage does.
    final class StubServer: URLProtocol, @unchecked Sendable {
        static let host = "hope-stub.invalid"
        nonisolated(unsafe) static var requests: [String?] = []
        static let body = Data((0..<(12 << 20)).map { UInt8(truncatingIfNeeded: $0 % 251) })
        override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let range = request.value(forHTTPHeaderField: "Range")
            Self.requests.append(range)
            let attempt = Self.requests.count
            let from = range.flatMap { Int($0.dropFirst(6).dropLast()) } ?? 0
            let response = HTTPURLResponse(url: request.url!, statusCode: range == nil ? 200 : 206, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Length": String(Self.body.count - from)])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            let stop = attempt == 1 ? 5 << 20 : attempt == 2 ? from + (3 << 20) : Self.body.count
            var at = from
            while at < stop {
                let end = min(stop, at + (1 << 20))
                client?.urlProtocol(self, didLoad: Self.body.subdata(in: at..<end))
                at = end
            }
            if attempt == 1 { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)) }
            else if attempt > 2 { client?.urlProtocolDidFinishLoading(self) }
            // The second one stalls: nothing more, never finishes.
        }
    }
}
#endif
