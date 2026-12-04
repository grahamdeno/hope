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

/// One item Clear caches could not remove, with the reason the file system gave.
public struct CacheClearFailure: Equatable, Sendable, Identifiable {
    /// Path from Library/Caches or tmp, prefixed with that folder's name.
    public let path: String
    public let message: String
    public var id: String { path }

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
}

public struct CacheClearReport: Equatable, Sendable {
    /// Bytes of the files that were removed.
    public let removedBytes: Int64
    /// Items still on disk. An empty list means both folders were cleared.
    public let failures: [CacheClearFailure]

    public init(removedBytes: Int64, failures: [CacheClearFailure]) {
        self.removedBytes = removedBytes
        self.failures = failures
    }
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
/// `measure` only reads. `clearCaches` deletes the contents of Library/Caches and tmp, and nothing else.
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
    /// A folder big enough to list, whose files are each under `namedFileMinimum`.
    static let smallerFilesNote = "Smaller files."
    static let cacheClearRefusedNote = "Not cleared. Clear caches only deletes the contents of Library/Caches and temporary files."
    private static let cacheClearOutsideNote = "Left in place because it is outside Library/Caches and temporary files."

    /// Files smaller than this, and not a known model or cache label, are folded into an Other row.
    static let namedFileMinimum: Int64 = 1 << 20
    /// How many named rows one folder shows. The rest, largest first, stay in its Other row.
    static let detailRowLimit = 40
    /// Folder levels under Caches or tmp. Deeper than this, the largest files are listed by path.
    private static let detailDepthLimit = 8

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

    /// Removes the contents of Library/Caches and the temporary directory. The two directories stay.
    /// A symbolic link is removed and the file it points at is not. Nothing under Application Support
    /// (models, images, clips, the conversation store, replaced data, a restore in progress), Documents
    /// or the app group is deleted. A root that is one of those folders, inside one, or a parent of one
    /// is refused. An item the system will not delete is reported and the rest are still removed.
    public static func clearCaches(_ roots: StorageRoots) -> CacheClearReport {
        clearCaches(roots, remove: { try FileManager.default.removeItem(at: $0) })
    }

