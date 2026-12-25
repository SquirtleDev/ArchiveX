import Foundation
import CryptoKit

/// Inspect-only `.torrent` (BitTorrent metainfo, BEP 3) parser.
///
/// This reads metadata from a local file the user already has. It never
/// contacts a tracker or peer, never downloads pieces, and cannot seed.
/// The info hash is the SHA-1 of the *raw bencoded bytes* of the `info`
/// dictionary exactly as they appear in the file, per BEP 3 — the parsed
/// value is never re-encoded for hashing, so non-canonical key order in
/// the source file still hashes correctly.
///
/// BitTorrent v2-only torrents (BEP 52, no `pieces` string) are reported
/// as unsupported rather than guessed at; hybrid v1/v2 files parse via
/// their v1 fields.

struct TorrentInfo {
    let name: String
    let totalBytes: Int64
    let pieceLength: Int64
    let pieceCount: Int
    /// For a single-file torrent this is one entry named after the torrent.
    /// For a multi-file torrent each path is the file's path relative to
    /// the torrent root (the torrent `name` is not prefixed), joined
    /// with `/`.
    let files: [(path: String, bytes: Int64)]
    /// `announce` first, then `announce-list` tiers in order, de-duplicated.
    let trackers: [String]
    /// Lowercase hex SHA-1 of the raw `info` dictionary bytes.
    let infoHashHex: String
    let isPrivate: Bool
    let comment: String?
    let createdBy: String?
}

enum TorrentInspectorError: LocalizedError {
    case malformed(String)
    case missingField(String)
    case unsupported(String)
    case notAFile

    var errorDescription: String? {
        switch self {
        case .malformed(let detail): return "Invalid torrent file: \(detail)"
        case .missingField(let field): return "Torrent file is missing required field \"\(field)\"."
        case .unsupported(let detail): return "Unsupported torrent: \(detail)"
        case .notAFile: return "Torrent inspection only works on local files."
        }
    }
}

enum TorrentInspector {

    static func parse(file url: URL) throws -> TorrentInfo {
        guard url.isFileURL else { throw TorrentInspectorError.notAFile }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try parse(try Data(contentsOf: url))
    }

    static func parse(_ data: Data) throws -> TorrentInfo {
        var parser = BencodeParser(bytes: [UInt8](data))
        let root = try parser.parseRoot()
        guard case .dict(let rootPairs) = root.kind else {
            throw TorrentInspectorError.malformed("root value is not a dictionary")
        }
        guard let infoNode = value(forKey: "info", in: rootPairs) else {
            throw TorrentInspectorError.missingField("info")
        }
        guard case .dict(let infoPairs) = infoNode.kind else {
            throw TorrentInspectorError.malformed("\"info\" is not a dictionary")
        }

        // Hash the exact source bytes of the info dictionary.
        let rawInfo = Data(parser.bytes[infoNode.range])
        let infoHashHex = Insecure.SHA1.hash(data: rawInfo)
            .map { String(format: "%02x", $0) }
            .joined()

        guard let name = stringValue(forKeys: ["name.utf-8", "name"], in: infoPairs),
              !name.isEmpty else {
            throw TorrentInspectorError.missingField("info.name")
        }
        guard let pieceLength = intValue(forKey: "piece length", in: infoPairs) else {
            throw TorrentInspectorError.missingField("info.piece length")
        }
        guard pieceLength > 0 else {
            throw TorrentInspectorError.malformed("\"piece length\" must be positive")
        }
        guard let pieces = bytesValue(forKey: "pieces", in: infoPairs) else {
            throw TorrentInspectorError.unsupported(
                "no v1 \"pieces\" string (BitTorrent v2-only torrents are not inspected)")
        }
        guard pieces.count % 20 == 0 else {
            throw TorrentInspectorError.malformed(
                "\"pieces\" length \(pieces.count) is not a multiple of the 20-byte SHA-1 size")
        }
        let pieceCount = pieces.count / 20
        let isPrivate = (intValue(forKey: "private", in: infoPairs) ?? 0) == 1

        var files: [(path: String, bytes: Int64)] = []
        var totalBytes: Int64 = 0
        func addFile(path: String, bytes: Int64) throws {
            guard bytes >= 0 else {
                throw TorrentInspectorError.malformed("negative file length for \"\(path)\"")
            }
            let sum = totalBytes.addingReportingOverflow(bytes)
            guard !sum.overflow else {
                throw TorrentInspectorError.malformed("total size overflows 64-bit range")
            }
            totalBytes = sum.partialValue
            files.append((path: path, bytes: bytes))
        }

        if let length = intValue(forKey: "length", in: infoPairs) {
            // Single-file torrent.
            try addFile(path: name, bytes: length)
        } else if let filesNode = value(forKey: "files", in: infoPairs) {
            // Multi-file torrent.
            guard case .list(let entries) = filesNode.kind else {
                throw TorrentInspectorError.malformed("\"info.files\" is not a list")
            }
            guard !entries.isEmpty else {
                throw TorrentInspectorError.malformed("\"info.files\" is empty")
            }
            for entry in entries {
                guard case .dict(let entryPairs) = entry.kind else {
                    throw TorrentInspectorError.malformed("file entry is not a dictionary")
                }
                guard let length = intValue(forKey: "length", in: entryPairs) else {
                    throw TorrentInspectorError.missingField("info.files[].length")
                }
                guard let pathNode = value(forKeys: ["path.utf-8", "path"], in: entryPairs),
                      case .list(let components) = pathNode.kind, !components.isEmpty else {
                    throw TorrentInspectorError.missingField("info.files[].path")
                }
                var parts: [String] = []
                for component in components {
                    guard case .bytes(let raw) = component.kind else {
                        throw TorrentInspectorError.malformed("path component is not a string")
                    }
                    let part = String(decoding: raw, as: UTF8.self)
                    // Reject anything that could escape the torrent root if a
                    // caller later uses these paths on disk.
                    guard !part.isEmpty, part != ".", part != "..",
                          !part.contains("/"), !part.contains("\\"),
                          !part.contains("\0") else {
                        throw TorrentInspectorError.malformed("unsafe path component \"\(part)\"")
                    }
                    parts.append(part)
                }
                try addFile(path: parts.joined(separator: "/"), bytes: length)
            }
        } else {
            throw TorrentInspectorError.missingField("info.length / info.files")
        }

        // Trackers: announce, then announce-list (list of tiers, each a
        // list of URLs; a flat list of strings is tolerated).
        var trackers: [String] = []
        func addTracker(_ raw: String?) {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty, !trackers.contains(trimmed) else { return }
            trackers.append(trimmed)
        }
        addTracker(stringValue(forKey: "announce", in: rootPairs))
        if let listNode = value(forKey: "announce-list", in: rootPairs),
           case .list(let tiers) = listNode.kind {
            for tier in tiers {
                switch tier.kind {
                case .list(let urls):
                    for urlNode in urls {
                        if case .bytes(let raw) = urlNode.kind {
                            addTracker(String(decoding: raw, as: UTF8.self))
                        }
                    }
                case .bytes(let raw):
                    addTracker(String(decoding: raw, as: UTF8.self))
                default:
                    break
                }
            }
        }

        return TorrentInfo(
            name: name,
            totalBytes: totalBytes,
            pieceLength: pieceLength,
            pieceCount: pieceCount,
            files: files,
            trackers: trackers,
            infoHashHex: infoHashHex,
            isPrivate: isPrivate,
            comment: stringValue(forKeys: ["comment.utf-8", "comment"], in: rootPairs),
            createdBy: stringValue(forKey: "created by", in: rootPairs)
        )
    }

