import UIKit
import SwiftUI
import Observation
import UniformTypeIdentifiers

/// Share > Hope. Takes one link (or one photo, GIF or video file) from Safari, Reddit, X or any app,
/// and on Save to Found leaves it in the App Group inbox
/// (`ShareInbox/<id>.json`, plus the file beside it) for Hope to pick up the next time it opens.
/// Hope then moves it into its own private storage, deletes it from the inbox, fetches the media on
/// the phone and keeps it quietly (the Found gallery); she shows it to him later, on her own timing. Nothing is
/// fetched or sent anywhere from here, and nothing is written to Photos, iCloud or Files.
///
/// A link can instead go to her library as a story (Add to her library): the record says `story`, and from Safari
/// the page he is looking at (handed over by `StoryPage.js`, which only reads the open page) is saved beside it as
/// `<id>.html`, so Hope keeps just the story text without opening page 1 again (`StoryLink` in HopeCore).
///
/// The record's fields match `ShareInbox.Item` in HopeCore (id, link, file, adultConfirmed, createdAt; the app no
/// longer gates on adultConfirmed, which stays only so older and newer records decode the same);
/// `FoundMediaTests.testShareInboxRecordFromTheExtension` decodes exactly this shape.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let card = ShareCard(model: model,
                             onSend: { [weak self] in self?.send(asStory: false) },
                             onStory: { [weak self] in self?.send(asStory: true) },
                             onCancel: { [weak self] in self?.cancel() })
        let host = UIHostingController(rootView: card)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { await model.load(items) }
    }

    private func send(asStory: Bool) {
        guard model.save(asStory: asStory) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1100))
            self.extensionContext?.completeRequest(returningItems: nil)
        }
    }

    private func cancel() {
        model.discard()
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }
}

@MainActor
@Observable
final class ShareModel {
    enum State: Equatable {
        case loading
        case ready
        case unsupported(String)
        case sent
        case failed(String)
    }

    nonisolated static let appGroup = "group.com.grahamdeno.hope"
    nonisolated static let maxFileBytes = 150 * 1024 * 1024
    /// Largest page Safari hands over that is kept for a story (larger pages are fetched by the app instead).
    nonisolated static let maxPageBytes = 4 * 1024 * 1024

    private(set) var state: State = .loading
    /// The https link he shared, if it was a link.
    private(set) var link: String?
    /// A shared file, copied into the extension's own temporary folder until he taps Send.
    private(set) var file: URL?
    /// From Safari: the open page's HTML (for Add to her library).
    private(set) var pageHTML: String?
    /// Whether he chose Add to her library.
    private(set) var sentAsStory = false
    var summary: String {
        if let link { return link }
        guard let file else { return "" }
        if let type = UTType(filenameExtension: file.pathExtension) {
            if type.conforms(to: .gif) { return "A GIF" }
            if type.conforms(to: .movie) { return "A video" }
            if type.conforms(to: .image) { return "A picture" }
        }
        return "A file"
    }

