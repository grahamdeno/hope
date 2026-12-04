import Foundation
#if canImport(CryptoKit) && canImport(CommonCrypto)
import CryptoKit
import CommonCrypto

/// One encrypted file holding a whole Hope store (the SwiftData store files, images, captions, comics,
/// stories, reference photos), for his own backup through the Files sheet.
///
/// Layout: "HOPEBAK1", version, KDF id, PBKDF2-HMAC-SHA256 iterations and a 16-byte salt, the chunk size,
/// then the content as AES-256-GCM chunks (each `[UInt32 length][nonce | ciphertext | tag]`). Every
/// chunk is authenticated with the header, its index and whether it is the last one, so a wrong
/// passphrase, a changed byte, reordered chunks or a cut-off file all fail. The content inside is a
/// list of files: "E", path length, path, size, bytes; "Z" ends it.
public enum BackupArchive {
    public enum BackupError: Error, Equatable, LocalizedError {
        case notABackup, wrongPassphrase, damaged, badPath(String), io(String)
        public var errorDescription: String? {
            switch self {
            case .notABackup: "That file isn't a Hope backup."
            case .wrongPassphrase: "The passphrase doesn't open this backup."
            case .damaged: "The backup is damaged or incomplete."
            case .badPath(let p): "The backup holds a file with a bad path (\(p))."
            case .io(let why): "Couldn't read or write the backup: \(why)"
            }
        }
    }

    static let magic = Array("HOPEBAK1".utf8)
    public static let defaultIterations = 310_000
    public static let chunkSize = 1 << 20

