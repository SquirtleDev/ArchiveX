import Foundation
import CryptoKit
import ZIPFoundation

/// Power Tools utilities: pure, on-device, testable helpers backing
/// PowerToolsView. No UI, no network. File hashing and overwriting stream in
/// fixed-size chunks so large Library files never load fully into memory.

enum PowerToolsError: LocalizedError, Equatable {
    case invalidJSON(String)
    case invalidBase64
    case invalidHex(String)
    case invalidInput(String)
    case invalidName(String)
    case collision(String)
    case notAppOwned(String)
    case notRegularFile(String)
    case invalidArchive(String)

    var errorDescription: String? {
        switch self {
        case .invalidJSON(let detail):
            return "That is not valid JSON: \(detail)"
        case .invalidBase64:
            return "That is not valid Base64 text."
        case .invalidHex(let detail):
            return "That is not valid hex: \(detail)"
        case .invalidInput(let detail), .invalidName(let detail),
             .collision(let detail), .notAppOwned(let detail),
             .notRegularFile(let detail), .invalidArchive(let detail):
            return detail
        }
    }
}

// MARK: - Text tools

enum TextTools {
    /// characters = grapheme clusters, words = whitespace-separated tokens,
    /// lines = newline-separated lines (a trailing newline does not add an
    /// empty line; empty text is 0 lines), bytes = UTF-8 byte count.
    static func stats(_ text: String) -> (characters: Int, words: Int, lines: Int, bytes: Int) {
        let words = text.split(whereSeparator: { $0.isWhitespace }).count
        let lines: Int
        if text.isEmpty {
            lines = 0
        } else {
            let normalized = normalizeNewlines(text)
            let newlines = normalized.filter { $0 == "\n" }.count
            lines = newlines + (normalized.hasSuffix("\n") ? 0 : 1)
        }
        return (text.count, words, lines, text.utf8.count)
    }

    /// Case-insensitive ascending sort (exact string breaks ties), so
    /// "apple" sorts before "Banana". Trailing newline is preserved.
    static func sortLines(_ text: String) -> String {
        transformLines(text) {
            $0.sorted { lhs, rhs in
                let order = lhs.localizedCaseInsensitiveCompare(rhs)
                return order == .orderedSame ? lhs < rhs : order == .orderedAscending
            }
        }
    }

    /// Removes exact duplicate lines, keeping the first occurrence and the
    /// original order of everything else.
    static func dedupeLines(_ text: String) -> String {
        transformLines(text) { lines in
            var seen = Set<String>()
            return lines.filter { seen.insert($0).inserted }
        }
    }

    static func reverseLines(_ text: String) -> String {
        transformLines(text) { Array($0.reversed()) }
    }

    /// Trims leading/trailing whitespace from every line. Blank lines and
    /// line count are preserved.
    static func trimLines(_ text: String) -> String {
        transformLines(text) { $0.map { $0.trimmingCharacters(in: .whitespaces) } }
    }

    private static func normalizeNewlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func transformLines(_ text: String, _ transform: ([String]) -> [String]) -> String {
        guard !text.isEmpty else { return text }
        let normalized = normalizeNewlines(text)
        let trailingNewline = normalized.hasSuffix("\n")
        var lines = normalized.components(separatedBy: "\n")
        if trailingNewline { lines.removeLast() }
        let result = transform(lines).joined(separator: "\n")
        return trailingNewline ? result + "\n" : result
    }

    // MARK: JSON

    /// Pretty-printed with sorted keys and two-space indent. Top-level
    /// fragments (a bare number/string/bool/null) are accepted.
    static func prettyJSON(_ text: String) throws -> String {
        try serializeJSON(parseJSON(text), pretty: true)
    }

    /// Single-line JSON with sorted keys.
    static func minifyJSON(_ text: String) throws -> String {
        try serializeJSON(parseJSON(text), pretty: false)
    }

