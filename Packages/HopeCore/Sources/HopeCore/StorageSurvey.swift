import Foundation

/// One row of the storage breakdown. `bytes` already includes `children`, so adding a row to the
/// rows under it would count those files twice. Measuring never deletes or writes anything.
public struct StorageLine: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    /// Why the row is leftover data, or the path of a model file when that path is worth showing.
    public let note: String?
    public let bytes: Int64
    public let children: [StorageLine]

    public init(id: String, title: String, note: String? = nil, bytes: Int64, children: [StorageLine] = []) {
        self.id = id
        self.title = title
        self.note = note
        self.bytes = bytes
        self.children = children
    }
}

public struct StorageReport: Equatable, Sendable {
    public let lines: [StorageLine]
    /// The rows at the top level. Rows nested under them are already included.
    public var total: Int64 { lines.reduce(0) { $0 + $1.bytes } }
}

/// The folders Hope can measure. The app fills these in from the phone; tests pass a stand-in tree.
public struct StorageRoots: Sendable {
    public var container: URL
    public var applicationSupport: URL
    public var documents: URL
    public var caches: URL
    public var temporary: URL
    public var appGroup: URL?

    public init(container: URL, applicationSupport: URL, documents: URL, caches: URL, temporary: URL, appGroup: URL?) {
        self.container = container
        self.applicationSupport = applicationSupport
        self.documents = documents
        self.caches = caches
        self.temporary = temporary
        self.appGroup = appGroup
    }
}

/// Where Hope's data can live, and how much disk each place takes. Chat, photo and shape models are
/// named from the catalogs. Staging and building folders are installs that did not finish. A shape
/// view is links, so it is counted as the links and not as a second copy of the weights.
public enum StorageSurvey {
    public static let interruptedNote = "Interrupted install, still on disk."
    public static let notMovedNote = "Compiled for this phone, not moved into place."
    public static let linksOnlyNote = "Links only, not a second copy."
    public static let downloadLeftoverNote = "Download or join still on disk."
    public static let replacedNote = "Previous copy set aside by a restore."
    public static let restoreNote = "Unpacked backup, not swapped in yet."
    public static let backgroundDownloadsNote = "System background-download cache."
    public static let coreMLNote = "Specialized copies Core ML keeps after a model loads."
    public static let compileTempNote = "Left behind while a model was prepared for this phone."
    public static let otherNote = "In the app container, outside the folders above."
    public static let otherInHopeNote = "Conversation store and anything beside Models and Images."

    /// Files smaller than this, and not a known model, are folded into an Other row.
    static let namedFileMinimum: Int64 = 1 << 20

    public static func measure(_ roots: StorageRoots) -> StorageReport {
        let hopeURL = roots.applicationSupport.appending(path: "Hope", directoryHint: .isDirectory)
        let replacedURL = roots.applicationSupport.appending(path: "Hope-replaced", directoryHint: .isDirectory)
        let restoreURL = roots.applicationSupport.appending(path: "Hope-restore", directoryHint: .isDirectory)

        let hope = hopeLine(hopeURL)
        let replaced = StorageLine(id: "replaced", title: "Replaced data", note: replacedNote, bytes: bytes(at: replacedURL))
        let restore = StorageLine(id: "restore", title: "Restore waiting", note: restoreNote, bytes: bytes(at: restoreURL))
        let documents = StorageLine(id: "documents", title: "Documents", bytes: bytes(at: roots.documents))
        let caches = cachesLine(roots.caches)
        let temporary = temporaryLine(roots.temporary)
        let group = appGroupLine(roots.appGroup)

        var inside = Int64(0)
        let parts: [(URL, Int64)] = [
            (hopeURL, hope.bytes), (replacedURL, replaced.bytes), (restoreURL, restore.bytes),
            (roots.documents, documents.bytes), (roots.caches, caches.bytes), (roots.temporary, temporary.bytes),
        ]
        for (url, size) in parts where isInside(url, roots.container) { inside += size }
        if let groupURL = roots.appGroup, isInside(groupURL, roots.container) { inside += group.bytes }
        let other = StorageLine(id: "other", title: "Other", note: otherNote, bytes: max(0, bytes(at: roots.container) - inside))
        return StorageReport(lines: [hope, replaced, restore, documents, caches, temporary, group, other])
    }

