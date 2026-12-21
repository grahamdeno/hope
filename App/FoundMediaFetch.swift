import Foundation
import AVFoundation
import ImageIO
import UIKit
import HopeCore

/// Fetches what a link he shared to Hope points at, on the phone, only when he shares it (the Share
/// sheet) or pastes it in the chat: a Reddit post (its public JSON and media, through
/// `LinkImageDownload`), an X post (X's public embed answer for that one post, no account), or any
/// other page's shared image or video tags, or a direct file. Ephemeral session (no cookies, no
/// cache), https only, size-capped. What it keeps goes straight into Application Support/Hope/Images
/// with complete file protection; never Photos, iCloud or Files, and nothing is uploaded.
enum FoundMediaFetch {
    struct Saved: Sendable {
        let fileName: String
        let kind: FoundMedia.Kind
        var hasAudio = false
    }

    enum Resolved: Sendable {
        case items([FoundMedia.Item])
        /// The link itself answered with a picture; its bytes are already here.
        case picture(Data)
    }

    /// Hope's own temporary folder (inside the app, never shared), for downloads in progress.
    static var tempDirectory: URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "found", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.complete])
        return url
    }

    // MARK: What's at the link

    static func resolve(_ link: URL) async throws -> Resolved {
        switch FoundMedia.site(link) {
        case .reddit:
            guard RedditLink.target(link) != nil else { throw RedditLink.Failure.notAPost }
            let post = try await LinkImageDownload.redditPost(link)
            var items = FoundMedia.items(reddit: post.media)
            // A link post (RedGIFs, Imgur, Streamable, any page) often has only Reddit's still preview;
            // the GIF or video itself is on the page it links to.
            let onlyStill = !items.contains { $0.isAnimated || $0.alternatives.contains(where: \.isAnimated) }
            if onlyStill, let external = post.external, FoundMedia.site(external) != .reddit,
               case .items(let found)? = try? await resolve(external) {
                items = items.isEmpty ? found : FoundMedia.preferAnimated(reddit: items, external: found)
            }
            guard !items.isEmpty else { throw RedditLink.Failure.noMedia }
            return .items(items)
        case .x(let id):
            guard let api = FoundMedia.xSyndicationURL(id: id) else { throw FoundMedia.Failure.badLink }
            let session = LinkImageDownload.makeSession()
            defer { session.finishTasksAndInvalidate() }
            let (data, _) = try await LinkImageDownload.get(api, accept: "application/json", session: session, limit: 4 << 20) { (status: Int) -> Error? in
                if status == 403 || status == 404 || status == 410 { return FoundMedia.Failure.xUnavailable }
                return nil
            }
            let items = try FoundMedia.items(xSyndication: data)
            return .items(items)
        case .web:
            if let id = FoundMedia.redgifsID(link) {
                return .items(try await redgifs(id: id))
            }
            if let item = FoundMedia.directItem(link) {
                return .items([item])
            }
            return try await page(link)
        }
    }

    /// A RedGIFs clip: its page is drawn by script (no tags to read), so the clip's MP4 comes from
    /// RedGIFs' public API with a guest token. Both requests use one session, since the token only
    /// works from the device that asked for it.
    static func redgifs(id: String) async throws -> [FoundMedia.Item] {
        guard let tokenURL = FoundMedia.redgifsTokenURL, let clipURL = FoundMedia.redgifsClipURL(id: id) else { throw FoundMedia.Failure.badLink }
        let session = LinkImageDownload.makeSession()
        defer { session.finishTasksAndInvalidate() }
        let (tokenData, _) = try await LinkImageDownload.get(tokenURL, accept: "application/json", session: session, limit: 1 << 20)
        guard let token = FoundMedia.redgifsToken(json: tokenData) else { throw FoundMedia.Failure.noMedia }
        let (data, _) = try await LinkImageDownload.get(clipURL, accept: "application/json", session: session, limit: 4 << 20,
                                                        headers: ["Authorization": "Bearer \(token)"]) { (status: Int) -> Error? in
            if status == 404 || status == 410 { return FoundMedia.Failure.noMedia }
            return nil
        }
        return try FoundMedia.items(redgifs: data)
    }

    // MARK: Following (RedGIFs creators and tags he follows)

    /// One routine check's connection to RedGIFs: one ephemeral session and one guest token (no
    /// account) for the lists and the clips, since the token and the clip links only work from the
    /// device and session that asked. With `wifiOnly` the session refuses cellular and Low Data Mode
    /// networks, so nothing is fetched until the phone is on Wi-Fi. Nothing about him is sent: only
    /// the creator's name or the tag, and the clip ids.
    final class RedGifsFollowSession: @unchecked Sendable {
        let session: URLSession
        private var token: String?

        init(wifiOnly: Bool) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 60
            configuration.allowsExpensiveNetworkAccess = !wifiOnly
            configuration.allowsConstrainedNetworkAccess = !wifiOnly
            session = URLSession(configuration: configuration)
        }

        deinit { session.finishTasksAndInvalidate() }

        /// True when the request failed only because the phone isn't on Wi-Fi (cellular or Low Data Mode).
        static func waitingForWiFi(_ error: Error) -> Bool {
            guard let url = error as? URLError else { return false }
            return url.networkUnavailableReason == .expensive || url.networkUnavailableReason == .constrained
        }

        private func bearer() async throws -> String {
            if let token { return token }
            guard let tokenURL = FoundMedia.redgifsTokenURL else { throw FoundMedia.Failure.badLink }
            let (data, _) = try await LinkImageDownload.get(tokenURL, accept: "application/json", session: session, limit: 1 << 20)
            guard let fresh = FoundMedia.redgifsToken(json: data) else { throw FoundMedia.Failure.noMedia }
            token = fresh
            return fresh
        }

        /// The newest clips and photos of one followed source: a RedGIFs creator or tag (clips, photos or
        /// both, through the public API with the guest token), a subreddit or Reddit user (Reddit's keyless
        /// public listing; only the name is sent), or a gallery page (the page itself, one plain GET).
        func list(_ source: RedGifsFollow.Source) async throws -> [RedGifsFollow.Clip] {
            let urls = RedGifsFollow.listURLs(source)
            guard !urls.isEmpty else { throw source.kind.isRedGifs ? RedGifsFollow.Failure.notFound : RedGifsFollow.Failure.pageUnreadable }
            switch source.kind {
            case .creator, .tag:
                var all: [RedGifsFollow.Clip] = []
                for url in urls {
                    let token = try await bearer()
                    let (data, _) = try await LinkImageDownload.get(url, accept: "application/json", session: session, limit: 4 << 20,
                                                                    headers: ["Authorization": "Bearer \(token)"]) { (status: Int) -> Error? in
                        if status == 404 || status == 410 { return RedGifsFollow.Failure.notFound }
                        return nil
                    }
                    all += try RedGifsFollow.clips(json: data)
                }
                return all.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
            case .subreddit, .redditUser:
                let (data, _) = try await LinkImageDownload.get(urls[0], accept: "application/json", session: session, limit: 8 << 20) { (status: Int) -> Error? in
                    RedGifsFollow.redditFailure(status: status)
                }
                return try RedGifsFollow.redditPhotos(json: data)
            case .page:
                let (data, final) = try await LinkImageDownload.get(urls[0], accept: "text/html", session: session, limit: 8 << 20)
                let photos = RedGifsFollow.pagePhotos(html: String(decoding: data, as: UTF8.self), url: final)
                guard !photos.isEmpty else { throw RedGifsFollow.Failure.pageUnreadable }
                return photos
            }
        }

        /// Downloads one followed photo (its best size, then the others) and keeps it in Hope's private
        /// storage like any picture he saves (re-encoded, no metadata). A gallery page's own address goes
        /// along as the Referer, as a browser would send it.
        func savePhoto(_ clip: RedGifsFollow.Clip, referer: URL?) async throws -> Saved {
            guard let first = clip.files.first else { throw FoundMedia.Failure.noMedia }
            var headers: [String: String] = [:]
            if let referer { headers["Referer"] = referer.absoluteString }
            var firstError: Error?
            for file in [first] + first.alternatives {
                do {
                    let (data, _) = try await LinkImageDownload.get(file.url, accept: "image/*", session: session,
                                                                    limit: FoundMedia.maxImageBytes, headers: headers)
                    return try FoundMediaFetch.savePicture(data)
                } catch {
                    if RedGifsFollowSession.waitingForWiFi(error) { throw error }
                    if firstError == nil { firstError = error }
                }
            }
            throw firstError ?? FoundMedia.Failure.noMedia
        }

        /// Downloads one clip and keeps it in Hope's private storage. The smaller file comes first
        /// (storage and heat); the full one only when the smaller one isn't there.
        func save(clipID: String) async throws -> Saved {
            guard let clipURL = FoundMedia.redgifsClipURL(id: clipID) else { throw FoundMedia.Failure.badLink }
            let token = try await bearer()
            let (data, _) = try await LinkImageDownload.get(clipURL, accept: "application/json", session: session, limit: 4 << 20,
                                                            headers: ["Authorization": "Bearer \(token)"]) { (status: Int) -> Error? in
                if status == 404 || status == 410 { return FoundMedia.Failure.noMedia }
                return nil
            }
            guard let first = try FoundMedia.items(redgifs: data).first else { throw FoundMedia.Failure.noMedia }
            let files = ([first] + first.alternatives).sorted { lhs, rhs in
                lhs.url.lastPathComponent.contains("-mobile") && !rhs.url.lastPathComponent.contains("-mobile")
            }
            var firstError: Error?
            for file in files {
                do {
                    let downloaded = try await FoundMediaFetch.downloadFile(file.url, limit: FoundMedia.maxVideoBytes, session: session)
                    defer { try? FileManager.default.removeItem(at: downloaded) }
                    return try await FoundMediaFetch.saveVideo(downloaded)
                } catch {
                    if RedGifsFollowSession.waitingForWiFi(error) { throw error }
                    if firstError == nil { firstError = error }
                }
            }
            throw firstError ?? FoundMedia.Failure.noMedia
        }
    }

    /// Any other link: a picture as it is, a video file by its type, or a page's shared media tags.
    static func page(_ link: URL, redirects: Int = 1) async throws -> Resolved {
        guard link.scheme?.lowercased() == "https" else { throw FoundMedia.Failure.badLink }
        let session = LinkImageDownload.makeSession()
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: link)
        request.setValue("text/html,image/*;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue(LinkImageDownload.userAgent, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            bytes.task.cancel()
            throw LinkImageDownload.Failure.http(http.statusCode)
        }
        let final = response.url ?? link
        guard final.scheme?.lowercased() == "https" else {
            bytes.task.cancel()
            throw FoundMedia.Failure.badLink
        }
        let mime = (response.mimeType ?? "").lowercased()
        if mime.hasPrefix("video/") {
            bytes.task.cancel()
            return .items([FoundMedia.Item(url: final, kind: .video, source: .web)])
        }
        let picture = mime.hasPrefix("image/")
        let limit = picture ? FoundMedia.maxImageBytes : 4 << 20
        if picture, response.expectedContentLength > Int64(limit) {
            bytes.task.cancel()
            throw FoundMedia.Failure.tooBig
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit {
                bytes.task.cancel()
                if picture { throw FoundMedia.Failure.tooBig }
                break   // A long page: its head (where the tags are) is already here.
            }
        }
        if ImageImport.kind(data) != nil, !isVideoContainer(data) { return .picture(data) }
        let html = String(decoding: data, as: UTF8.self)
        let items = FoundMedia.items(html: html, base: final)
        if items.isEmpty, redirects > 0, let next = FoundMedia.metaRefresh(html: html, base: final), next != final {
            // A short link page that only forwards (`<meta http-equiv="refresh">`) to the real one.
            return try await page(next, redirects: redirects - 1)
        }
        guard !items.isEmpty else { throw FoundMedia.Failure.noMedia }
        return .items(items)
    }

    // MARK: Keeping it

    /// Downloads one item and keeps it, trying its alternatives when it can't be fetched, and when it
    /// turns out to be a still while an alternative is a GIF or video (a GIF link that answers with a
    /// still frame, say): the moving one is kept, and the still only when nothing else works.
    static func save(_ item: FoundMedia.Item) async throws -> Saved {
        let candidates = [item] + item.alternatives
        let anyAnimated = candidates.contains(where: \.isAnimated)
        var still: Saved?
        var firstError: Error?
        for candidate in candidates {
            // Once a still is kept, only something that moves can replace it.
            if still != nil, !candidate.isAnimated { continue }
            do {
                let saved = try await saveOne(candidate)
                if saved.kind != .image || !anyAnimated {
                    if let still { discard(still) }
                    return saved
                }
                still = saved
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let still { return still }
        throw firstError ?? FoundMedia.Failure.noMedia
    }

    /// Removes a file this fetch kept and then replaced (a still, once the GIF or video worked).
    private static func discard(_ saved: Saved) {
        try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: saved.fileName))
    }

    /// Downloads one file and keeps it: a picture re-encoded (no metadata), a GIF as it is, an
    /// animated WebP or PNG made into a GIF, a video as an MP4 (Reddit's sound merged in when it can
    /// be found), and an MP4 that's really a GIF made into a GIF on the phone.
    static func saveOne(_ item: FoundMedia.Item) async throws -> Saved {
        switch item.kind {
        case .image, .gif:
            let session = LinkImageDownload.makeSession()
            defer { session.finishTasksAndInvalidate() }
            let (data, _) = try await LinkImageDownload.get(item.url, accept: "image/gif,image/*;q=0.9", session: session, limit: FoundMedia.maxImageBytes)
            return try savePicture(data)
        case .video:
            let file = try await downloadFile(item.url, limit: FoundMedia.maxVideoBytes)
            defer { try? FileManager.default.removeItem(at: file) }
            if item.playsAsGIF { return try await saveAsGIF(video: file) }
            var merged: URL?
            for audio in item.audioCandidates {
                // Best effort: the first sound file that's there is merged; none means no sound.
                guard let sound = try? await downloadFile(audio, limit: 40 << 20) else { continue }
                defer { try? FileManager.default.removeItem(at: sound) }
                merged = try? await merge(video: file, audio: sound)
                break
            }
            defer { if let merged { try? FileManager.default.removeItem(at: merged) } }
            return try await saveVideo(merged ?? file)
        }
    }

    /// A photo, GIF or video he shared as a file (the Share sheet), already moved into Hope's own
    /// temporary folder.
    static func saveShared(file: URL) async throws -> Saved {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let handle = try FileHandle(forReadingFrom: file)
        let head = (try? handle.read(upToCount: 32)) ?? Data()
        try? handle.close()
        if ImageImport.kind(head) != nil, !isVideoContainer(head) {
            guard size <= FoundMedia.maxImageBytes else { throw FoundMedia.Failure.tooBig }
            let data = try Data(contentsOf: file)
            return try savePicture(data)
        }
        guard size <= FoundMedia.maxVideoBytes else { throw FoundMedia.Failure.tooBig }
        return try await saveVideo(file)
    }

    /// True for an MP4 or QuickTime file (ISO media whose brand isn't a HEIF picture's).
    static func isVideoContainer(_ data: Data) -> Bool {
        let b = [UInt8](data.prefix(12))
        guard b.count >= 12, b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 else { return false }   // ftyp
        let brand = String(decoding: b[8..<12], as: UTF8.self)
        return !["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1", "avif"].contains(brand)
    }

    /// A GIF with more than one frame is kept as it is; an animated WebP, PNG or HEIF sequence (many
    /// GIF sites and CDNs answer with an animated WebP) is made into a GIF; anything else becomes a
    /// still JPEG at most 2048 px on the long side, which also drops location and other metadata.
    static func savePicture(_ data: Data) throws -> Saved {
        guard let kind = ImageImport.kind(data), !isVideoContainer(data) else { throw FoundMedia.Failure.notMedia }
        let frameCount = GIFTools.frameCount(data)
        if kind == .gif, frameCount > 1 {
            let name = "found-\(UUID().uuidString).gif"
            try Storage.writePicture(data, to: Storage.imagesDirectory.appending(path: name))
            return Saved(fileName: name, kind: .gif)
        }
        // 480 px and 150 frames at most, so a long animation can't run the phone out of memory.
        if frameCount > 1, GIFTools.isAnimation(data), let frames = GIFTools.frames(data, maxSide: 480, frameLimit: 150), frames.images.count > 1,
           let gif = GIFTools.encode(frames) {
            let name = "found-\(UUID().uuidString).gif"
            try Storage.writePicture(gif, to: Storage.imagesDirectory.appending(path: name))
            return Saved(fileName: name, kind: .gif)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2048,
              ] as CFDictionary),
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.92)
        else { throw FoundMedia.Failure.notMedia }
        let name = "found-\(UUID().uuidString).jpg"
        try Storage.writePicture(jpeg, to: Storage.imagesDirectory.appending(path: name))
        return Saved(fileName: name, kind: .image)
    }

    /// An MP4 that's really a GIF, made into one on the phone (`VideoGIF`, within its limits).
    static func saveAsGIF(video file: URL) async throws -> Saved {
        let gif = try await VideoGIF.make(from: file)
        let name = "found-\(UUID().uuidString).gif"
        try Storage.writePicture(gif, to: Storage.imagesDirectory.appending(path: name))
        return Saved(fileName: name, kind: .gif)
    }

    /// Moves a checked video into the protected Images folder.
    static func saveVideo(_ file: URL) async throws -> Saved {
        let asset = AVURLAsset(url: file)
        let video = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        guard !video.isEmpty else { throw FoundMedia.Failure.videoUnreadable }
        let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let ext = file.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
        let name = "found-\(UUID().uuidString).\(ext)"
        let target = Storage.imagesDirectory.appending(path: name)
        try FileManager.default.moveItem(at: file, to: target)
        Storage.protect(target)
        return Saved(fileName: name, kind: .video, hasAudio: !audio.isEmpty)
    }

    /// Reddit's video and its separate sound in one MP4 (no re-encoding). Nil when it doesn't work out.
    static func merge(video: URL, audio: URL) async throws -> URL? {
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
              let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else { return nil }
        let duration = try await videoAsset.load(.duration)
        let audioDuration = try await audioAsset.load(.duration)
        let composition = AVMutableComposition()
        guard let v = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        try v.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: videoTrack, at: .zero)
        v.preferredTransform = try await videoTrack.load(.preferredTransform)
        try a.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(duration, audioDuration)), of: audioTrack, at: .zero)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { return nil }
        let out = tempDirectory.appending(path: "\(UUID().uuidString).mp4")
        try await export.export(to: out, as: .mp4)
        return out
    }

    /// Size-capped download of a video or sound file into Hope's own temporary folder.
    static func downloadFile(_ url: URL, limit: Int, session shared: URLSession? = nil) async throws -> URL {
        guard url.scheme?.lowercased() == "https" else { throw FoundMedia.Failure.badLink }
        let session = shared ?? LinkImageDownload.makeSession()
        defer { if shared == nil { session.finishTasksAndInvalidate() } }
        var request = URLRequest(url: url)
        request.setValue("video/mp4,audio/mp4,*/*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue(LinkImageDownload.userAgent, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            bytes.task.cancel()
            throw LinkImageDownload.Failure.http(http.statusCode)
        }
        if let final = response.url, final.scheme?.lowercased() != "https" {
            bytes.task.cancel()
            throw FoundMedia.Failure.badLink
        }
        if response.expectedContentLength > Int64(limit) {
            bytes.task.cancel()
            throw FoundMedia.Failure.tooBig
        }
        let file = tempDirectory.appending(path: "\(UUID().uuidString).mp4")
        guard FileManager.default.createFile(atPath: file.path, contents: nil,
                                             attributes: [.protectionKey: FileProtectionType.complete]) else {
            bytes.task.cancel()
            throw FoundMedia.Failure.videoUnreadable
        }
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            var buffer = Data()
            buffer.reserveCapacity(1 << 20)
            var written = 0
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 1 << 20 {
                    try handle.write(contentsOf: buffer)
                    written += buffer.count
                    buffer.removeAll(keepingCapacity: true)
                    if written > limit { throw FoundMedia.Failure.tooBig }
                }
            }
            try handle.write(contentsOf: buffer)
            written += buffer.count
            if written > limit { throw FoundMedia.Failure.tooBig }
        } catch {
            bytes.task.cancel()
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return file
    }
}