    static func clearCaches(_ roots: StorageRoots, remove: @Sendable (URL) throws -> Void) -> CacheClearReport {
        let protected = cacheClearProtectedRoots(roots)
        var removed = Int64(0)
        var failures: [CacheClearFailure] = []
        func clear(_ url: URL, label: String) {
            let resolvedURL = url.resolvingSymlinksInPath()
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDirectory) else { return }
            guard isDirectory.boolValue, rootIsSafe(resolvedURL, protected: protected) else {
                failures.append(CacheClearFailure(path: label, message: cacheClearRefusedNote))
                return
            }
            let outcome = deleteContents(of: resolvedURL, label: label, remove: remove)
            removed += outcome.removed
            failures.append(contentsOf: outcome.failures)
        }
        clear(roots.caches, label: "Library/Caches")
        clear(roots.temporary, label: "tmp")
        return CacheClearReport(removedBytes: removed, failures: failures)
    }

    /// Application Support (Hope, Hope-replaced, Hope-restore and the rest), Documents and the app group.
    private static func cacheClearProtectedRoots(_ roots: StorageRoots) -> [URL] {
        var urls = [
            roots.applicationSupport,
            roots.applicationSupport.appending(path: "Hope", directoryHint: .isDirectory),
            roots.applicationSupport.appending(path: "Hope-replaced", directoryHint: .isDirectory),
            roots.applicationSupport.appending(path: "Hope-restore", directoryHint: .isDirectory),
            roots.documents,
        ]
        if let appGroup = roots.appGroup { urls.append(appGroup) }
        return urls
    }

    /// True when removing `item` stays inside `root`. The root itself is never removed.
    /// A symbolic link that sits inside `root` may be removed; the file it points at is not.
    static func cacheClearMayDelete(_ item: URL, root: URL) -> Bool {
        let rootPath = lexicalPath(root)
        let itemPath = lexicalPath(item)
        guard !rootPath.isEmpty, rootPath != "/", itemPath != rootPath, itemPath.hasPrefix(rootPath + "/") else { return false }
        if let kind = fileKind(item), kind.symlink { return true }
        return isInside(item, root)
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
        placeLine(id: "caches", title: "Caches", note: "Library/Caches", root: caches, otherID: "caches/other", otherTitle: "Other caches")
    }

    private static func temporaryLine(_ tmp: URL) -> StorageLine {
        placeLine(id: "tmp", title: "Temporary files", note: "tmp", root: tmp, otherID: "tmp/other", otherTitle: "Other temporary files")
    }

    /// One folder, its total, and the large folders and files inside it. Small entries fold into Other.
    private static func placeLine(id: String, title: String, note: String, root: URL, otherID: String, otherTitle: String) -> StorageLine {
        let node = diskNode(at: root)
        let children = detailLines(node, idPrefix: id, depth: 0, otherID: otherID, otherTitle: otherTitle)
        return StorageLine(id: id, title: title, note: note, bytes: node.total, children: children)
    }

    private static func entryLabel(_ name: String) -> (title: String, note: String?) {
        let lower = name.lowercased()
        if lower.contains("nsurlsession") { return ("Background downloads", backgroundDownloadsNote) }
        if lower.contains("e5rt") || lower.contains("coreml") || lower.contains("espresso") {
            return ("Core ML specialized models", coreMLNote)
        }
        if lower.contains(".mlmodelc") { return ("Core ML compile temporary", compileTempNote) }
        return (name, nil)
    }

    private struct RankedLine {
        var bytes: Int64
        var line: StorageLine
        var pinned: Bool
    }

    private static func detailLines(_ node: DiskNode, idPrefix: String, depth: Int, otherID: String, otherTitle: String) -> [StorageLine] {
        var ranked: [RankedLine] = []
        for (name, child) in node.dirs {
            let size = child.total
            let (title, note) = entryLabel(name)
            let pinned = note != nil
            guard pinned || size >= namedFileMinimum else { continue }
            let childID = "\(idPrefix)/\(name)"
            let kids: [StorageLine]
            if depth + 1 >= detailDepthLimit {
                kids = largestFileLines(child, idPrefix: childID)
            } else {
                kids = detailLines(child, idPrefix: childID, depth: depth + 1, otherID: "fold:\(childID)", otherTitle: "Other items")
            }
            var rowNote = note
            if kids.isEmpty, size > 0, rowNote == nil { rowNote = smallerFilesNote }
            ranked.append(RankedLine(
                bytes: size,
                line: StorageLine(id: childID, title: title, note: rowNote, bytes: size, children: kids),
                pinned: pinned
            ))
        }
        for file in node.files {
            let (title, note) = entryLabel(file.name)
            let pinned = note != nil
            guard pinned || file.bytes >= namedFileMinimum else { continue }
            ranked.append(RankedLine(
                bytes: file.bytes,
                line: StorageLine(id: "\(idPrefix)/file/\(file.name)", title: title, note: note, bytes: file.bytes),
                pinned: pinned
            ))
        }
        return balance(ranked, total: node.total, otherID: otherID, otherTitle: otherTitle)
    }

    /// Past `detailDepthLimit`, name the largest files (their path under this folder) instead of every directory.
    private static func largestFileLines(_ node: DiskNode, idPrefix: String) -> [StorageLine] {
        var files: [(path: String, name: String, bytes: Int64)] = []
        func walk(_ node: DiskNode, _ prefix: String) {
            for file in node.files {
                let path = prefix.isEmpty ? file.name : prefix + "/" + file.name
                files.append((path, file.name, file.bytes))
            }
            for (name, child) in node.dirs {
                let next = prefix.isEmpty ? name : prefix + "/" + name
                walk(child, next)
            }
        }
        walk(node, "")
        let ranked = files.compactMap { file -> RankedLine? in
            let (title, note) = entryLabel(file.name)
            let pinned = note != nil
            guard pinned || file.bytes >= namedFileMinimum else { return nil }
            let shown = note == nil ? file.path : title
            return RankedLine(
                bytes: file.bytes,
                line: StorageLine(id: "\(idPrefix)/file/\(file.path)", title: shown, note: note, bytes: file.bytes),
                pinned: pinned
            )
        }
        return balance(ranked, total: node.total, otherID: "fold:\(idPrefix)", otherTitle: "Other items")
    }

    /// Largest rows, with labeled rows always kept. Anything not named folds into one Other row.
    private static func balance(_ ranked: [RankedLine], total: Int64, otherID: String, otherTitle: String) -> [StorageLine] {
        let pinned = ranked.filter(\.pinned)
        var flex = ranked.filter { !$0.pinned }
        flex.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.line.title < rhs.line.title
        }
        let room = max(0, detailRowLimit - pinned.count)
        let kept = pinned + Array(flex.prefix(room))
        guard !kept.isEmpty else { return [] }
        let shown = kept.reduce(Int64(0)) { $0 + $1.bytes }
        // The map and the sort are separate statements, each with a known row type.
        // One chained map and ternary comparison is too much for the Xcode type checker.
        let lines: [StorageLine] = kept.map { item in item.line }
        var rows: [StorageLine] = lines.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.title < rhs.title
        }
        if total > shown {
            rows.append(StorageLine(id: otherID, title: otherTitle, bytes: total - shown))
        }
        return rows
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

    /// Files grouped by the folders under one root. Directory totals are the files inside them.
    private struct DiskNode {
        var files: [DiskFile] = []
        var dirs: [String: DiskNode] = [:]

        var total: Int64 {
            files.reduce(0) { $0 + $1.bytes } + dirs.values.reduce(0) { $0 + $1.total }
        }

        mutating func insert(_ file: DiskFile) {
            let parts = file.relative.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard let name = parts.first else { return }
            if parts.count == 1 {
                files.append(file)
                return
            }
            var child = dirs[name] ?? DiskNode()
            child.insert(DiskFile(relative: parts.dropFirst().joined(separator: "/"), name: file.name, bytes: file.bytes))
            dirs[name] = child
        }

        mutating func ensureDir(_ name: String) {
            guard !name.isEmpty, !files.contains(where: { $0.name == name }), dirs[name] == nil else { return }
            dirs[name] = DiskNode()
        }
    }

    private static func diskNode(at root: URL) -> DiskNode {
        var node = DiskNode()
        for file in listFiles(at: root) { node.insert(file) }
        for url in childURLs(root) {
            guard let kind = fileKind(url), kind.directory, !kind.symlink else { continue }
            node.ensureDir(url.lastPathComponent)
        }
        return node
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
            // The enumerator does not follow links, so a link needs no skip. `skipDescendants()` after a
            // link skipped the last real folder it had entered instead, and those files went uncounted.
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
        let base = canonical(root.path)
        let rootPath = base.hasSuffix("/") && base.count > 1 ? String(base.dropLast()) : base
        let path = canonical(url.path)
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
        let path = canonical(url.resolvingSymlinksInPath().path)
        return path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    }

    /// One spelling for the same folder. `/var`, `/tmp` and `/etc` are links to `/private/...` on
    /// Apple systems, and the two spellings both turn up: `resolvingSymlinksInPath()` drops a leading
    /// `/private` while a directory listing keeps it (the app's own container is under `/private/var`).
    /// Comparing them as written made every cache item look outside its root, so nothing was cleared.
    static func canonical(_ path: String) -> String {
        for linked in ["/var", "/tmp", "/etc"] {
            let spelled = "/private" + linked
            if path == spelled || path.hasPrefix(spelled + "/") { return String(path.dropFirst("/private".count)) }
        }
        return path
    }

    /// `.` and `..` removed, symbolic links left as links. Used so a path cannot step out of a cache folder.
    private static func lexicalPath(_ url: URL) -> String {
        let raw = url.path
        let absolute = raw.hasPrefix("/")
        var parts: [String] = []
        for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if let last = parts.last, last != ".." { parts.removeLast() }
                else if !absolute { parts.append("..") }
                continue
            }
            parts.append(String(part))
        }
        return canonical((absolute ? "/" : "") + parts.joined(separator: "/"))
    }

    private static func rootIsSafe(_ root: URL, protected: [URL]) -> Bool {
        let path = resolved(root)
        guard !path.isEmpty, path != "/", directoryExists(root) else { return false }
        for guardURL in protected {
            let guarded = resolved(guardURL)
            guard !guarded.isEmpty, guarded != "/" else { continue }
            if path == guarded || path.hasPrefix(guarded + "/") || guarded.hasPrefix(path + "/") { return false }
        }
        return true
    }

    private static func deleteContents(of root: URL, label: String, remove: (URL) throws -> Void) -> (removed: Int64, failures: [CacheClearFailure]) {
        var removed = Int64(0)
        var failures: [CacheClearFailure] = []
        for child in childURLs(root) {
            let outcome = deleteItem(child, root: root, label: label, remove: remove)
            removed += outcome.removed
            failures.append(contentsOf: outcome.failures)
        }
        return (removed, failures)
    }

    private static func deleteItem(_ item: URL, root: URL, label: String, remove: (URL) throws -> Void) -> (removed: Int64, failures: [CacheClearFailure]) {
        let display = label + "/" + relativePath(of: item, root: root)
        guard cacheClearMayDelete(item, root: root) else {
            return (0, [CacheClearFailure(path: display, message: cacheClearOutsideNote)])
        }
        guard let kind = fileKind(item) else { return (0, []) }
        if kind.symlink || !kind.directory {
            do {
                try remove(item)
                return (kind.bytes, [])
            } catch {
                return (0, [CacheClearFailure(path: display, message: errorMessage(error))])
            }
        }
        var removed = Int64(0)
        var failures: [CacheClearFailure] = []
        for child in childURLs(item) {
            let outcome = deleteItem(child, root: root, label: label, remove: remove)
            removed += outcome.removed
            failures.append(contentsOf: outcome.failures)
        }
        // A child that stayed (in use, or outside this folder) keeps the directory. One report is enough.
        guard failures.isEmpty else { return (removed, failures) }
        do {
            try remove(item)
        } catch {
            failures.append(CacheClearFailure(path: display, message: errorMessage(error)))
        }
        return (removed, failures)
    }

    private static func errorMessage(_ error: Error) -> String {
        if let text = (error as? LocalizedError)?.errorDescription, !text.isEmpty { return text }
        let text = (error as NSError).localizedDescription
        return text.isEmpty ? "Could not delete it." : text
    }
}