    /// Bytes of the files at `url`. A symbolic link counts as the link, not as the file it points at.
    static func bytes(at url: URL) -> Int64 {
        listFiles(at: url).reduce(0) { $0 + $1.bytes }
    }

    // MARK: Hope

    private static func hopeLine(_ hope: URL) -> StorageLine {
        let files = listFiles(at: hope)
        let models = modelsLine(files.filter { inFolder($0, "Models") }, models: hope.appending(path: "Models", directoryHint: .isDirectory))
        let images = files.filter { inFolder($0, "Images") }
        let photos = StorageLine(id: "hope/images", title: "Images", note: "Photos, clips and GIFs.", bytes: sum(images))
        var children = [models, photos]
        let remainder = sum(files) - models.bytes - photos.bytes
        if remainder > 0 {
            children.append(StorageLine(id: "hope/other", title: "Other in Hope", note: otherInHopeNote, bytes: remainder))
        }
        return StorageLine(id: "hope", title: "Hope", note: "Application Support/Hope", bytes: sum(files), children: children)
    }

    private static let modelFolders = ["hosted", "Image", "Video", "Vision", "imported", "staging-video", "building-video"]

    private static func modelsLine(_ files: [DiskFile], models: URL) -> StorageLine {
        let loose = files.filter { file in !modelFolders.contains { inFolder(file, "Models/\($0)") } }
        var children: [StorageLine] = []
        children += chatLines(loose)
        children += strayLines(loose, idPrefix: "models/file", known: chatTitle)
        children.append(hostedLine(files.filter { inFolder($0, "Models/hosted") }))
        children.append(imageLine(files.filter { inFolder($0, "Models/Image") }, image: models.appending(path: "Image", directoryHint: .isDirectory)))
        children.append(StorageLine(id: "models/video", title: "Video", note: "Models/Video", bytes: sum(files.filter { inFolder($0, "Models/Video") })))
        if directoryExists(models.appending(path: "staging-video")) || files.contains(where: { inFolder($0, "Models/staging-video") }) {
            children.append(StorageLine(id: "models/staging-video", title: "Video model", note: interruptedNote, bytes: sum(files.filter { inFolder($0, "Models/staging-video") })))
        }
        if directoryExists(models.appending(path: "building-video")) || files.contains(where: { inFolder($0, "Models/building-video") }) {
            children.append(StorageLine(id: "models/building-video", title: "Video model", note: notMovedNote, bytes: sum(files.filter { inFolder($0, "Models/building-video") })))
        }
        children.append(visionLine(files.filter { inFolder($0, "Models/Vision") }))
        children.append(importedLine(files.filter { inFolder($0, "Models/imported") }))
        return balanced(id: "models", title: "Models", files: files, children: children, otherID: "models/other", otherTitle: "Other in Models")
    }

    private static func chatLines(_ files: [DiskFile]) -> [StorageLine] {
        files.compactMap { file in
            guard let title = chatTitle(file.name) else { return nil }
            let relative = file.relative.dropFirst("Models/".count)
            return StorageLine(id: "models/chat/\(file.relative)", title: title, note: String(relative), bytes: file.bytes)
        }
        .sorted { $0.title == $1.title ? $0.id < $1.id : $0.title < $1.title }
    }

    private static func chatTitle(_ name: String) -> String? {
        if let spec = ModelCatalog.spec(forFileName: name) { return spec.displayName }
        if let hosted = HostedCatalog.all.first(where: { $0.fileName == name }) { return hosted.displayName }
        return nil
    }

    private static func hostedLine(_ files: [DiskFile]) -> StorageLine {
        var buckets: [String: (model: HostedModel, bytes: Int64, leftover: Bool)] = [:]
        var loose: [DiskFile] = []
        for file in files {
            if let model = hostedModel(matching: file.name) {
                var entry = buckets[model.id] ?? (model, 0, false)
                entry.bytes += file.bytes
                if isDownloadLeftover(file.name) { entry.leftover = true }
                buckets[model.id] = entry
            } else {
                loose.append(file)
            }
        }
        var children = buckets.values.map { entry in
            StorageLine(id: "hosted/\(entry.model.id)", title: entry.model.displayName, note: entry.leftover ? downloadLeftoverNote : nil, bytes: entry.bytes)
        }
        .sorted { $0.title < $1.title }
        children += strayLines(loose, idPrefix: "hosted/file", known: { _ in nil })
        return balanced(id: "models/hosted", title: "Hosted", note: "Models/hosted", files: files, children: children, otherID: "hosted/other", otherTitle: "Other in hosted models")
    }

