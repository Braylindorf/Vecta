import CryptoKit
import Foundation
import VectaCore
import VectaIO

/// Atomic replacement addresses a directory entry, including when the file is new: two URLs that name the
/// same entry (case-insensitive volumes, symlinked folders) are the same destination.
nonisolated struct SaveDestination: Hashable, Sendable {
    let device: dev_t
    let directory: ino_t
    let name: String

    init?(_ url: URL) {
        let parent = url.deletingLastPathComponent()
        var metadata = stat()
        guard stat(parent.path, &metadata) == 0,
              let sensitive = try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                .volumeSupportsCaseSensitiveNames else { return nil }
        device = metadata.st_dev
        directory = metadata.st_ino
        let filename = url.lastPathComponent
        name = sensitive ? filename : filename.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
}

/// The native file actually read or installed by a session. Atomic replacements change the inode,
/// while in-place edits change size or the high-resolution modification/change timestamps.
nonisolated struct NativeFileVersion: Sendable, Equatable {
    let device: dev_t
    let inode: ino_t
    private let size: off_t
    private let linkCount: nlink_t
    private let modified, changed: timespec

    private var destination: SaveDestination?
    private var linkedContent: SHA256.Digest?

    init?(_ url: URL) {
        self.init(snapshotOf: url)
        destination = SaveDestination(url)
    }

    /// Capture just the approved entry before work is queued. Never follow a newly substituted symlink.
    init?(snapshotOf url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        linkCount = info.st_nlink
        modified = info.st_mtimespec
        changed = info.st_ctimespec
    }

    /// Two hard links share an inode but an atomic save replaces only the chosen name.
    func sharesDestination(with other: Self?) -> Bool {
        guard let destination, let other else { return false }
        return device == other.device && inode == other.inode && destination == other.destination
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size && lhs.linkCount == rhs.linkCount
            && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
            && lhs.changed.tv_sec == rhs.changed.tv_sec && lhs.changed.tv_nsec == rhs.changed.tv_nsec
    }

    static func read(_ url: URL) throws -> (ImportResult, Self) {
        var before = Self(url)
        let result = try DocumentIO.read(from: url)
        if let count = before?.linkCount, count > 1 {
            before?.linkedContent = try digest(url)
        }
        guard let before, before == Self(snapshotOf: url) else {
            throw IOError.unreadable("The file changed while it was opening. Try again.")
        }
        return (result, before)
    }

    /// Replacing a sibling link changes ctime on the original. Only accept that change if the
    /// original entry still points to the same file and its contents match the bytes we opened.
    private func stillMatches(_ url: URL) throws -> Bool {
        guard let current = Self(snapshotOf: url) else { return false }
        if current == self { return true }
        guard current.device == device, current.inode == inode, current.size == size,
              current.linkCount < linkCount, let linkedContent,
              try Self.digest(url) == linkedContent else { return false }
        return Self(snapshotOf: url) == current
    }

    private static func digest(_ url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try file.read(upToCount: 1 << 20), !block.isEmpty { hash.update(data: block) }
        return hash.finalize()
    }

    /// Encode before acquiring the coordinated write. Recheck immediately before replacement,
    /// after any queued saves or external edits that occurred while encoding.
    static func write(_ document: Document, to url: URL, replacing expected: Self?,
                      writer: (@Sendable (Document, URL) throws -> Void)?) throws -> Self {
        if let writer {
            return try install(at: url, replacing: expected) { try writer(document, $0) }
        }
        guard let bytes = try DocumentIO.data(for: document, format: .vecta).first else {
            throw IOError.writeFailed("There was nothing to save.")
        }
        return try install(bytes, at: url, replacing: expected)
    }

    static func install(_ data: Data, at url: URL, replacing expected: Self?) throws -> Self {
        try install(at: url, replacing: expected) { try data.write(to: $0, options: .withoutOverwriting) }
    }

    private static func moveNew(_ temporary: URL, to target: URL) throws {
        if renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            if code == EEXIST { throw Conflict() }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// Stage all bytes before validation. A new name must still be free at the actual rename.
    private static func install(at url: URL, replacing expected: Self?, stage: (URL) throws -> Void) throws -> Self {
        let folder = url.deletingLastPathComponent().appendingPathComponent(".vecta-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent(url.lastPathComponent)
        try stage(temporary)
        var error: NSError?
        var result: Result<Self, any Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { target in
            result = Result {
                if let expected {
                    guard try expected.stillMatches(target) else { throw Conflict() }
                    _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary)
                } else {
                    try moveNew(temporary, to: target)
                }
                guard let version = Self(target) else {
                    throw IOError.writeFailed("The saved file could not be verified.")
                }
                return version
            }
        }
        if let error { throw error }
        guard let result else { throw IOError.writeFailed("The file is unavailable.") }
        return try result.get()
    }

    struct Conflict: LocalizedError {
        var errorDescription: String? {
            "The file changed or was removed outside Vecta. Save your changes in a separate file, or use File ▸ Revert to load the version on disk."
        }
    }
}
