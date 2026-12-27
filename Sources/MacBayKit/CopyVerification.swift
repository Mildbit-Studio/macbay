import Darwin
import Foundation

/// A metadata snapshot of a file or directory tree, taken with `lstat`.
///
/// MacBay deletes one side of every move, so a successful `ditto` exit is not
/// enough: the snapshot shows that every entry reached the copy and that the
/// original did not change while it was being copied. File contents are not read.
struct TreeSnapshot: Equatable {
    enum Entry: Equatable {
        case directory
        case file(size: Int64, inode: UInt64, modifiedSeconds: Int, modifiedNanoseconds: Int)
        case link(target: String)
        case other(type: UInt16)

        /// Inodes and timestamps belong to one tree; only the rest carries over to a copy.
        func matchesCopy(_ copy: Entry) -> Bool {
            if case let .file(size, _, _, _) = self, case let .file(copySize, _, _, _) = copy {
                return size == copySize
            }
            return self == copy
        }
    }

    /// Entries keyed by path relative to the root, which is the empty string.
    private let entries: [String: Entry]

    init(of root: URL, fileManager: FileManager) throws {
        var entries: [String: Entry] = [:]
        var pending = [""]
        while let relative = pending.popLast() {
            let path = relative.isEmpty ? root.path : root.path + "/" + relative
            let entry = try Self.entry(atPath: path, fileManager: fileManager)
            entries[relative] = entry
            guard entry == .directory else { continue }
            for name in try fileManager.contentsOfDirectory(atPath: path)
            where !Self.isDisposableMetadata(name, in: path) {
                pending.append(relative.isEmpty ? name : relative + "/" + name)
            }
        }
        self.entries = entries
    }

    /// Relative path of an entry that is missing, extra, or different in the copy.
    func firstDifference(inCopy copy: TreeSnapshot) -> String? {
        firstDifference(from: copy) { $0.matchesCopy($1) }
    }

    /// Relative path of an entry that changed since this snapshot was taken.
    func firstChange(in later: TreeSnapshot) -> String? {
        firstDifference(from: later, matching: ==)
    }

    private func firstDifference(from other: TreeSnapshot, matching: (Entry, Entry) -> Bool) -> String? {
        for (path, entry) in entries {
            guard let counterpart = other.entries[path], matching(entry, counterpart) else { return path }
        }
        return other.entries.keys.first { entries[$0] == nil }
    }

    private static func entry(atPath path: String, fileManager: FileManager) throws -> Entry {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw MacBayError.unsupportedOperation(
                "Could not inspect \(path) while verifying the copy: \(String(cString: strerror(errno)))"
            )
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return .directory
        case S_IFREG:
            return .file(size: info.st_size, inode: info.st_ino,
                modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec)
        case S_IFLNK:
            return .link(target: try fileManager.destinationOfSymbolicLink(atPath: path))
        default:
            return .other(type: info.st_mode & S_IFMT)
        }
    }

    /// Finder rewrites `.DS_Store` at any time, and `ditto` folds AppleDouble
    /// `._` files into the metadata of the file they describe instead of copying them.
    private static func isDisposableMetadata(_ name: String, in directory: String) -> Bool {
        if name == ".DS_Store" { return true }
        guard name.hasPrefix("._"),
              let handle = FileHandle(forReadingAtPath: directory + "/" + name) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data([0x00, 0x05, 0x16, 0x07])
    }
}

/// Guards the original of one copy: capture it before copying, then check it
/// again right before anything is deleted.
struct CopyVerification {
    private let original: TreeSnapshot
    private let fileManager: FileManager

    init(original: URL, fileManager: FileManager) throws {
        self.original = try TreeSnapshot(of: original, fileManager: fileManager)
        self.fileManager = fileManager
    }

    func requireComplete(copy: URL) throws {
        let snapshot = try TreeSnapshot(of: copy, fileManager: fileManager)
        if let path = original.firstDifference(inCopy: snapshot) {
            throw MacBayError.unsupportedOperation(
                "The copy at \(copy.path) does not match the original\(Self.describe(path)). The original was not removed."
            )
        }
    }

    func requireUnchanged(
        original url: URL,
        advice: String = "It was not removed. Close any app using it, then try again."
    ) throws {
        let snapshot = try TreeSnapshot(of: url, fileManager: fileManager)
        if let path = original.firstChange(in: snapshot) {
            throw MacBayError.unsupportedOperation(
                "\(url.path) changed while it was being copied\(Self.describe(path)). "
                    + advice
            )
        }
    }

    private static func describe(_ path: String) -> String { path.isEmpty ? "" : " (\(path))" }
}

extension CopyVerification {
    /// Final check once the restored copy is already in place of the link.
    func requireUnchangedAfterRestore(original url: URL, restored: URL) throws {
        try requireUnchanged(original: url, advice: "Both copies were kept: the restored one at \(restored.path) "
            + "and the newer external one. Compare them before removing either.")
    }
}

/// The link state of a path that a restore is about to replace.
struct RestoreTarget {
    let url: URL
    /// Raw link destination, or nil when nothing existed at the path.
    let linkDestination: String?
    private let fileManager: FileManager

    init(_ url: URL, fileManager: FileManager) {
        self.url = url
        self.fileManager = fileManager
        linkDestination = try? fileManager.destinationOfSymbolicLink(atPath: url.path)
    }

    /// Removes the link only if it is still the one seen before the copy started.
    /// `unlink` cannot remove a directory, so data created here in the meantime survives.
    func removeLink() throws {
        let current = try? fileManager.destinationOfSymbolicLink(atPath: url.path)
        guard current == linkDestination, current != nil || !fileManager.fileExists(atPath: url.path) else {
            throw changedError
        }
        guard current != nil else { return }
        guard unlink(url.path) == 0 else {
            throw MacBayError.unsupportedOperation(
                "Could not remove the link at \(url.path): \(String(cString: strerror(errno))). The external copy was kept."
            )
        }
    }

    /// Puts the original link back unless something else now occupies the path.
    func reinstateLink() {
        guard let linkDestination, !fileManager.fileExists(atPath: url.path) else { return }
        try? fileManager.createSymbolicLink(atPath: url.path, withDestinationPath: linkDestination)
    }

    private var changedError: MacBayError {
        .unsupportedOperation(
            "\(url.path) changed while its data was being restored. Nothing there was replaced and the external copy was kept. "
                + "Inspect both with 'mb doctor' before trying again."
        )
    }
}