    private static func hostedModel(matching name: String) -> HostedModel? {
        HostedCatalog.all.first { model in
            if name == model.fileName || name == model.fileName + ".joining" || name == ".ok-" + model.id { return true }
            return model.parts.contains { name == $0.asset + ".part" || name == $0.asset + ".part.partial" }
        }
    }

    private static func isDownloadLeftover(_ name: String) -> Bool {
        name.hasSuffix(".partial") || name.hasSuffix(".joining") || name.hasSuffix(".part")
    }

    private static func imageLine(_ files: [DiskFile], image: URL) -> StorageLine {
        let groups = grouped(files, droppingPrefix: "Models/Image/")
        var names = Set(groups.keys)
        if directoryExists(image) {
            names.formUnion(childNames(image))
        }
        names.remove("shapes")
        var children: [StorageLine] = []
        for name in names.sorted() {
            let size = sum(groups[name] ?? [])
            if let label = imageFolderLabel(name), size > 0 || directoryExists(image.appending(path: name)) {
                children.append(StorageLine(id: "image/\(name)", title: label.title, note: label.note, bytes: size))
            } else if size >= namedFileMinimum {
                children.append(StorageLine(id: "image/\(name)", title: name, note: "Leftover in the photo models folder.", bytes: size))
            }
        }
        children.sort { imageOrder($0) < imageOrder($1) }
        children.append(shapesLine(files.filter { inFolder($0, "Models/Image/shapes") }))
        return balanced(id: "models/image", title: "Image", note: "Models/Image", files: files, children: children, otherID: "image/other", otherTitle: "Other in photo models")
    }

    private static func imageOrder(_ line: StorageLine) -> (Int, String) {
        if line.note == interruptedNote { return (2, line.title) }
        if line.note == notMovedNote { return (3, line.title) }
        return (1, line.title)
    }

    private static func imageFolderLabel(_ name: String) -> (title: String, note: String?)? {
        var rest = name
        var note: String?
        if rest.hasPrefix("staging-") {
            note = interruptedNote
            rest.removeFirst("staging-".count)
        } else if rest.hasPrefix("building-") {
            note = notMovedNote
            rest.removeFirst("building-".count)
        }
        guard let title = imageKindTitle(rest) else { return note == nil ? nil : (rest, note) }
        return (title, note)
    }

    private static func imageKindTitle(_ raw: String) -> String? {
        if raw == "video" { return "Video model" }
        guard let kind = ImageModelSpec.Kind(rawValue: raw) else { return nil }
        return ImageModelCatalog.spec(kind).displayName
    }

    private static func shapesLine(_ files: [DiskFile]) -> StorageLine {
        let groups = grouped(files, droppingPrefix: "Models/Image/shapes/")
        let children = groups.keys.sorted().map { name in
            let label = shapeFolderLabel(name)
            return StorageLine(id: "shapes/\(name)", title: label.title, note: label.note, bytes: sum(groups[name] ?? []))
        }
        return balanced(id: "image/shapes", title: "Shapes", note: "Models/Image/shapes", files: files, children: children, otherID: "shapes/other", otherTitle: "Other in shape packs")
    }

    private static func shapeFolderLabel(_ name: String) -> (title: String, note: String?) {
        var rest = name
        var note: String?
        if rest.hasPrefix("view-") {
            note = linksOnlyNote
            rest.removeFirst("view-".count)
        } else if rest.hasPrefix("staging-") {
            note = interruptedNote
            rest.removeFirst("staging-".count)
        } else if rest.hasPrefix("building-") {
            note = notMovedNote
            rest.removeFirst("building-".count)
        }
        guard let (kind, shape) = splitKindShape(rest) else { return (name, note) }
        let model = imageKindTitle(kind) ?? kind
        let shapeName = ImageShape(rawValue: shape)?.label ?? shape
        return ("\(shapeName) · \(model)", note)
    }

    private static func splitKindShape(_ name: String) -> (String, String)? {
        for shape in ImageShape.allCases {
            let suffix = "-" + shape.rawValue
            if name.hasSuffix(suffix), name.count > suffix.count {
                return (String(name.dropLast(suffix.count)), shape.rawValue)
            }
        }
        return nil
    }