    public static func deriveKey(passphrase: String, salt: [UInt8], iterations: Int) -> SymmetricKey {
        var key = [UInt8](repeating: 0, count: 32)
        let password = Array(passphrase.utf8)
        let status = password.withUnsafeBufferPointer { pw in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }, pw.count,
                                 salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &key, key.count)
        }
        precondition(status == kCCSuccess, "PBKDF2 failed")
        return SymmetricKey(data: key)
    }

    static func be<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
    static func readBE<T: FixedWidthInteger>(_ bytes: ArraySlice<UInt8>) -> T {
        bytes.reduce(T(0)) { ($0 << 8) | T($1) }
    }

    static func aad(header: [UInt8], index: UInt64, final: Bool) -> Data {
        Data(header + be(index) + [final ? 1 : 0])
    }

    /// Checks a path from inside a backup: relative, no "..", no empty parts.
    public static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { !$0.isEmpty && $0 != ".." && $0 != "." }
    }

    /// Writes `files` (path inside the backup, file on disk) to `output`.
    public static func write(files: [(path: String, url: URL)], to output: URL, passphrase: String,
                             iterations: Int = defaultIterations, progress: ((Double) -> Void)? = nil) throws {
        var salt = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt) == errSecSuccess else { throw BackupError.io("no random bytes") }
        let key = deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        let header = magic + [1, 1] + be(UInt32(iterations)) + salt + be(UInt32(chunkSize))
        FileManager.default.createFile(atPath: output.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: output) else { throw BackupError.io("can't create \(output.lastPathComponent)") }
        defer { try? out.close() }
        try out.write(contentsOf: Data(header))
        var buffer: [UInt8] = []
        var index: UInt64 = 0
        func seal(final: Bool) throws {
            let box = try AES.GCM.seal(Data(buffer), using: key, authenticating: aad(header: header, index: index, final: final))
            guard let combined = box.combined else { throw BackupError.io("seal") }
            try out.write(contentsOf: Data(be(UInt32(combined.count))) + combined)
            buffer.removeAll(keepingCapacity: true)
            index += 1
        }
        func emit(_ bytes: [UInt8]) throws {
            buffer += bytes
            while buffer.count >= chunkSize {
                let rest = Array(buffer[chunkSize...])
                buffer = Array(buffer[..<chunkSize])
                try seal(final: false)
                buffer = rest
            }
        }
        let total = max(1, files.reduce(Int64(0)) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.url.path)[.size] as? Int64) ?? 0) })
        var done: Int64 = 0
        for file in files {
            guard isSafe(file.path) else { throw BackupError.badPath(file.path) }
            guard let handle = try? FileHandle(forReadingFrom: file.url) else { throw BackupError.io("can't read \(file.path)") }
            defer { try? handle.close() }
            let size = (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? Int64) ?? 0
            let path = Array(file.path.utf8)
            try emit(Array("E".utf8) + be(UInt32(path.count)) + path + be(UInt64(size)))
            var left = size
            while left > 0 {
                let chunk = try handle.read(upToCount: Int(min(left, Int64(chunkSize)))) ?? Data()
                guard !chunk.isEmpty else { throw BackupError.io("\(file.path) changed while it was saved") }
                try emit(Array(chunk))
                left -= Int64(chunk.count)
                done += Int64(chunk.count)
                progress?(Double(done) / Double(total))
            }
        }
        try emit(Array("Z".utf8))
        try seal(final: true)
    }

    /// Opens `archive` into `folder` (which should be empty). Returns the paths written.
    @discardableResult
    public static func read(_ archive: URL, passphrase: String, into folder: URL, progress: ((Double) -> Void)? = nil) throws -> [String] {
        guard let input = try? FileHandle(forReadingFrom: archive) else { throw BackupError.io("can't open the file") }
        defer { try? input.close() }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int64) ?? 1
        let headerSize = 8 + 2 + 4 + 16 + 4
        guard let headData = try input.read(upToCount: headerSize), headData.count == headerSize else { throw BackupError.notABackup }
        let header = Array(headData)
        guard Array(header[0..<8]) == magic, header[8] == 1, header[9] == 1 else { throw BackupError.notABackup }
        let iterations: UInt32 = readBE(header[10..<14])
        let salt = Array(header[14..<30])
        guard iterations >= 1000, iterations <= 10_000_000 else { throw BackupError.notABackup }
        let key = deriveKey(passphrase: passphrase, salt: salt, iterations: Int(iterations))

        func nextSealed() throws -> Data? {
            guard let lengthData = try input.read(upToCount: 4), !lengthData.isEmpty else { return nil }
            guard lengthData.count == 4 else { throw BackupError.damaged }
            let length: UInt32 = readBE(ArraySlice(lengthData))
            guard length >= 28, length <= UInt32(chunkSize + 64) else { throw BackupError.damaged }
            guard let sealed = try input.read(upToCount: Int(length)), sealed.count == Int(length) else { throw BackupError.damaged }
            return sealed
        }

        var written: [String] = []
        var plain: [UInt8] = []
        var cursor = 0
        var current: (handle: FileHandle, left: Int64)?
        var ended = false
        // Parses as much of `plain` as is there.
        func parse() throws {
            while true {
                if var file = current {
                    let take = Int(min(file.left, Int64(plain.count - cursor)))
                    if take > 0 {
                        try file.handle.write(contentsOf: Data(plain[cursor..<(cursor + take)]))
                        cursor += take
                        file.left -= Int64(take)
                    }
                    if file.left == 0 { try file.handle.close(); current = nil } else { current = file; return }
                }
                guard cursor < plain.count else { return }
                if plain[cursor] == UInt8(ascii: "Z") { ended = true; cursor += 1; return }
                guard plain[cursor] == UInt8(ascii: "E") else { throw BackupError.damaged }
                guard plain.count - cursor >= 5 else { return }
                let pathLength = Int(readBE(plain[(cursor + 1)..<(cursor + 5)]) as UInt32)
                guard pathLength > 0, pathLength < 4096 else { throw BackupError.damaged }
                guard plain.count - cursor >= 5 + pathLength + 8 else { return }
                let path = String(decoding: plain[(cursor + 5)..<(cursor + 5 + pathLength)], as: UTF8.self)
                let size: UInt64 = readBE(plain[(cursor + 5 + pathLength)..<(cursor + 13 + pathLength)])
                guard isSafe(path) else { throw BackupError.badPath(path) }
                cursor += 13 + pathLength
                let target = folder.appending(path: path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: target.path, contents: nil)
                guard let handle = try? FileHandle(forWritingTo: target) else { throw BackupError.io("can't write \(path)") }
                written.append(path)
                current = (handle, Int64(size))
            }
        }

        var index: UInt64 = 0
        var pending = try nextSealed()
        guard pending != nil else { throw BackupError.damaged }
        while let sealed = pending {
            let following = try nextSealed()
            let isFinal = following == nil
            let opened: Data
            do {
                let box = try AES.GCM.SealedBox(combined: sealed)
                opened = try AES.GCM.open(box, using: key, authenticating: aad(header: header, index: index, final: isFinal))
            } catch {
                throw index == 0 && !isFinal ? BackupError.wrongPassphrase : (index == 0 ? BackupError.wrongPassphrase : BackupError.damaged)
            }
            plain.removeFirst(cursor)
            cursor = 0
            plain += opened
            try parse()
            index += 1
            pending = following
            progress?(Double(try input.offset()) / Double(max(1, fileSize)))
        }
        if let current { try? current.handle.close() }
        guard ended, current == nil, cursor == plain.count else { throw BackupError.damaged }
        return written
    }
}
#endif
