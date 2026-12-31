import Foundation

/// Swift wrapper over the vendored UnRAR engine (ArchiveX/UnRAR, RARLAB
/// freeware license in UNRAR-LICENSE.txt). Handles RAR/RAR5, encrypted
/// headers and data, and split/multi-volume sets starting from part 1.
enum RarEngine {
    struct Entry: Identifiable, Sendable {
        let name: String
        let size: Int64
        let isDirectory: Bool
        let isEncrypted: Bool
        var id: String { name }
    }

    private final class ListBox {
        var entries: [Entry] = []
    }
    private final class ProgressBox {
        let handler: ArchiveProgressHandler?
        init(_ handler: ArchiveProgressHandler?) { self.handler = handler }
    }

    static func list(_ archive: URL, password: String?) throws -> [Entry] {
        let box = ListBox()
        var err = [CChar](repeating: 0, count: 512)
        let code = archive.path.withCString { path in
            withPassword(password) { pw in
                ax_rar_list(path, pw, Unmanaged.passUnretained(box).toOpaque(),
                            { ctx, name, size, isDir, isEnc in
                                guard let ctx, let name else { return }
                                let box = Unmanaged<ListBox>.fromOpaque(ctx).takeUnretainedValue()
                                box.entries.append(Entry(name: String(cString: name),
                                                         size: size,
                                                         isDirectory: isDir != 0,
                                                         isEncrypted: isEnc != 0))
                            }, &err, Int32(err.count))
            }
        }
        guard code == 0 else { throw ArchiveServiceError.operationFailed(message(err)) }
        return box.entries
    }

    static func extract(_ archive: URL, to destination: URL, password: String?,
                        progress: ArchiveProgressHandler? = nil) throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let box = ProgressBox(progress)
        var err = [CChar](repeating: 0, count: 512)
        let code = archive.path.withCString { path in
            destination.path.withCString { dest in
                withPassword(password) { pw in
                    ax_rar_extract(path, dest, pw,
                                   Unmanaged.passUnretained(box).toOpaque(),
                                   { ctx, name, done, total in
                                       guard let ctx else { return }
                                       let box = Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue()
                                       let label = name.map { String(cString: $0) } ?? ""
                                       let fraction = total > 0 ? min(1, Double(done) / Double(total)) : -1
                                       box.handler?(fraction, label.isEmpty ? "Extracting RAR" : "Extracting \(label)")
                                   }, &err, Int32(err.count))
                }
            }
        }
        guard code == 0 else { throw ArchiveServiceError.operationFailed(message(err)) }
        progress?(1, "Extracted")
    }

    static func extractEntry(_ archive: URL, entryName: String, to destFile: URL,
                             password: String?) throws {
        var err = [CChar](repeating: 0, count: 512)
        let code = archive.path.withCString { path in
            entryName.withCString { entry in
                destFile.path.withCString { dest in
                    withPassword(password) { pw in
                        ax_rar_extract_entry(path, entry, dest, pw, &err, Int32(err.count))
                    }
                }
            }
        }
        guard code == 0 else { throw ArchiveServiceError.operationFailed(message(err)) }
    }

    private static func withPassword<T>(_ password: String?,
                                        _ body: (UnsafePointer<CChar>?) -> T) -> T {
        if let password, !password.isEmpty {
            return password.withCString { body($0) }
        }
        return body(nil)
    }

    private static func message(_ err: [CChar]) -> String {
        let text = String(cString: err)
        return text.isEmpty ? "RAR operation failed." : text
    }
}