    private static func visionLine(_ files: [DiskFile]) -> StorageLine {
        let spec = VisionCatalog.current
        let named: (String) -> String? = { name in
            if name == spec.model.fileName { return spec.model.displayName }
            if name == spec.projector.fileName { return spec.projector.displayName }
            return nil
        }
        let children = namedLines(files, idPrefix: "vision", known: named) + strayLines(files.filter { named($0.name) == nil }, idPrefix: "vision/file", known: { _ in nil })
        return balanced(id: "models/vision", title: "Vision", note: "Models/Vision", files: files, children: children, otherID: "vision/other", otherTitle: "Other in Vision")
    }

    private static func importedLine(_ files: [DiskFile]) -> StorageLine {
        let listed = files.filter { !$0.name.hasPrefix(".") }.map { file in
            StorageLine(id: "imported/\(file.relative)", title: file.name, bytes: file.bytes)
        }
        .sorted { $0.title < $1.title }
        return balanced(id: "models/imported", title: "Imported", note: "Models/imported", files: files, children: listed, otherID: "imported/other", otherTitle: "Other in imported models")
    }

    // MARK: Caches, temporary files, app group

    private static func cachesLine(_ caches: URL) -> StorageLine {
        let kids = childURLs(caches).sorted { $0.lastPathComponent < $1.lastPathComponent }
        var children: [StorageLine] = []
        var shown = Int64(0)
        for kid in kids {
            let name = kid.lastPathComponent
            let size = bytes(at: kid)
            let (title, note) = cacheLabel(name)
            if note != nil || size >= namedFileMinimum {
                children.append(StorageLine(id: "caches/\(name)", title: title, note: note, bytes: size))
                shown += size
            }
        }
        let total = bytes(at: caches)
        if !children.isEmpty, total > shown {
            children.append(StorageLine(id: "caches/other", title: "Other caches", bytes: total - shown))
        }
        return StorageLine(id: "caches", title: "Caches", note: "Library/Caches", bytes: total, children: children)
    }

    private static func cacheLabel(_ name: String) -> (String, String?) {
        let lower = name.lowercased()
        if lower.contains("nsurlsession") { return ("Background downloads", backgroundDownloadsNote) }
        if lower.contains("e5rt") || lower.contains("coreml") || lower.contains("espresso") {
            return ("Core ML specialized models", coreMLNote)
        }
        return (name, nil)
    }

    private static func temporaryLine(_ tmp: URL) -> StorageLine {
        let files = listFiles(at: tmp)
        let compile = files.filter { $0.relative.contains(".mlmodelc") }
        guard sum(compile) > 0 else {
            return StorageLine(id: "tmp", title: "Temporary files", note: "tmp", bytes: sum(files))
        }
        let children = [StorageLine(id: "tmp/coreml", title: "Core ML compile temporary", note: compileTempNote, bytes: sum(compile))]
        return balanced(id: "tmp", title: "Temporary files", note: "tmp", files: files, children: children, otherID: "tmp/other", otherTitle: "Other temporary files")
    }

    private static func appGroupLine(_ url: URL?) -> StorageLine {
        guard let url else {
            return StorageLine(id: "app-group", title: "App Group", note: "No app group container.", bytes: 0)
        }
        return StorageLine(id: "app-group", title: "App Group", note: "Share extension inbox.", bytes: bytes(at: url))
    }

    // MARK: Rows

    /// Known model files, whatever their size. `known` returns the row title.
    private static func namedLines(_ files: [DiskFile], idPrefix: String, known: (String) -> String?) -> [StorageLine] {
        files.compactMap { file in
            guard let title = known(file.name) else { return nil }
            return StorageLine(id: "\(idPrefix)/\(file.relative)", title: title, bytes: file.bytes)
        }
        .sorted { $0.title == $1.title ? $0.id < $1.id : $0.title < $1.title }
    }