    /// Builds a magnet URI from already-inspected metadata. This only
    /// formats a string for display/copying; ArchiveX does not open it.
    static func magnetLink(for info: TorrentInfo) -> String {
        var link = "magnet:?xt=urn:btih:" + info.infoHashHex
        if let encodedName = percentEncode(info.name) {
            link += "&dn=" + encodedName
        }
        for tracker in info.trackers {
            if let encoded = percentEncode(tracker) {
                link += "&tr=" + encoded
            }
        }
        return link
    }

    private static func percentEncode(_ value: String) -> String? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    // MARK: - Dictionary lookup helpers

    private typealias Pairs = [(key: Data, value: BencodeNode)]

    private static func value(forKey key: String, in pairs: Pairs) -> BencodeNode? {
        value(forKeys: [key], in: pairs)
    }

    private static func value(forKeys keys: [String], in pairs: Pairs) -> BencodeNode? {
        for key in keys {
            let keyBytes = Data(key.utf8)
            if let match = pairs.first(where: { $0.key == keyBytes }) {
                return match.value
            }
        }
        return nil
    }

    private static func intValue(forKey key: String, in pairs: Pairs) -> Int64? {
        guard let node = value(forKey: key, in: pairs),
              case .integer(let number) = node.kind else { return nil }
        return number
    }

    private static func bytesValue(forKey key: String, in pairs: Pairs) -> Data? {
        guard let node = value(forKey: key, in: pairs),
              case .bytes(let raw) = node.kind else { return nil }
        return raw
    }

    private static func stringValue(forKey key: String, in pairs: Pairs) -> String? {
        stringValue(forKeys: [key], in: pairs)
    }

    private static func stringValue(forKeys keys: [String], in pairs: Pairs) -> String? {
        for key in keys {
            if let raw = bytesValue(forKey: key, in: pairs) {
                let text = String(decoding: raw, as: UTF8.self)
                if !text.isEmpty { return text }
            }
        }
        return nil
    }
}

// MARK: - Bencode parser (keeps the byte range of every value)

private struct BencodeNode {
    indirect enum Kind {
        case integer(Int64)
        case bytes(Data)
        case list([BencodeNode])
        case dict([(key: Data, value: BencodeNode)])
    }
    let kind: Kind
    /// Range of this value's raw bencoded bytes in the source data.
    let range: Range<Int>
}

