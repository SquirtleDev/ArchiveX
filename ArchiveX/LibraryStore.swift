import Foundation

/// On-device file library. Every picker import is first copied into
/// Documents/Inbox (visible in Files > On My iPhone > ArchiveX > Inbox).
/// Files the user keeps also live in Documents/ArchiveX/Library (visible
/// in the Files app, persists between launches, counts toward the app's
/// storage). Temporary imports live in Application Support/ArchiveX/Imports
/// and are swept when stale, as are stale Inbox copies.
///
/// Deletion policy: ArchiveX never rewrites or truncates an archive while it
/// is being extracted. Unlinking a file that is still open does not reclaim
/// space on iOS until the last handle closes, and most formats (ZIP central
/// directory, solid 7z/RAR, TAR+codec streams) need the whole source until
/// the end, so per-entry progressive deletion is not safe. When the user
/// enables "delete archive after extraction", the app's own copy is deleted
/// immediately after extraction succeeds and the output is verified.
enum LibraryStore {
    struct Item: Identifiable, Equatable {
        let url: URL
        let size: Int64
        let modified: Date
        var id: String { url.path }
        var name: String { url.lastPathComponent }
    }

    static func libraryDirectory() throws -> URL {
        let documents = try FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = documents.appendingPathComponent("ArchiveX/Library", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Documents/Inbox: landing spot for every file-picker import. Created
    /// at boot so it is always viewable in the app's data folder.
    static func inboxDirectory() throws -> URL {
        let documents = try FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = documents.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func importsDirectory() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = support.appendingPathComponent("ArchiveX/Imports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func items(in directory: URL) -> [Item] {
        let manager = FileManager.default
        let urls = (try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true else { return nil }
            return Item(url: url,
                        size: Int64(values.fileSize ?? 0),
                        modified: values.contentModificationDate ?? .distantPast)
        }.sorted { $0.modified > $1.modified }
    }

    static func totalBytes(in directory: URL) -> Int64 {
        items(in: directory).reduce(0) { $0 + $1.size }
    }

    /// True when the file is the app's own copy (Library or temporary
    /// Imports), i.e. safe for ArchiveX to delete. Originals in Files or
    /// other apps are never touched.
    static func isAppOwnedCopy(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        for directory in [try? libraryDirectory(), try? importsDirectory(), try? inboxDirectory()] {
            if let directory, path.hasPrefix(directory.standardizedFileURL.path + "/") {
                return true
            }
        }
        return false
    }

    static func isInLibrary(_ url: URL) -> Bool {
        guard let directory = try? libraryDirectory() else { return false }
        return url.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path + "/")
    }

    /// An extraction counts as verified when the output folder exists and
    /// contains at least one regular file.
    static func outputIsVerified(_ output: URL) -> Bool {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: output, includingPropertiesForKeys: [.isRegularFileKey]) else { return false }
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                return true
            }
        }
        return false
    }

    /// Delete the app's copy of an archive after a verified extraction.
    /// Returns true when a file was actually deleted.
    @discardableResult
    static func deleteArchiveAfterVerifiedExtraction(_ archive: URL, output: URL) -> Bool {
        guard isAppOwnedCopy(archive), outputIsVerified(output) else { return false }
        do {
            try FileManager.default.removeItem(at: archive)
            return true
        } catch {
            return false
        }
    }

    /// Remove stale temporary imports and ArchiveX temp files. Library files
    /// are never swept. Returns bytes reclaimed (best effort).
    @discardableResult
    static func sweepTemporaryFiles(olderThan age: TimeInterval = 24 * 60 * 60) -> Int64 {
        let manager = FileManager.default
        let cutoff = Date().addingTimeInterval(-age)
        var reclaimed: Int64 = 0
        func sweep(_ directory: URL, matching: (String) -> Bool) {
            let urls = (try? manager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
            for url in urls where matching(url.lastPathComponent) {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                guard let modified = values?.contentModificationDate, modified < cutoff else { continue }
                reclaimed += Int64(values?.fileSize ?? 0)
                try? manager.removeItem(at: url)
            }
        }
        if let imports = try? importsDirectory() {
            sweep(imports) { _ in true }
        }
        if let inbox = try? inboxDirectory() {
            sweep(inbox) { _ in true }
        }
        sweep(manager.temporaryDirectory) { $0.hasPrefix("ArchiveX-") }
        return reclaimed
    }
}