    /// Unknown files large enough to matter, by their path. Smaller ones fall into the Other row.
    private static func strayLines(_ files: [DiskFile], idPrefix: String, known: (String) -> String?) -> [StorageLine] {
        files.filter { known($0.name) == nil && $0.bytes >= namedFileMinimum }.map { file in
            let relative = file.relative.split(separator: "/").dropFirst().joined(separator: "/")
            return StorageLine(id: "\(idPrefix)/\(file.relative)", title: relative.isEmpty ? file.name : relative, bytes: file.bytes)
        }
        .sorted { $0.title < $1.title }
    }

    /// Parent row whose size is every file, with an Other child when the named rows do not cover them.
    private static func balanced(id: String, title: String, note: String? = nil, files: [DiskFile], children: [StorageLine], otherID: String, otherTitle: String) -> StorageLine {
        let total = sum(files)
        var rows = children
        let shown = rows.reduce(Int64(0)) { $0 + $1.bytes }
        if total > shown {
            rows.append(StorageLine(id: otherID, title: otherTitle, bytes: total - shown))
        }
        return StorageLine(id: id, title: title, note: note, bytes: total, children: rows)
    }

    // MARK: Disk

    private struct DiskFile {
        var relative: String
        var name: String
        var bytes: Int64
    }

    private static func sum(_ files: [DiskFile]) -> Int64 { files.reduce(0) { $0 + $1.bytes } }

    private static func inFolder(_ file: DiskFile, _ folder: String) -> Bool {
        file.relative == folder || file.relative.hasPrefix(folder + "/")
    }

    private static func grouped(_ files: [DiskFile], droppingPrefix prefix: String) -> [String: [DiskFile]] {
        var groups: [String: [DiskFile]] = [:]
        for file in files {
            let rest = file.relative.hasPrefix(prefix) ? String(file.relative.dropFirst(prefix.count)) : file.relative
            let name = rest.split(separator: "/", maxSplits: 1).first.map(String.init) ?? rest
            groups[name, default: []].append(file)
        }
        return groups
    }

    private static func listFiles(at root: URL) -> [DiskFile] {
        guard let kind = fileKind(root) else { return [] }
        if kind.symlink || !kind.directory {
            return [DiskFile(relative: root.lastPathComponent, name: root.lastPathComponent, bytes: kind.bytes)]
        }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: []) else { return [] }
        var out: [DiskFile] = []
        while let item = enumerator.nextObject() as? URL {
            guard let kind = fileKind(item) else { continue }
            if kind.symlink { enumerator.skipDescendants() }
            guard kind.symlink || !kind.directory else { continue }
            let relative = relativePath(of: item, root: root)
            guard !relative.isEmpty else { continue }
            out.append(DiskFile(relative: relative, name: item.lastPathComponent, bytes: kind.bytes))
        }
        return out
    }

    /// Allocated size when the file system reports one, otherwise the file's length. Links use the link.
    private static func fileKind(_ url: URL) -> (symlink: Bool, directory: Bool, bytes: Int64)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let type = attrs[.type] as? FileAttributeType
        let symlink = type == .typeSymbolicLink
        let directory = type == .typeDirectory
        let logical = int64(attrs[.size])
        var bytes = logical
        if !symlink, !directory,
           let allocated = try? url.resourceValues(forKeys: [.fileAllocatedSizeKey]).fileAllocatedSize,
           Int64(allocated) >= logical {
            bytes = Int64(allocated)
        }
        return (symlink, directory, bytes)
    }

    private static func int64(_ value: Any?) -> Int64 {
        switch value {
        case let number as NSNumber: number.int64Value
        case let value as Int64: value
        case let value as Int: Int64(value)
        case let value as UInt64: Int64(clamping: value)
        default: 0
        }
    }

    private static func relativePath(of url: URL, root: URL) -> String {
        let rootPath = root.path.hasSuffix("/") ? String(root.path.dropLast()) : root.path
        let path = url.path
        if path.hasPrefix(rootPath + "/") { return String(path.dropFirst(rootPath.count + 1)) }
        return url.lastPathComponent
    }

    private static func directoryExists(_ url: URL) -> Bool {
        guard let kind = fileKind(url) else { return false }
        return kind.directory && !kind.symlink
    }

    private static func childURLs(_ url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
    }

    private static func childNames(_ url: URL) -> [String] {
        childURLs(url).map(\.lastPathComponent)
    }

    private static func isInside(_ url: URL, _ root: URL) -> Bool {
        let path = resolved(url)
        let base = resolved(root)
        return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    private static func resolved(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().path
        return path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    }
}