private struct BencodeParser {
    let bytes: [UInt8]
    private var position = 0
    private var nodeCount = 0
    /// Guards against pathological nesting / element counts in a hostile file.
    private static let maxDepth = 64
    private static let maxNodes = 1_000_000

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func parseRoot() throws -> BencodeNode {
        guard !bytes.isEmpty else {
            throw TorrentInspectorError.malformed("file is empty")
        }
        let root = try parseValue(depth: 0)
        guard position == bytes.count else {
            throw TorrentInspectorError.malformed(
                "\(bytes.count - position) trailing byte(s) after the root value")
        }
        return root
    }

    private mutating func parseValue(depth: Int) throws -> BencodeNode {
        guard depth <= Self.maxDepth else {
            throw TorrentInspectorError.malformed("nesting deeper than \(Self.maxDepth) levels")
        }
        nodeCount += 1
        guard nodeCount <= Self.maxNodes else {
            throw TorrentInspectorError.malformed("more than \(Self.maxNodes) values")
        }
        guard position < bytes.count else {
            throw TorrentInspectorError.malformed("unexpected end of file")
        }
        let start = position
        switch bytes[position] {
        case UInt8(ascii: "i"):
            position += 1
            let number = try parseInteger(until: UInt8(ascii: "e"))
            return BencodeNode(kind: .integer(number), range: start..<position)
        case UInt8(ascii: "l"):
            position += 1
            var items: [BencodeNode] = []
            while true {
                guard position < bytes.count else {
                    throw TorrentInspectorError.malformed("unterminated list")
                }
                if bytes[position] == UInt8(ascii: "e") {
                    position += 1
                    break
                }
                items.append(try parseValue(depth: depth + 1))
            }
            return BencodeNode(kind: .list(items), range: start..<position)
        case UInt8(ascii: "d"):
            position += 1
            var pairs: [(key: Data, value: BencodeNode)] = []
            while true {
                guard position < bytes.count else {
                    throw TorrentInspectorError.malformed("unterminated dictionary")
                }
                if bytes[position] == UInt8(ascii: "e") {
                    position += 1
                    break
                }
                let keyNode = try parseValue(depth: depth + 1)
                guard case .bytes(let key) = keyNode.kind else {
                    throw TorrentInspectorError.malformed("dictionary key is not a string")
                }
                let value = try parseValue(depth: depth + 1)
                pairs.append((key: key, value: value))
            }
            return BencodeNode(kind: .dict(pairs), range: start..<position)
        case 48...57: // "0"..."9"
            let raw = try parseByteString()
            return BencodeNode(kind: .bytes(raw), range: start..<position)
        default:
            let byte = bytes[position]
            throw TorrentInspectorError.malformed(
                "unexpected byte 0x\(String(byte, radix: 16)) at offset \(position)")
        }
    }

    /// Parses the digits of an integer up to (and consuming) `terminator`.
    /// Rejects empty values, "-0", and leading zeros, per BEP 3.
    private mutating func parseInteger(until terminator: UInt8) throws -> Int64 {
        let start = position
        while position < bytes.count, bytes[position] != terminator {
            position += 1
        }
        guard position < bytes.count else {
            throw TorrentInspectorError.malformed("unterminated integer at offset \(start)")
        }
        let text = String(decoding: bytes[start..<position], as: UTF8.self)
        position += 1 // consume terminator
        let digits = text.hasPrefix("-") ? String(text.dropFirst()) : text
        guard !digits.isEmpty,
              digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              !(digits.count > 1 && digits.hasPrefix("0")),
              text != "-0",
              let value = Int64(text) else {
            throw TorrentInspectorError.malformed("invalid integer \"\(text)\" at offset \(start)")
        }
        return value
    }

    /// Parses `<length>:<bytes>` starting at the first length digit.
    private mutating func parseByteString() throws -> Data {
        let start = position
        while position < bytes.count, bytes[position] != UInt8(ascii: ":") {
            position += 1
        }
        guard position < bytes.count else {
            throw TorrentInspectorError.malformed("unterminated string length at offset \(start)")
        }
        let lengthText = String(decoding: bytes[start..<position], as: UTF8.self)
        position += 1 // consume ":"
        guard !lengthText.isEmpty,
              lengthText.allSatisfy({ $0.isASCII && $0.isNumber }),
              !(lengthText.count > 1 && lengthText.hasPrefix("0")),
              let length = Int(lengthText), length >= 0 else {
            throw TorrentInspectorError.malformed(
                "invalid string length \"\(lengthText)\" at offset \(start)")
        }
        guard length <= bytes.count - position else {
            throw TorrentInspectorError.malformed(
                "string of \(length) byte(s) at offset \(start) runs past end of file")
        }
        let raw = Data(bytes[position..<(position + length)])
        position += length
        return raw
    }
}