    private static func parseJSON(_ text: String) throws -> Any {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PowerToolsError.invalidJSON("the input is empty.") }
        do {
            return try JSONSerialization.jsonObject(with: Data(trimmed.utf8),
                                                    options: [.fragmentsAllowed])
        } catch {
            throw PowerToolsError.invalidJSON(error.localizedDescription)
        }
    }

    private static func serializeJSON(_ object: Any, pretty: Bool) throws -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        do {
            if object is [Any] || object is [String: Any] {
                let data = try JSONSerialization.data(withJSONObject: object, options: options)
                return String(decoding: data, as: UTF8.self)
            }
            // Top-level fragment: serialize wrapped, then unwrap. A scalar
            // pretty-prints identically to its compact form.
            let data = try JSONSerialization.data(withJSONObject: [object],
                                                  options: [.withoutEscapingSlashes])
            var wrapped = String(decoding: data, as: UTF8.self)
            wrapped.removeFirst()
            wrapped.removeLast()
            return wrapped
        } catch {
            throw PowerToolsError.invalidJSON(error.localizedDescription)
        }
    }

    // MARK: URL coding

    /// Strict percent-encoding: only RFC 3986 unreserved characters
    /// (A-Z a-z 0-9 - . _ ~) pass through; space becomes %20.
    static func urlEncode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    /// Percent-decodes, treating "+" as a space (form convention; urlEncode
    /// emits %2B for a literal plus, so round-trips are exact). Invalid
    /// percent sequences return the input unchanged.
    static func urlDecode(_ text: String) -> String {
        text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? text
    }

    // MARK: ROT13

    static func rot13(_ text: String) -> String {
        String(text.map { character -> Character in
            guard let value = character.asciiValue else { return character }
            switch value {
            case 65...90: return Character(UnicodeScalar(65 + (value - 65 + 13) % 26))
            case 97...122: return Character(UnicodeScalar(97 + (value - 97 + 13) % 26))
            default: return character
            }
        })
    }

    // MARK: Base64

    static func base64Encode(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
    }

    /// Whitespace is ignored and missing padding is tolerated; any other
    /// invalid character, or a payload that is not valid UTF-8, throws.
    static func base64Decode(_ text: String) throws -> String {
        let compact = text.filter { !$0.isWhitespace }
        guard !compact.isEmpty else { return "" }
        let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard compact.allSatisfy(alphabet.contains) else { throw PowerToolsError.invalidBase64 }
        var padded = compact
        let remainder = padded.count % 4
        if remainder == 1 { throw PowerToolsError.invalidBase64 }
        if remainder > 0 { padded += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: padded),
              let decoded = String(data: data, encoding: .utf8) else {
            throw PowerToolsError.invalidBase64
        }
        return decoded
    }

    // MARK: Hex

    /// Lowercase hex of the UTF-8 bytes.
    static func hexEncode(_ text: String) -> String {
        text.utf8.map { String(format: "%02x", $0) }.joined()
    }

    /// Accepts whitespace and an optional 0x prefix. Odd length, non-hex
    /// characters, or non-UTF-8 payloads throw.
    static func hexDecode(_ text: String) throws -> String {
        var compact = text.filter { !$0.isWhitespace }
        if compact.hasPrefix("0x") || compact.hasPrefix("0X") { compact.removeFirst(2) }
        guard !compact.isEmpty else { return "" }
        guard compact.count % 2 == 0 else {
            throw PowerToolsError.invalidHex("hex text must have an even number of digits.")
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(compact.count / 2)
        var index = compact.startIndex
        while index < compact.endIndex {
            let next = compact.index(index, offsetBy: 2)
            guard let byte = UInt8(compact[index..<next], radix: 16) else {
                throw PowerToolsError.invalidHex("\"\(compact[index..<next])\" is not a hex byte.")
            }
            bytes.append(byte)
            index = next
        }
        guard let decoded = String(bytes: bytes, encoding: .utf8) else {
            throw PowerToolsError.invalidHex("the decoded bytes are not valid UTF-8 text.")
        }
        return decoded
    }

    // MARK: Morse

    private static let morseTable: [Character: String] = [
        "A": ".-", "B": "-...", "C": "-.-.", "D": "-..", "E": ".", "F": "..-.",
        "G": "--.", "H": "....", "I": "..", "J": ".---", "K": "-.-", "L": ".-..",
        "M": "--", "N": "-.", "O": "---", "P": ".--.", "Q": "--.-", "R": ".-.",
        "S": "...", "T": "-", "U": "..-", "V": "...-", "W": ".--", "X": "-..-",
        "Y": "-.--", "Z": "--..",
        "0": "-----", "1": ".----", "2": "..---", "3": "...--", "4": "....-",
        "5": ".....", "6": "-....", "7": "--...", "8": "---..", "9": "----.",
        ".": ".-.-.-", ",": "--..--", "?": "..--..", "'": ".----.", "!": "-.-.--",
        "/": "-..-.", "(": "-.--.", ")": "-.--.-", "&": ".-...", ":": "---...",
        ";": "-.-.-.", "=": "-...-", "+": ".-.-.", "-": "-....-", "_": "..--.-",
        "\"": ".-..-.", "$": "...-..-", "@": ".--.-."
    ]

    /// Letters separated by single spaces, words by " / ". Characters with
    /// no Morse code are skipped.
    static func morseEncode(_ text: String) -> String {
        text.uppercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map { word in word.compactMap { morseTable[$0] }.joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
    }

    /// Decodes to uppercase. "/" separates words; unknown codes become "?".
    static func morseDecode(_ text: String) -> String {
        let reverse = Dictionary(uniqueKeysWithValues: morseTable.map { ($0.value, $0.key) })
        return text.split(separator: "/")
            .map { word in
                String(word.split(whereSeparator: { $0.isWhitespace })
                    .map { reverse[String($0)] ?? "?" })
            }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // MARK: Slug

    /// "Héllo, Wörld & Friends!" -> "hello-world-and-friends". Diacritics are
    /// folded, "&" becomes "and", apostrophes vanish ("don't" -> "dont"),
    /// every other run of non [a-z0-9] becomes one hyphen, and leading or
    /// trailing hyphens are dropped. May return "" for symbol-only input.
    static func slugify(_ text: String) -> String {
        var prepared = text
        for (source, replacement) in [("ß", "ss"), ("æ", "ae"), ("Æ", "ae"),
                                      ("ø", "o"), ("Ø", "o"), ("đ", "d"), ("Đ", "d"),
                                      ("ł", "l"), ("Ł", "l"), ("þ", "th"), ("Þ", "th"),
                                      ("&", " and "), ("'", ""), ("\u{2019}", "")] {
            prepared = prepared.replacingOccurrences(of: source, with: replacement)
        }
        let folded = prepared
            .folding(options: [.diacriticInsensitive, .caseInsensitive],
                     locale: Locale(identifier: "en_US"))
            .lowercased()
        var slug = ""
        var pendingHyphen = false
        for character in folded {
            if character.isASCII, character.isLetter || character.isNumber {
                if pendingHyphen, !slug.isEmpty { slug.append("-") }
                pendingHyphen = false
                slug.append(character)
            } else {
                pendingHyphen = true
            }
        }
        return slug
    }
}

// MARK: - Passwords

enum PasswordTools {
    private static let lowercase = Array("abcdefghijklmnopqrstuvwxyz")
    private static let uppercase = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let digits = Array("0123456789")
    /// Quotes, backslash and backtick are excluded so generated passwords
    /// paste cleanly into shells, JSON and config files.
    private static let symbols = Array("!@#$%^&*()-_=+[]{}<>?~")

    /// Cryptographically secure generation via SystemRandomNumberGenerator
    /// (the system CSPRNG on Apple platforms). When the length allows, at
    /// least one character from every enabled class is guaranteed, then the
    /// result is shuffled so guaranteed characters are not in fixed spots.
    /// Length is clamped to 1...1024; a non-positive length returns "".
    static func generate(length: Int, symbols includeSymbols: Bool) -> String {
        guard length > 0 else { return "" }
        let target = min(length, 1024)
        var classes = [lowercase, uppercase, digits]
        if includeSymbols { classes.append(symbols) }
        let pool = classes.flatMap { $0 }
        var generator = SystemRandomNumberGenerator()
        var characters: [Character] = []
        if target >= classes.count {
            for characterClass in classes {
                characters.append(characterClass[Int.random(in: 0..<characterClass.count,
                                                             using: &generator)])
            }
        }
        while characters.count < target {
            characters.append(pool[Int.random(in: 0..<pool.count, using: &generator)])
        }
        characters.shuffle(using: &generator)
        return String(characters)
    }

    /// score is 0...4 (for a 4-step strength meter), label is a plain word,
    /// entropyBits is the pool-size estimate length * log2(pool) minus
    /// penalties for repeated-character runs, ascending/descending
    /// sequences, and known-common passwords. It is an estimate for
    /// guidance, not a crack-time guarantee.
    static func strength(_ password: String) -> (score: Int, label: String, entropyBits: Double) {
        guard !password.isEmpty else { return (0, "Empty", 0) }
        var pool = 0
        if password.contains(where: { $0.isLowercase }) { pool += 26 }
        if password.contains(where: { $0.isUppercase }) { pool += 26 }
        if password.contains(where: { $0.isNumber }) { pool += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber && !$0.isWhitespace }) { pool += 33 }
        if password.contains(where: { $0.isWhitespace }) { pool += 1 }
        if password.contains(where: { !$0.isASCII }) { pool += 64 }
        pool = max(pool, 2)

        var entropy = Double(password.count) * log2(Double(pool))
        let scalars = Array(password.unicodeScalars.map(\.value))
        // Repeated-character runs: "aaa" and longer.
        var runLength = 1
        for index in 1..<scalars.count {
            if scalars[index] == scalars[index - 1] {
                runLength += 1
            } else {
                if runLength >= 3 { entropy -= Double(runLength - 2) * 4 }
                runLength = 1
            }
        }
        if runLength >= 3 { entropy -= Double(runLength - 2) * 4 }
        // Ascending/descending sequences: "abc", "321", and longer.
        var sequenceLength = 1
        var direction: Int32 = 0
        for index in 1..<scalars.count {
            let step = Int32(scalars[index]) - Int32(scalars[index - 1])
            if (step == 1 || step == -1), step == direction || direction == 0 {
                sequenceLength += 1
                direction = step
            } else {
                if sequenceLength >= 3 { entropy -= Double(sequenceLength - 2) * 4 }
                sequenceLength = (step == 1 || step == -1) ? 2 : 1
                direction = (step == 1 || step == -1) ? step : 0
            }
        }
        if sequenceLength >= 3 { entropy -= Double(sequenceLength - 2) * 4 }

        let lowered = password.lowercased()
        let common = ["password", "123456", "qwerty", "letmein", "admin",
                      "welcome", "monkey", "dragon", "iloveyou", "sunshine",
                      "football", "charlie", "shadow", "superman", "trustno1"]
        if common.contains(where: { lowered.contains($0) }) {
            entropy = min(entropy, 12)
        }
        entropy = max(0, entropy)

        switch entropy {
        case ..<28: return (0, "Very weak", entropy)
        case ..<45: return (1, "Weak", entropy)
        case ..<65: return (2, "Fair", entropy)
        case ..<90: return (3, "Strong", entropy)
        default: return (4, "Very strong", entropy)
        }
    }
}

// MARK: - Bytes

enum ByteTools {
    /// Decimal (1000-based) human size matching Files/Finder: "0 B",
    /// "512 B", "1.5 KB", "2 GB". One decimal place, trailing ".0" dropped.
    static func human(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 B" }
        let sign = bytes < 0 ? "-" : ""
        var value = Double(bytes.magnitude)
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        var unitIndex = 0
        while value >= 999.95, unitIndex < units.count - 1 {
            value /= 1000
            unitIndex += 1
        }
        if unitIndex == 0 { return "\(sign)\(bytes.magnitude) B" }
        var formatted = String(format: "%.1f", value)
        if formatted.hasSuffix(".0") { formatted.removeLast(2) }
        return "\(sign)\(formatted) \(units[unitIndex])"
    }

    /// Parses "512", "1.5 GB", "2KiB", "10 MB", "1,024 KB". KB/MB/... are
    /// 1000-based, KiB/MiB/... are 1024-based, bare K/M/G/T are 1000-based.
    /// Returns nil for empty, negative, malformed or overflowing input.
    static func parseSize(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var numberPart = ""
        var unitPart = ""
        for character in trimmed {
            if unitPart.isEmpty, character.isNumber || character == "." || character == "," {
                numberPart.append(character)
            } else if character.isWhitespace, unitPart.isEmpty {
                continue
            } else if character.isLetter {
                unitPart.append(character)
            } else {
                return nil
            }
        }
        guard let value = Double(numberPart.replacingOccurrences(of: ",", with: "")),
              value >= 0 else { return nil }
        let multipliers: [String: Double] = [
            "": 1, "b": 1,
            "k": 1_000, "kb": 1_000, "kib": 1_024,
            "m": 1_000_000, "mb": 1_000_000, "mib": 1_048_576,
            "g": 1_000_000_000, "gb": 1_000_000_000, "gib": 1_073_741_824,
            "t": 1_000_000_000_000, "tb": 1_000_000_000_000, "tib": 1_099_511_627_776,
            "p": 1_000_000_000_000_000, "pb": 1_000_000_000_000_000,
            "pib": 1_125_899_906_842_624
        ]
        guard let multiplier = multipliers[unitPart.lowercased()] else { return nil }
        let result = (value * multiplier).rounded()
        guard result <= Double(Int64.max) else { return nil }
        return Int64(result)
    }
}

// MARK: - Unix time

enum TimeTools {
    /// ISO 8601 in UTC, e.g. "2026-12-23T09:03:40Z". Fractional seconds are
    /// shown only when the timestamp has them.
    static func unixToDateString(_ timestamp: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = timestamp.truncatingRemainder(dividingBy: 1) == 0
            ? [.withInternetDateTime]
            : [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    static func unixToDate(_ timestamp: Double) -> Date {
        Date(timeIntervalSince1970: timestamp)
    }

    /// Whole seconds since 1970-01-01T00:00:00Z.
    static func dateToUnix(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970.rounded(.down))
    }

    /// Parses ISO 8601 (with or without fractional seconds/offset),
    /// "yyyy-MM-dd HH:mm:ss" or "yyyy-MM-dd" (both read as UTC).
    /// Returns nil when nothing matches.
    static func dateToUnix(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in
            [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            iso.formatOptions = options
            if let date = iso.date(from: trimmed) { return dateToUnix(date) }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return dateToUnix(date) }
        }
        return nil
    }
}

// MARK: - Streaming SHA-256 (shared)

private enum StreamingSHA256 {
    /// Lowercase hex SHA-256, read in 1 MiB chunks.
    static func hexDigest(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Checksum manifest

enum ChecksumManifest {
    struct Entry: Equatable, Sendable {
        let hash: String
        let name: String
    }

    /// Standard sha256sum format, one "<sha256>  <file name>" line per file
    /// (two spaces, plain file name only), in input order, trailing newline.
    /// Hashing streams; the first unreadable file throws.
    static func make(for urls: [URL]) throws -> String {
        var lines: [String] = []
        lines.reserveCapacity(urls.count)
        for url in urls {
            lines.append("\(try StreamingSHA256.hexDigest(of: url))  \(url.lastPathComponent)")
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// Parses sha256sum lines ("hash  name", "hash *name" binary marker,
    /// single-space too) and BSD lines ("SHA256 (name) = hash"). Blank
    /// lines, "#" comments and malformed lines are skipped; hashes are
    /// lowercased and must be 64 hex characters. Names may contain spaces.
    static func parse(_ manifest: String) -> [Entry] {
        var entries: [Entry] = []
        for rawLine in manifest.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("SHA256 ("), let close = line.range(of: ") = ") {
                let name = String(line[line.index(line.startIndex, offsetBy: 8)..<close.lowerBound])
                let hash = String(line[close.upperBound...]).lowercased()
                if isSHA256Hex(hash), !name.isEmpty {
                    entries.append(Entry(hash: hash, name: name))
                }
                continue
            }
            guard let split = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let hash = String(line[..<split]).lowercased()
            var name = String(line[split...]).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            guard isSHA256Hex(hash), !name.isEmpty else { continue }
            entries.append(Entry(hash: hash, name: name))
        }
        return entries
    }

    private static func isSHA256Hex(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit }
    }

    /// Verifies every parsed entry against files inside `directory`
    /// (subpaths like "sub/file.txt" are allowed; absolute paths and ".."
    /// components are refused). Never throws: each entry reports ok plus a
    /// human-readable detail ("OK", "Missing", "Hash mismatch …", …).
    static func verify(manifest: String, in directory: URL) -> [(name: String, ok: Bool, detail: String)] {
        parse(manifest).map { entry in
            let components = entry.name.split(separator: "/").map(String.init)
            if entry.name.hasPrefix("/") || entry.name.hasPrefix("\\")
                || components.contains("..") || components.isEmpty {
                return (entry.name, false, "Unsafe path in manifest — refused.")
            }
            let url = components.reduce(directory) { $0.appendingPathComponent($1) }
            guard FileManager.default.fileExists(atPath: url.path) else {
                return (entry.name, false, "Missing from the folder.")
            }
            do {
                let actual = try StreamingSHA256.hexDigest(of: url)
                if actual == entry.hash {
                    return (entry.name, true, "OK")
                }
                return (entry.name, false,
                        "Hash mismatch — expected \(entry.hash.prefix(12))…, got \(actual.prefix(12))…")
            } catch {
                return (entry.name, false, "Could not read file: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Batch rename

enum BatchRename {
    struct Plan: Equatable, Sendable {
        let source: URL
        let newName: String
    }

    /// Builds a rename plan. Order of operations per file: find/replace in
    /// the base name (extension untouched; empty find = no replacement),
    /// then prefix + base + suffix, then optional numbering appended as
    /// "-001", "-002", … starting at `start`, then the original extension.
    /// "/" and ":" in the result become "-". Files whose name would not
    /// change are omitted, so an empty plan means "nothing to do".
    static func plan(files: [URL], prefix: String, suffix: String,
                     find: String, replace: String,
                     numbered: Bool, start: Int) -> [Plan] {
        files.enumerated().compactMap { offset, url in
            let ext = url.pathExtension
            var base = url.deletingPathExtension().lastPathComponent
            if !find.isEmpty {
                base = base.replacingOccurrences(of: find, with: replace)
            }
            base = prefix + base + suffix
            if numbered {
                base += "-" + String(format: "%03d", start + offset)
            }
            base = base.replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespaces)
            if base.isEmpty || base == "." || base == ".." { base = "file" }
            let newName = ext.isEmpty ? base : base + "." + ext
            guard newName != url.lastPathComponent else { return nil }
            return Plan(source: url, newName: newName)
        }
    }

    /// Applies a plan in the same folders. Never overwrites: every
    /// destination is preflight-checked (duplicate destinations, an
    /// existing file, a destination that is another plan entry's source,
    /// or an invalid name) and any problem throws before anything moves.
    /// A mid-apply failure rolls back the renames already done.
    /// Returns the destination URLs in plan order.
    @discardableResult
    static func apply(_ plans: [Plan]) throws -> [URL] {
        let manager = FileManager.default
        var destinations: [URL] = []
        var seenDestinations = Set<String>()
        let sourcePaths = Set(plans.map { $0.source.standardizedFileURL.path.lowercased() })
        for plan in plans {
            guard !plan.newName.isEmpty, plan.newName != ".", plan.newName != "..",
                  !plan.newName.contains("/"), !plan.newName.contains(":") else {
                throw PowerToolsError.invalidName("\"\(plan.newName)\" is not a valid file name.")
            }
            guard manager.fileExists(atPath: plan.source.path) else {
                throw PowerToolsError.invalidInput("\(plan.source.lastPathComponent) no longer exists.")
            }
            let destination = plan.source.deletingLastPathComponent()
                .appendingPathComponent(plan.newName)
            let destinationKey = destination.standardizedFileURL.path.lowercased()
            let sourceKey = plan.source.standardizedFileURL.path.lowercased()
            guard seenDestinations.insert(destinationKey).inserted else {
                throw PowerToolsError.collision("Two files would be renamed to \(plan.newName). Nothing was renamed.")
            }
            if destinationKey != sourceKey, sourcePaths.contains(destinationKey) {
                throw PowerToolsError.collision("\(plan.newName) is another file in this rename batch. Nothing was renamed.")
            }
            if destinationKey != sourceKey, manager.fileExists(atPath: destination.path) {
                throw PowerToolsError.collision("\(plan.newName) already exists. Nothing was renamed.")
            }
            destinations.append(destination)
        }
        var moved: [(from: URL, to: URL)] = []
        do {
            for (plan, destination) in zip(plans, destinations)
            where destination.standardizedFileURL.path != plan.source.standardizedFileURL.path {
                try manager.moveItem(at: plan.source, to: destination)
                moved.append((plan.source, destination))
            }
        } catch {
            for move in moved.reversed()
            where manager.fileExists(atPath: move.to.path)
                && !manager.fileExists(atPath: move.from.path) {
                try? manager.moveItem(at: move.to, to: move.from)
            }
            throw error
        }
        return destinations
    }
}

// MARK: - Duplicate finder

enum DuplicateFinder {
    struct Group: Equatable, Sendable {
        let size: Int64
        let hash: String
        let files: [URL]
    }

    /// Groups identical regular files: first by byte size, then by streamed
    /// SHA-256 within each size group (so unique-sized files are never
    /// hashed). The same URL passed twice counts once; unreadable files and
    /// non-regular files are skipped. Groups sort by size descending, files
    /// within a group by path.
    static func find(in urls: [URL]) -> [Group] {
        var seenPaths = Set<String>()
        var bySize: [Int64: [URL]] = [:]
        for url in urls {
            guard seenPaths.insert(url.standardizedFileURL.path).inserted,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize else { continue }
            bySize[Int64(size), default: []].append(url)
        }
        var groups: [Group] = []
        for (size, candidates) in bySize where candidates.count > 1 {
            var byHash: [String: [URL]] = [:]
            for url in candidates {
                guard let hash = try? StreamingSHA256.hexDigest(of: url) else { continue }
                byHash[hash, default: []].append(url)
            }
            for (hash, files) in byHash where files.count > 1 {
                groups.append(Group(size: size, hash: hash,
                                    files: files.sorted { $0.path < $1.path }))
            }
        }
        return groups.sorted { ($0.size, $1.hash) > ($1.size, $0.hash) }
    }
}

// MARK: - Storage analyzer

enum StorageAnalyzer {
    struct Bucket: Equatable, Sendable {
        let name: String
        let bytes: Int64
        let count: Int
    }

    /// Buckets by lowercase extension ("zip", "mp4", …; "(no extension)"
    /// when there is none), largest first, name breaks ties.
    static func byExtension(_ items: [LibraryStore.Item]) -> [Bucket] {
        buckets(items) { item in
            let ext = item.url.pathExtension.lowercased()
            return ext.isEmpty ? "(no extension)" : ext
        }
    }

    /// Buckets by category(forExtension:), largest first, name breaks ties.
    static func byCategory(_ items: [LibraryStore.Item]) -> [Bucket] {
        buckets(items) { category(forExtension: $0.url.pathExtension) }
    }

    private static func buckets(_ items: [LibraryStore.Item],
                                key: (LibraryStore.Item) -> String) -> [Bucket] {
        var totals: [String: (bytes: Int64, count: Int)] = [:]
        for item in items {
            let name = key(item)
            var entry = totals[name] ?? (0, 0)
            entry.bytes += item.size
            entry.count += 1
            totals[name] = entry
        }
        return totals
            .map { Bucket(name: $0.key, bytes: $0.value.bytes, count: $0.value.count) }
            .sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
    }

    /// Category for an extension with or without a leading dot, any case.
    /// Unknown or empty extensions are "Other".
    static func category(forExtension ext: String) -> String {
        var normalized = ext.lowercased()
        while normalized.hasPrefix(".") { normalized.removeFirst() }
        switch normalized {
        case "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "txz", "zst",
             "tzst", "lz4", "br", "lzma", "cab", "arj", "lzh", "ace", "zoo",
             "jar", "war", "ear", "epub", "cbz", "cbr", "cb7", "cbt":
            return "Archives"
        case "iso", "dmg", "img", "vmdk", "vdi", "qcow2", "cue", "ccd", "nrg", "toast":
            return "Disc images"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp",
             "tiff", "tif", "svg", "ico", "avif", "psd", "raw", "dng":
            return "Images"
        case "mp4", "mov", "mkv", "avi", "webm", "m4v", "mpg", "mpeg",
             "wmv", "flv", "3gp", "ts", "m2ts", "ogv":
            return "Media"
        case "mp3", "wav", "flac", "aac", "ogg", "oga", "m4a", "opus",
             "aiff", "aif", "mid", "midi", "wma", "ape", "alac":
            return "Media"
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt",
             "md", "markdown", "rtf", "odt", "ods", "odp", "pages", "numbers",
             "key", "csv", "tsv", "log", "tex":
            return "Documents"
        case "swift", "kt", "kts", "java", "c", "h", "cpp", "cxx", "hpp",
             "cs", "js", "mjs", "tsx", "jsx", "py", "rb", "go", "rs",
             "php", "html", "htm", "css", "scss", "sh", "bash", "zsh", "pl",
             "lua", "r", "sql", "json", "xml", "yml", "yaml", "toml", "ini",
             "plist", "gradle", "cmake":
            return "Code & data"
        case "rom", "nes", "smc", "sfc", "gb", "gbc", "gba", "nds", "3ds",
             "n64", "z64", "v64", "gen", "smd", "sms", "gg", "pce", "ws",
             "wsc", "ngp", "ngc", "a26", "a78", "lnx", "jag", "vb", "min",
             "wbfs", "xci", "nsp", "wad", "cia", "gcm", "gcz", "rvz", "nkit":
            return "Games & ROMs"
        case "ipa", "apk", "app", "exe", "msi", "deb", "rpm", "pkg",
             "appimage", "flatpak", "snap", "xapk", "apks", "aab":
            return "Apps & packages"
        default:
            return "Other"
        }
    }
}

// MARK: - ZIP safety scan

enum ZipSafety {
    struct Report: Equatable, Sendable {
        let entries: Int
        let compressed: Int64
        let uncompressed: Int64
        /// uncompressed / compressed; 0 when compressed is 0.
        let ratio: Double
        let warnings: [String]
        let names: [String]
    }

    /// Entry count above which an archive is flagged as unusually large.
    static let hugeEntryCount = 10_000
    /// Compression ratio above which an archive smells like a zip bomb.
    static let suspiciousRatio = 100.0

    private static let executableExtensions: Set<String> = [
        "exe", "com", "bat", "cmd", "scr", "msi", "dll", "sys", "ps1", "psm1",
        "vbs", "vbe", "js", "jse", "wsf", "wsh", "hta", "jar", "class", "sh",
        "bash", "zsh", "command", "app", "dmg", "pkg", "deb", "rpm", "elf",
        "apk", "ipa", "scpt", "workflow", "action", "cpl", "inf", "reg", "lnk"
    ]

    /// Reads only the central directory via ZIPFoundation — nothing is
    /// extracted. Flags path-traversal ("../") and absolute entry names,
    /// overall or per-entry compression ratio over 100×, more than 10,000
    /// entries, duplicate names (case-insensitive), executable/installer
    /// payloads, symlink entries and multi-gigabyte uncompressed totals.
    /// Warnings are aggregated per problem type with example names.
    /// Throws PowerToolsError.invalidArchive when the file is not a
    /// readable ZIP-family archive.
    static func scan(_ url: URL) throws -> Report {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw PowerToolsError.invalidArchive(
                "\(url.lastPathComponent) is not a readable ZIP archive: \(error.localizedDescription)")
        }
        var names: [String] = []
        var compressed: Int64 = 0
        var uncompressed: Int64 = 0
        var traversal: [String] = []
        var absolute: [String] = []
        var executables: [String] = []
        var symlinks: [String] = []
        var hotEntries: [String] = []
        var seenNames = Set<String>()
        var duplicateNames = Set<String>()
        for entry in archive {
            let path = entry.path
            names.append(path)
            compressed = saturatingAdd(compressed, Int64(clamping: entry.compressedSize))
            uncompressed = saturatingAdd(uncompressed, Int64(clamping: entry.uncompressedSize))
            let components = path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
            if components.contains("..") { traversal.append(path) }
            if path.hasPrefix("/") || path.hasPrefix("\\")
                || (path.count >= 2 && path.dropFirst().first == ":") {
                absolute.append(path)
            }
            if !seenNames.insert(path.lowercased()).inserted {
                duplicateNames.insert(path)
            }
            let ext = (path as NSString).pathExtension.lowercased()
            if entry.type != .directory, executableExtensions.contains(ext) {
                executables.append(path)
            }
            if entry.type == .symlink { symlinks.append(path) }
            if entry.compressedSize > 0,
               Double(entry.uncompressedSize) / Double(entry.compressedSize) > suspiciousRatio,
               entry.uncompressedSize > 1_048_576 {
                hotEntries.append(path)
            }
        }
        let ratio = compressed > 0 ? Double(uncompressed) / Double(compressed) : 0
        var warnings: [String] = []
        func warn(_ label: String, _ examples: [String]) {
            guard !examples.isEmpty else { return }
            let shown = examples.prefix(3).joined(separator: ", ")
            let extra = examples.count > 3 ? " and \(examples.count - 3) more" : ""
            warnings.append("\(label): \(examples.count) entr\(examples.count == 1 ? "y" : "ies") (\(shown)\(extra))")
        }
        warn("Path traversal name (../) — extraction could write outside the destination", traversal)
        warn("Absolute path name", absolute)
        warn("Duplicate entry name", duplicateNames.sorted())
        warn("Executable or installer payload", executables)
        warn("Symlink entry", symlinks)
        warn("Entry expands over 100× (zip-bomb smell)", hotEntries)
        if ratio > suspiciousRatio {
            warnings.append(String(format: "Overall compression ratio is %.0f× — possible zip bomb.", ratio))
        }
        if names.count > hugeEntryCount {
            warnings.append("Very many entries: \(names.count). Extraction will be slow and may exhaust storage.")
        }
        if uncompressed > 10 * 1_073_741_824 {
            warnings.append("Uncompressed size is \(ByteTools.human(uncompressed)) — check free space before extracting.")
        }
        return Report(entries: names.count, compressed: compressed,
                      uncompressed: uncompressed, ratio: ratio,
                      warnings: warnings, names: names)
    }

    private static func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int64.max : sum
    }
}

// MARK: - Archive comparison

enum ArchiveCompare {
    /// Entry names of a ZIP-family archive, in central-directory order.
    /// Throws PowerToolsError.invalidArchive for unreadable archives.
    static func zipEntryNames(_ url: URL) throws -> [String] {
        do {
            let archive = try Archive(url: url, accessMode: .read)
            return archive.map(\.path)
        } catch {
            throw PowerToolsError.invalidArchive(
                "\(url.lastPathComponent) is not a readable ZIP archive: \(error.localizedDescription)")
        }
    }

    /// Set difference of two entry-name lists. onlyA/onlyB are sorted;
    /// duplicate names within a list count once; common is the size of
    /// the intersection.
    static func diff(a: [String], b: [String]) -> (onlyA: [String], onlyB: [String], common: Int) {
        let setA = Set(a)
        let setB = Set(b)
        return (setA.subtracting(setB).sorted(),
                setB.subtracting(setA).sorted(),
                setA.intersection(setB).count)
    }
}

// MARK: - Secure delete

enum SecureDelete {
    /// One pass of cryptographically random bytes streamed over the whole
    /// file, flushed to storage, truncated, then removed.
    ///
    /// Only ArchiveX's own copies may be shredded: anything for which
    /// LibraryStore.isAppOwnedCopy is false throws PowerToolsError
    /// .notAppOwned and is left untouched, as are directories and symlinks.
    ///
    /// Honest limit: on APFS/flash storage, copy-on-write and wear-leveling
    /// mean the old physical blocks may survive the overwrite. This is
    /// best-effort hygiene, not a forensic erasure guarantee. If the
    /// overwrite itself fails, the error is thrown and the (partially
    /// overwritten) file is left in place rather than silently deleted.
    static func overwriteAndDelete(_ url: URL) throws {
        guard LibraryStore.isAppOwnedCopy(url) else {
            throw PowerToolsError.notAppOwned(
                "\(url.lastPathComponent) is not an ArchiveX copy, so ArchiveX will not shred it. Originals in Files are never touched.")
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isSymbolicLink != true else {
            throw PowerToolsError.notRegularFile("\(url.lastPathComponent) is a symlink; refusing to follow it.")
        }
        guard values.isRegularFile == true else {
            throw PowerToolsError.notRegularFile("\(url.lastPathComponent) is not a regular file.")
        }
        let size = Int64(values.fileSize ?? 0)
        if size > 0 {
            let handle = try FileHandle(forWritingTo: url)
            do {
                var generator = SystemRandomNumberGenerator()
                var remaining = size
                while remaining > 0 {
                    let count = Int(min(remaining, 65_536))
                    var chunk = Data()
                    chunk.reserveCapacity(count)
                    while chunk.count < count {
                        var word = generator.next()
                        for _ in 0..<8 where chunk.count < count {
                            chunk.append(UInt8(word & 0xFF))
                            word >>= 8
                        }
                    }
                    try handle.write(contentsOf: chunk)
                    remaining -= Int64(count)
                }
                try handle.synchronize()
                try handle.truncate(atOffset: 0)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
        }
        try FileManager.default.removeItem(at: url)
    }
}