    func load(_ items: [NSExtensionItem]) async {
        let providers = items.flatMap { $0.attachments ?? [] }
        // Safari runs StoryPage.js and hands over the open page: its link, and its HTML for a story.
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
            guard let item = try? await provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier) as? NSDictionary,
                  let results = item[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any],
                  let raw = results["url"] as? String, let clean = Self.https(raw) else { continue }
            link = clean
            if let html = results["html"] as? String, html.utf8.count <= Self.maxPageBytes { pageHTML = html }
            state = .ready
            return
        }
        // A link first (Safari, Reddit and X share the post's link), then a link inside text,
        // then a photo, GIF or video file.
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = await Self.loadURL(provider) {
                if url.isFileURL {
                    if await copyFile(from: provider) { return }
                } else if let clean = Self.https(url.absoluteString) {
                    link = clean
                    state = .ready
                    return
                }
            }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
               let clean = Self.firstLink(in: text) {
                link = clean
                state = .ready
                return
            }
        }
        for provider in providers {
            if await copyFile(from: provider) { return }
        }
        if case .loading = state {
            state = .unsupported("Hope can take a link to a post or page, or one photo, GIF or video.")
        }
    }

    /// Writes the record (and moves the file) into the inbox. True when it's there.
    func save(asStory: Bool = false) -> Bool {
        guard state == .ready else { return false }
        let asStory = asStory && link != nil
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroup) else {
            state = .failed("Hope's share inbox isn't available. Open Hope once, then try again.")
            return false
        }
        let inbox = group.appendingPathComponent("ShareInbox", isDirectory: true)
        let id = UUID()
        var record: [String: Any] = [
            "id": id.uuidString,
            "adultConfirmed": true,
            "createdAt": Date().timeIntervalSince1970,
        ]
        do {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            if let file {
                let ext = file.pathExtension.isEmpty ? "bin" : file.pathExtension.lowercased()
                let name = "\(id.uuidString).\(ext)"
                let target = inbox.appendingPathComponent(name)
                try FileManager.default.moveItem(at: file, to: target)
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
                self.file = nil
                record["file"] = name
            } else if let link {
                record["link"] = link
                if asStory {
                    record["story"] = true
                    if let pageHTML {
                        let name = "\(id.uuidString).html"
                        try Data(pageHTML.utf8).write(to: inbox.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
                        record["page"] = name
                    }
                }
            }
            let data = try JSONSerialization.data(withJSONObject: record)
            try data.write(to: inbox.appendingPathComponent("\(id.uuidString).json"), options: [.atomic, .completeFileProtection])
        } catch {
            state = .failed("Couldn't hand that to Hope (\(error.localizedDescription)).")
            return false
        }
        sentAsStory = asStory
        state = .sent
        return true
    }

    func discard() {
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }

    // MARK: Reading what was shared

    private static func loadURL(_ provider: NSItemProvider) async -> URL? {
        guard let item = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) else { return nil }
        if let url = item as? URL { return url }
        if let text = item as? String { return URL(string: text) }
        if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
        return nil
    }

    /// Copies one photo, GIF or video into the extension's own temporary folder (the system's copy
    /// goes away as soon as it's read). GIF is checked before image so it keeps its frames.
    private func copyFile(from provider: NSItemProvider) async -> Bool {
        for type in [UTType.gif, .movie, .image] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            let copied: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    guard let url else { return continuation.resume(returning: nil) }
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    guard size > 0, size <= Self.maxFileBytes else { return continuation.resume(returning: nil) }
                    let ext = url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "bin") : url.pathExtension
                    let target = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
                    do {
                        try FileManager.default.copyItem(at: url, to: target)
                        continuation.resume(returning: target)
                    } catch {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let copied {
                file = copied
                state = .ready
                return true
            }
            state = .unsupported("That file is too big or couldn't be read (up to \(Self.maxFileBytes >> 20) MB).")
            return false
        }
        return false
    }

    /// https only (http is upgraded), with a host and no credentials.
    nonisolated static func https(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("http:") { text = "https:" + text.dropFirst(5) }
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url.absoluteString
    }

    nonisolated static func firstLink(in text: String) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for match in detector.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text)) {
            if let url = match.url, let clean = https(url.absoluteString) { return clean }
        }
        return nil
    }
}

/// The small card in the Share sheet.
struct ShareCard: View {
    let model: ShareModel
    let onSend: () -> Void
    let onStory: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Send to Hope").font(.headline)
                    Spacer()
                    Button("Cancel", action: onCancel)
                }
                switch model.state {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity)
                case .ready:
                    Text(model.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .truncationMode(.middle)
                    Text(model.link == nil
                         ? "She'll save it quietly next time you open Hope. It stays inside Hope only."
                         : "Save to Found keeps the photo or video in it. Add to her library keeps the story (as a book) or comic on this page, all its pages. Hope does it next time you open it, on this phone only.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(action: onSend) {
                        Text(model.link == nil ? "Send" : "Save to Found")
                            .bold()
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.pink)
                    if model.link != nil {
                        Button(action: onStory) {
                            Label("Add to her library", systemImage: "books.vertical")
                                .bold()
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(.pink)
                    }
                case .sent:
                    Label(model.sentAsStory ? "Sent. Hope will add it to her library." : "Sent. Hope will save it quietly.",
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .unsupported(let why), .failed(let why):
                    Text(why).font(.footnote).foregroundStyle(.red)
                }
            }
            .padding(20)
            .background(Color(white: 0.11), in: .rect(cornerRadius: 22))
            .padding()
        }
        .preferredColorScheme(.dark)
    }
}
