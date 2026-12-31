import XCTest
import Foundation
@testable import ArchiveX

final class ArchiveXTests: XCTestCase {
    func testRequestedFormatCatalogIsComplete() {
        let required: Set<String> = [
            ".zip", ".7z", ".tar", ".gz", ".bz2", ".xz", ".zst", ".lz4", ".br",
            ".cab", ".wim", ".squashfs", ".deb", ".rpm", ".dmg", ".iso", ".vhdx",
            ".qcow2", ".vmdk", ".cpio", ".arj", ".lzh", ".lha", ".uue", ".jar",
            ".z", ".crx", ".tgz", ".tbz2", ".rar", ".bin", ".cue", ".chd", ".pkg",
            ".self", ".sprx", ".xex", ".god", ".nsp", ".xci", ".xvd", ".xvc", ".zar"
        ]
        XCTAssertTrue(required.isSubset(of: Set(FormatCatalog.all.map(\.ext))))
    }

    func testCreationFormatsAdvertisedAsAvailable() {
        let available = Set(FormatCatalog.all.filter { $0.compression == .available }.map(\.ext))
        for ext in [".zip", ".zar", ".tar", ".tgz", ".tar.gz", ".tar.xz", ".tar.zst",
                    ".tar.lz4", ".tar.br", ".gz", ".xz", ".zst", ".lz4", ".br"] {
            XCTAssertTrue(available.contains(ext), "\(ext) creation should be available")
        }
        XCTAssertEqual(FormatCatalog.capability(for: ".rar")?.compression, .unavailable)
        XCTAssertEqual(FormatCatalog.capability(for: ".bz2")?.extraction, .planned)
    }

    func testIntegratedExtractionFormatsAreNotMarkedPlanned() {
        for ext in [".zip", ".7z", ".rar", ".tar", ".cab", ".cpio", ".lha", ".lzh", ".jar", ".tgz", ".zar", ".gz", ".xz", ".zst", ".lz4", ".br", ".apk", ".ipa", ".docx", ".epub"] {
            XCTAssertNotEqual(FormatCatalog.capability(for: ext)?.extraction, .planned, "\(ext) should reflect the integrated reader")
        }
    }

    func testProtectedConsoleFormatsAreNotAdvertisedAsAvailable() {
        for ext in [".nsp", ".xci", ".xvd", ".xvc", ".pkg", ".wim", ".squashfs", ".dmg", ".vhdx", ".qcow2", ".vmdk", ".chd"] {
            XCTAssertNotEqual(FormatCatalog.capability(for: ext)?.extraction, .available)
        }
    }

    func testAnalyzerPrefersRecognizedSignatureOverExtension() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveX-signature-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([0x50, 0x4B, 0x03, 0x04] + Array(repeating: 0, count: 20)).write(to: file)
        let result = FileAnalyzer.analyze(file)
        XCTAssertEqual(result.detectedFormat, ".zip")
        XCTAssertEqual(result.extraction, .available)
        XCTAssertTrue(result.notes.contains { $0.contains("signature indicates .zip") })
    }

    func testCueAnalyzerReportsMissingCompanionTrack() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveX-cue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cue = folder.appendingPathComponent("disc.cue")
        try Data("FILE \"track 01.bin\" BINARY\n  TRACK 01 MODE1/2352\n".utf8).write(to: cue)
        let result = FileAnalyzer.analyze(cue)
        XCTAssertTrue(result.notes.contains { $0.contains("Missing companion track file: track 01.bin") })
    }

    func testZIPCreateAndExtractRoundTrip() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("ArchiveXTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let input = root.appendingPathComponent("input", isDirectory: true)
        let output = root.appendingPathComponent("output", isDirectory: true)
        try manager.createDirectory(at: input, withIntermediateDirectories: true)
        let source = input.appendingPathComponent("hello.txt")
        try Data("ArchiveX local test".utf8).write(to: source)

        let service = ArchiveService()
        let archive = try service.createZIP(from: [source], named: "roundtrip", in: root)
        try service.extract(from: archive, to: output)
        let extracted = output.appendingPathComponent("hello.txt")
        XCTAssertEqual(try String(contentsOf: extracted, encoding: .utf8), "ArchiveX local test")
    }

    func testDownloadsIsTheOnlyOptionalOnlineFeature() {
        XCTAssertEqual(OfflinePolicy.optionalOnlineFeatures.count, 1)
        XCTAssertTrue(OfflinePolicy.optionalOnlineFeatures[0].contains("Downloads"))
        XCTAssertFalse(OfflinePolicy.offlineFeatures.isEmpty)
    }

    func testAppDeclaresNoNetworkExceptionsOrTracking() throws {
        let bundle = Bundle(for: FileLibrary.self)
        XCTAssertNil(bundle.object(forInfoDictionaryKey: "NSAppTransportSecurity"))
        let url = try XCTUnwrap(bundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try Data(contentsOf: url)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((plist["NSPrivacyTrackingDomains"] as? [Any])?.count, 0)
        XCTAssertEqual((plist["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0)
    }
    func testXboxXDVDFSDescriptorRecognition() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveX-empty-xiso-\(UUID().uuidString).iso")
        defer { try? FileManager.default.removeItem(at: file) }
        let signature = Data("MICROSOFT*XBOX*MEDIA".utf8)
        var image = Data(repeating: 0, count: 0x10800)
        image.replaceSubrange(0x10000..<(0x10000 + signature.count), with: signature)
        image.replaceSubrange((0x10000 + 0x7EC)..<(0x10000 + 0x7EC + signature.count), with: signature)
        try image.write(to: file)
        XCTAssertTrue(XDVDFSReader.recognizes(file))
        XCTAssertEqual(FileAnalyzer.analyze(file).detectedFormat, ".iso")
        XCTAssertEqual(try XDVDFSReader(url: file).inspect().entries.count, 0)
    }

    func testXboxXISOExtractAndZARConversionRoundTrip() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("ArchiveX-xiso-zar-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)

        let iso = root.appendingPathComponent("xbox-game.iso")
        var image = Data(repeating: 0, count: 0x110_000)
        let descriptorOffset = 0x10_000
        let signature = Data("MICROSOFT*XBOX*MEDIA".utf8)
        image.replaceSubrange(descriptorOffset..<(descriptorOffset + signature.count), with: signature)
        image.replaceSubrange((descriptorOffset + 0x7EC)..<(descriptorOffset + 0x7EC + signature.count), with: signature)

        let payload = Data("Xbox XISO test payload".utf8)
        let rootSector: UInt32 = 0x108
        let fileSector: UInt32 = 0x200
        writeLE32(rootSector, at: descriptorOffset + 20, in: &image)
        writeLE32(24, at: descriptorOffset + 24, in: &image)

        let tableOffset = Int(rootSector) * 2_048
        writeLE32(fileSector, at: tableOffset + 4, in: &image)
        writeLE32(UInt32(payload.count), at: tableOffset + 8, in: &image)
        image[tableOffset + 12] = 0x80
        let filename = Data("game.bin".utf8)
        image[tableOffset + 13] = UInt8(filename.count)
        image.replaceSubrange((tableOffset + 14)..<(tableOffset + 14 + filename.count), with: filename)
        let payloadOffset = Int(fileSector) * 2_048
        image.replaceSubrange(payloadOffset..<(payloadOffset + payload.count), with: payload)
        try image.write(to: iso)

        let reader = try XDVDFSReader(url: iso)
        let discInfo = try reader.inspect()
        XCTAssertEqual(discInfo.fileCount, 1)
        XCTAssertTrue(discInfo.entries.contains { $0.path == "game.bin" && $0.size == UInt32(payload.count) })
        let extracted = root.appendingPathComponent("extracted", isDirectory: true)
        try reader.extract(to: extracted)
        XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("game.bin")), payload)

        let zar = try ZarArchiveService.create(fromXboxImage: iso, named: "xbox-game", compressionLevel: 3,
                                               skipSystemUpdate: false, in: root)
        let zarInfo = try ZarArchiveService.verify(zar)
        XCTAssertEqual(zarInfo.fileCount, 1)
        let zarOutput = root.appendingPathComponent("zar-output", isDirectory: true)
        _ = try ZarArchiveService.extract(zar, to: zarOutput)
        XCTAssertEqual(try Data(contentsOf: zarOutput.appendingPathComponent("game.bin")), payload)
    }

    func testCRC32KnownVector() {
        XCTAssertEqual(String(format: "%08X", CRC32Accumulator.checksum(Data("123456789".utf8))), "CBF43926")
    }

    func testIPSFilePatch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveX-ips-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.bin")
        let patch = root.appendingPathComponent("update.ips")
        let output = root.appendingPathComponent("patched.bin")
        try Data("hello".utf8).write(to: source)
        var patchBytes = Data("PATCH".utf8)
        patchBytes.append(contentsOf: [0x00, 0x00, 0x01, 0x00, 0x01, 0x61])
        patchBytes.append(Data("EOF".utf8))
        try patchBytes.write(to: patch)
        _ = try FilePatchService.apply(patchURL: patch, sourceURL: source, outputURL: output)
        XCTAssertEqual(try Data(contentsOf: output), Data("hallo".utf8))
        XCTAssertEqual(try Data(contentsOf: source), Data("hello".utf8))
    }

    func testBPSFilePatch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveX-bps-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.bin")
        let patch = root.appendingPathComponent("update.bps")
        let output = root.appendingPathComponent("patched.bin")
        let original = Data("hello".utf8)
        let target = Data("hallo".utf8)
        try original.write(to: source)

        var bytes = Data("BPS1".utf8)
        bytes.append(contentsOf: encodePatchNumber(5))
        bytes.append(contentsOf: encodePatchNumber(5))
        bytes.append(contentsOf: encodePatchNumber(0))
        bytes.append(contentsOf: encodePatchNumber(0)) // SourceRead: "h"
        bytes.append(contentsOf: encodePatchNumber(1)) // TargetRead: "a"
        bytes.append(0x61)
        bytes.append(contentsOf: encodePatchNumber(8)) // SourceRead: "llo"
        appendLE32(CRC32Accumulator.checksum(original), to: &bytes)
        appendLE32(CRC32Accumulator.checksum(target), to: &bytes)
        appendLE32(CRC32Accumulator.checksum(bytes), to: &bytes)
        try bytes.write(to: patch)

        _ = try FilePatchService.apply(patchURL: patch, sourceURL: source, outputURL: output)
        XCTAssertEqual(try Data(contentsOf: output), target)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testUPSFilePatch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveX-ups-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.bin")
        let patch = root.appendingPathComponent("update.ups")
        let output = root.appendingPathComponent("patched.bin")
        let original = Data("hello".utf8)
        let target = Data("hallo".utf8)
        try original.write(to: source)

        var bytes = Data("UPS1".utf8)
        bytes.append(contentsOf: encodePatchNumber(5))
        bytes.append(contentsOf: encodePatchNumber(5))
        bytes.append(contentsOf: encodePatchNumber(1)) // first changed byte is at source offset 1
        bytes.append(contentsOf: [0x04, 0x00]) // XOR e -> a, then end this delta record
        appendLE32(CRC32Accumulator.checksum(original), to: &bytes)
        appendLE32(CRC32Accumulator.checksum(target), to: &bytes)
        appendLE32(CRC32Accumulator.checksum(bytes), to: &bytes)
        try bytes.write(to: patch)

        _ = try FilePatchService.apply(patchURL: patch, sourceURL: source, outputURL: output)
        XCTAssertEqual(try Data(contentsOf: output), target)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testSplitJoinRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveX-split-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("large.bin")
        let original = Data((0..<2_500_000).map { UInt8(($0 * 17 + 31) & 0xFF) })
        try original.write(to: source)

        let parts = try SplitJoinService.split(source, chunkSizeMiB: 1, into: root.appendingPathComponent("parts"))
        XCTAssertEqual(parts.count, 3)
        let output = root.appendingPathComponent("joined.bin")
        _ = try SplitJoinService.join(parts, to: output)
        XCTAssertEqual(try Data(contentsOf: output), original)
    }

    func testZARCreateVerifyAndExtractRoundTrip() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("ArchiveX-zar-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let input = root.appendingPathComponent("payload", isDirectory: true)
        let nested = input.appendingPathComponent("nested", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)

        let textFile = input.appendingPathComponent("sample.txt")
        try Data("ZAR local round-trip".utf8).write(to: textFile)
        let large = Data(repeating: 0x41, count: 1_100_000)
        try large.write(to: nested.appendingPathComponent("large.bin"))
        try Data().write(to: nested.appendingPathComponent("empty.txt"))
        try Data("hidden".utf8).write(to: input.appendingPathComponent(".hidden"))

        let archive = try ZarArchiveService.create(from: [input], named: "roundtrip", compressionLevel: 3, in: root)
        let verified = try ZarArchiveService.verify(archive)
        XCTAssertEqual(verified.fileCount, 4)
        let destination = root.appendingPathComponent("out", isDirectory: true)
        _ = try ZarArchiveService.extract(archive, to: destination)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("payload/sample.txt"), encoding: .utf8), "ZAR local round-trip")
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("payload/nested/large.bin")), large)
        XCTAssertTrue(try Data(contentsOf: destination.appendingPathComponent("payload/nested/empty.txt")).isEmpty)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("payload/.hidden"), encoding: .utf8), "hidden")
    }


    // MARK: - Expanded format support

    private func makeSampleTree(in root: URL) throws -> URL {
        let input = root.appendingPathComponent("input", isDirectory: true)
        let nested = input.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("ArchiveX expanded test".utf8).write(to: input.appendingPathComponent("hello.txt"))
        try Data(repeating: 0x42, count: 300_000).write(to: nested.appendingPathComponent("large.bin"))
        return input
    }

    func testTarFamilyCreateAndExtractRoundTrips() throws {
        let manager = FileManager.default
        for format in [CreationFormat.tar, .tgz, .txz, .tzst, .tlz4, .tbr] {
            let root = manager.temporaryDirectory.appendingPathComponent("ArchiveX-tar-\(format.rawValue)-\(UUID().uuidString)", isDirectory: true)
            defer { try? manager.removeItem(at: root) }
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let input = try makeSampleTree(in: root)
            let service = ArchiveService()
            let archive = try service.create(from: [input], format: format, named: "sample", in: root)
            XCTAssertTrue(archive.lastPathComponent.hasSuffix("." + format.fileExtension), archive.lastPathComponent)
            let output = root.appendingPathComponent("output", isDirectory: true)
            try service.extract(from: archive, to: output)
            XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("input/hello.txt"), encoding: .utf8),
                           "ArchiveX expanded test", format.rawValue)
            XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("input/nested/large.bin")).count,
                           300_000, format.rawValue)
        }
    }

    func testStandaloneStreamRoundTrips() throws {
        let manager = FileManager.default
        for format in [CreationFormat.gz, .xz, .zst, .lz4, .br] {
            let root = manager.temporaryDirectory.appendingPathComponent("ArchiveX-stream-\(format.rawValue)-\(UUID().uuidString)", isDirectory: true)
            defer { try? manager.removeItem(at: root) }
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let source = root.appendingPathComponent("payload.txt")
            let content = Data(String(repeating: "stream me ", count: 20_000).utf8)
            try content.write(to: source)
            let service = ArchiveService()
            let archive = try service.create(from: [source], format: format, named: "payload.txt", in: root)
            let output = root.appendingPathComponent("output", isDirectory: true)
            try service.extract(from: archive, to: output)
            XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("payload.txt")), content, format.rawValue)
        }
    }

    func testZipFamilyAndCRXExtraction() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("ArchiveX-zipfamily-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let input = try makeSampleTree(in: root)
        let service = ArchiveService()
        let zip = try service.createZIP(from: [input.appendingPathComponent("hello.txt")], named: "app", in: root)
        for ext in ["apk", "ipa", "docx", "epub"] {
            let renamed = root.appendingPathComponent("sample.\(ext)")
            try manager.copyItem(at: zip, to: renamed)
            let output = root.appendingPathComponent("out-\(ext)", isDirectory: true)
            try service.extract(from: renamed, to: output)
            XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("hello.txt"), encoding: .utf8),
                           "ArchiveX expanded test", ext)
            XCTAssertEqual(FileAnalyzer.analyze(renamed).extraction, .available, ext)
        }
        // CRX3: "Cr24", version 3, header length, dummy protobuf header, ZIP payload.
        var crx = Data("Cr24".utf8)
        crx.append(contentsOf: [3, 0, 0, 0, 4, 0, 0, 0])
        crx.append(Data(repeating: 0xAA, count: 4))
        crx.append(try Data(contentsOf: zip))
        let crxURL = root.appendingPathComponent("extension.crx")
        try crx.write(to: crxURL)
        let crxOutput = root.appendingPathComponent("out-crx", isDirectory: true)
        try service.extract(from: crxURL, to: crxOutput)
        XCTAssertEqual(try String(contentsOf: crxOutput.appendingPathComponent("hello.txt"), encoding: .utf8),
                       "ArchiveX expanded test")
    }

    func testPasswordZipCryptoAndAESFixtures() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("ArchiveX-password-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let service = ArchiveService()

        // Traditional ZipCrypto fixture (password "hunter2"), generated with Info-ZIP.
        let zipCrypto = try XCTUnwrap(Data(base64Encoded:
            "UEsDBAoACQAAAH0RlF33dL7iJAAAABgAAAAKABwAc2VjcmV0LnR4dFVUCQADbTkna205J2t1eAsAAQQAAAAABAAAAADCYkDXgMrnvHb4efNQcUgnURbnpb04AhMJhz/njo/9PstlNjpQSwcI93S+4iQAAAAYAAAAUEsBAh4DCgAJAAAAfRGUXfd0vuIkAAAAGAAAAAoAGAAAAAAAAQAAALCBAAAAAHNlY3JldC50eHRVVAUAA205J2t1eAsAAQQAAAAABAAAAABQSwUGAAAAAAEAAQBQAAAAeAAAAAAA"))
        let cryptoURL = root.appendingPathComponent("crypto.zip")
        try zipCrypto.write(to: cryptoURL)
        XCTAssertThrowsError(try service.extract(from: cryptoURL,
                                                 to: root.appendingPathComponent("no-password", isDirectory: true)))
        let cryptoOutput = root.appendingPathComponent("crypto-out", isDirectory: true)
        try service.extract(from: cryptoURL, to: cryptoOutput, password: "hunter2")
        XCTAssertEqual(try String(contentsOf: cryptoOutput.appendingPathComponent("secret.txt"), encoding: .utf8),
                       "zipcrypto secret payload")
        XCTAssertThrowsError(try service.extract(from: cryptoURL,
                                                 to: root.appendingPathComponent("wrong", isDirectory: true),
                                                 password: "wrong-password"))

        // WinZip AES-256 AE-2 fixture (password "hunter2").
        let aes = try XCTUnwrap(Data(base64Encoded:
            "UEsDBDMAAQBjAAAAAAAAAAAANwAAABkAAAAHAAsAYWVzLnR4dAGZBwACAEFFAwgAAAECAwQFBgcICQoLDA0OD8/PIthO5kkZmy5O3pwxsisVqADwYTBE3taBIdC2AZnaF/d0oXNXPFBLAQIzADMAAQBjAAAAAAAAAAAANwAAABkAAAAHAAsAAAAAAAAAAAAAAAAAAABhZXMudHh0AZkHAAIAQUUDCABQSwUGAAAAAAEAAQBAAAAAZwAAAAAA"))
        let aesURL = root.appendingPathComponent("aes.zip")
        try aes.write(to: aesURL)
        let aesOutput = root.appendingPathComponent("aes-out", isDirectory: true)
        try service.extract(from: aesURL, to: aesOutput, password: "hunter2")
        XCTAssertEqual(try String(contentsOf: aesOutput.appendingPathComponent("aes.txt"), encoding: .utf8),
                       "winzip aes secret payload")
    }

    func testNestedDebExtraction() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("ArchiveX-deb-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let service = ArchiveService()

        // Build data.tar.gz with the native TAR+gzip writer.
        let payloadRoot = root.appendingPathComponent("payload", isDirectory: true)
        try manager.createDirectory(at: payloadRoot, withIntermediateDirectories: true)
        try Data("deb payload".utf8).write(to: payloadRoot.appendingPathComponent("app.txt"))
        let dataTar = try service.create(from: [payloadRoot.appendingPathComponent("app.txt")],
                                         format: .tgz, named: "data.tar", in: root)
        XCTAssertEqual(dataTar.lastPathComponent, "data.tar.gz")

        // Wrap it in an ar container like a real .deb.
        func arMember(name: String, data: Data) -> Data {
            var header = name.padding(toLength: 16, withPad: " ", startingAt: 0)
            header += "0".padding(toLength: 12, withPad: " ", startingAt: 0)
            header += "0".padding(toLength: 6, withPad: " ", startingAt: 0)
            header += "0".padding(toLength: 6, withPad: " ", startingAt: 0)
            header += "100644".padding(toLength: 8, withPad: " ", startingAt: 0)
            header += String(data.count).padding(toLength: 10, withPad: " ", startingAt: 0)
            header += "`\n"
            var member = Data(header.utf8)
            member.append(data)
            if data.count % 2 == 1 { member.append(0x0A) }
            return member
        }
        var deb = Data("!<arch>\n".utf8)
        deb.append(arMember(name: "debian-binary", data: Data("2.0\n".utf8)))
        deb.append(arMember(name: "data.tar.gz", data: try Data(contentsOf: dataTar)))
        let debURL = root.appendingPathComponent("sample.deb")
        try deb.write(to: debURL)

        let output = root.appendingPathComponent("deb-out", isDirectory: true)
        try service.extract(from: debURL, to: output)
        XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("data/app.txt"), encoding: .utf8),
                       "deb payload")
    }

    func testContainerInspectorsAndSplitRarNote() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("ArchiveX-inspect-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)

        // Minimal NSP/PFS0 with one entry.
        var nsp = Data("PFS0".utf8)
        func appendLE32(_ value: UInt32, to data: inout Data) {
            data.append(contentsOf: [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
                                     UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
        }
        func appendLE64(_ value: UInt64, to data: inout Data) {
            for index in 0..<8 { data.append(UInt8((value >> UInt64(index * 8)) & 0xFF)) }
        }
        appendLE32(1, to: &nsp)
        appendLE32(9, to: &nsp)   // string table: "game.nca\0"
        appendLE32(0, to: &nsp)
        appendLE64(0, to: &nsp)   // offset
        appendLE64(1234, to: &nsp) // size
        appendLE32(0, to: &nsp)   // name offset
        appendLE32(0, to: &nsp)
        nsp.append(Data("game.nca\0".utf8))
        let nspURL = root.appendingPathComponent("game.nsp")
        try nsp.write(to: nspURL)
        let nspNotes = ContainerInspector.inspect(nspURL)
        XCTAssertTrue(nspNotes.contains { $0.contains("game.nca") })
        XCTAssertEqual(FileAnalyzer.analyze(nspURL).extraction, .inspectOnly)

        // QCOW2 header.
        var qcow = Data([0x51, 0x46, 0x49, 0xFB])
        qcow.append(Data(repeating: 0, count: 100))
        qcow[7] = 3  // version 3 big-endian
        let qcowURL = root.appendingPathComponent("disk.qcow2")
        try qcow.write(to: qcowURL)
        XCTAssertTrue(ContainerInspector.inspect(qcowURL).contains { $0.contains("QCOW2 version 3") })

        XCTAssertNotNil(ContainerInspector.splitRarNote(
            for: root.appendingPathComponent("movie.part2.rar")))
        XCTAssertNotNil(ContainerInspector.splitRarNote(
            for: root.appendingPathComponent("movie.r00")))
        XCTAssertNil(ContainerInspector.splitRarNote(
            for: root.appendingPathComponent("movie.rar")))
    }

    func testTarRejectsUnsafePaths() throws {
        let root = FileManager.default.temporaryDirectory
        XCTAssertThrowsError(try TarArchive.safeDestination(root, relativePath: "../escape.txt"))
        XCTAssertThrowsError(try TarArchive.safeDestination(root, relativePath: "a/../../escape.txt"))
        XCTAssertNoThrow(try TarArchive.safeDestination(root, relativePath: "a/b.txt"))
    }


    func testLargeSyntheticStreamingRoundTrips() throws {
        // 32 MiB of patterned data through TAR.GZ, standalone GZ and ZIP.
        // Engines stream in bounded chunks, so this must not need the whole
        // file (or archive) resident in memory.
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("ArchiveX-large-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("big.bin")
        let handle = try FileHandle(forWritingTo: {
            manager.createFile(atPath: source.path, contents: nil)
            return source
        }())
        var block = Data(count: 1 << 20)
        for index in block.indices { block[index] = UInt8((index / 4096) % 251) }
        for _ in 0..<32 { try handle.write(contentsOf: block) }
        try handle.close()
        let expectedSize = 32 * 1024 * 1024

        let service = ArchiveService()
        for format in [CreationFormat.tgz, .gz, .zip] {
            let archive = try service.create(from: [source], format: format,
                                             named: "big.bin", in: root)
            let output = root.appendingPathComponent("out-\(format.rawValue)", isDirectory: true)
            try service.extract(from: archive, to: output)
            let extracted = output.appendingPathComponent("big.bin")
            let size = try extracted.resourceValues(forKeys: [.fileSizeKey]).fileSize
            XCTAssertEqual(size, expectedSize, format.rawValue)
            // Spot-check first and last bytes without loading the file.
            let reader = try FileHandle(forReadingFrom: extracted)
            let head = try reader.read(upToCount: 8192) ?? Data()
            XCTAssertEqual(head, Data(block[0..<8192]), format.rawValue)
            try reader.seek(toOffset: UInt64(expectedSize - 8192))
            let tail = try reader.read(upToCount: 8192) ?? Data()
            XCTAssertEqual(tail, Data(block[(block.count - 8192)...]), format.rawValue)
            try reader.close()
            try manager.removeItem(at: archive)
            try manager.removeItem(at: output)
        }
    }

    func testLibraryStoreAndDeleteAfterVerifiedExtraction() throws {
        let manager = FileManager.default
        let library = try LibraryStore.libraryDirectory()
        let kept = library.appendingPathComponent("ArchiveX-test-\(UUID().uuidString).zip")
        try Data(repeating: 1, count: 1234).write(to: kept)
        defer { try? manager.removeItem(at: kept) }
        XCTAssertTrue(LibraryStore.isInLibrary(kept))
        XCTAssertTrue(LibraryStore.isAppOwnedCopy(kept))
        XCTAssertTrue(LibraryStore.items(in: library).contains { $0.url == kept && $0.size == 1234 })
        XCTAssertGreaterThanOrEqual(LibraryStore.totalBytes(in: library), 1234)

        // Verified output required before deletion.
        let emptyOutput = manager.temporaryDirectory.appendingPathComponent("ArchiveX-empty-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: emptyOutput, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: emptyOutput) }
        XCTAssertFalse(LibraryStore.outputIsVerified(emptyOutput))
        XCTAssertFalse(LibraryStore.deleteArchiveAfterVerifiedExtraction(kept, output: emptyOutput))
        XCTAssertTrue(manager.fileExists(atPath: kept.path))

        let output = manager.temporaryDirectory.appendingPathComponent("ArchiveX-out-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: output) }
        try Data("payload".utf8).write(to: output.appendingPathComponent("file.txt"))
        XCTAssertTrue(LibraryStore.outputIsVerified(output))
        XCTAssertTrue(LibraryStore.deleteArchiveAfterVerifiedExtraction(kept, output: output))
        XCTAssertFalse(manager.fileExists(atPath: kept.path))

        // Inbox copies are app-owned and viewable in the data folder.
        let inbox = try LibraryStore.inboxDirectory()
        XCTAssertEqual(inbox.lastPathComponent, "Inbox")
        let inboxCopy = inbox.appendingPathComponent("ArchiveX-inbox-\(UUID().uuidString).zip")
        try Data(repeating: 3, count: 10).write(to: inboxCopy)
        defer { try? manager.removeItem(at: inboxCopy) }
        XCTAssertTrue(LibraryStore.isAppOwnedCopy(inboxCopy))

        // Files outside the app's Library/Imports/Inbox are never deleted.
        let external = manager.temporaryDirectory.appendingPathComponent("external-\(UUID().uuidString).zip")
        try Data(repeating: 2, count: 10).write(to: external)
        defer { try? manager.removeItem(at: external) }
        XCTAssertFalse(LibraryStore.isAppOwnedCopy(external))
        XCTAssertFalse(LibraryStore.deleteArchiveAfterVerifiedExtraction(external, output: output))
        XCTAssertTrue(manager.fileExists(atPath: external.path))
    }

    private func encodePatchNumber(_ input: UInt64) -> [UInt8] {
        var value = input
        var bytes: [UInt8] = []
        while true {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value == 0 {
                byte |= 0x80
                bytes.append(byte)
                return bytes
            }
            bytes.append(byte)
            value -= 1
        }
    }

    private func appendLE32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private func writeLE32(_ value: UInt32, at offset: Int, in data: inout Data) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

}


final class DownloadPlannerTests: XCTestCase {
    func testChunkSizeClampsToOneThroughSixteenMiB() {
        let mib: Int64 = 1024 * 1024
        XCTAssertEqual(DownloadPlanner.chunkSize(totalBytes: 4 * mib, connections: 32), mib)
        XCTAssertEqual(DownloadPlanner.chunkSize(totalBytes: 8 * 1024 * mib, connections: 1), 16 * mib)
        XCTAssertEqual(DownloadPlanner.chunkSize(totalBytes: 0, connections: 8), 8 * mib)
    }

    func testChunkPlanCoversFileExactly() {
        var item = DownloadItem(urlString: "https://example.com/a.zip", fileName: "a.zip")
        item.totalBytes = 100
        item.chunkSize = 30
        XCTAssertEqual(item.chunkCount, 4)
        XCTAssertEqual(item.chunkRange(0).start, 0)
        XCTAssertEqual(item.chunkRange(3).start, 90)
        XCTAssertEqual(item.chunkRange(3).end, 99)
    }

    func testMagnetParsing() {
        let parsed = DownloadPlanner.parseMagnet(
            "magnet:?xt=urn:btih:ABC123&dn=My%20File.zip")
        XCTAssertEqual(parsed?.name, "My File.zip")
        XCTAssertEqual(parsed?.hash, "ABC123")
        XCTAssertNil(DownloadPlanner.parseMagnet("https://example.com/a.zip"))
    }

    func testFileNameSanitizing() {
        XCTAssertEqual(DownloadPlanner.sanitizeFileName("a/b:c.zip"), "a-b-c.zip")
        XCTAssertEqual(DownloadPlanner.sanitizeFileName("  "), "download")
    }
}

final class PowerToolsTests: XCTestCase {
    func testTextTransforms() throws {
        XCTAssertEqual(TextTools.sortLines("b\na\nc"), "a\nb\nc")
        XCTAssertEqual(TextTools.dedupeLines("a\na\nb"), "a\nb")
        XCTAssertEqual(TextTools.reverseLines("a\nb"), "b\na")
        XCTAssertEqual(TextTools.rot13("Hello"), "Uryyb")
        XCTAssertEqual(TextTools.rot13(TextTools.rot13("ArchiveX 123")), "ArchiveX 123")
        XCTAssertEqual(try TextTools.base64Decode(TextTools.base64Encode("squirtle")), "squirtle")
        XCTAssertEqual(try TextTools.hexDecode(TextTools.hexEncode("zip")), "zip")
        XCTAssertEqual(TextTools.morseDecode(TextTools.morseEncode("SOS")), "SOS")
        XCTAssertEqual(TextTools.slugify("My Cool File!.ZIP"), "my-cool-file-zip")
        XCTAssertTrue(try TextTools.prettyJSON("{\"a\":1}").contains("\"a\""))
        XCTAssertEqual(try TextTools.minifyJSON("{ \"a\" : 1 }"), "{\"a\":1}")
        let stats = TextTools.stats("one two\nthree")
        XCTAssertEqual(stats.words, 3)
        XCTAssertEqual(stats.lines, 2)
    }

    func testPasswordTools() {
        let password = PasswordTools.generate(length: 24, symbols: true)
        XCTAssertEqual(password.count, 24)
        XCTAssertGreaterThan(PasswordTools.strength(password).score,
                             PasswordTools.strength("abc").score)
    }

    func testByteAndTimeTools() {
        XCTAssertEqual(ByteTools.parseSize("1.5 GB"), 1_500_000_000)
        XCTAssertEqual(ByteTools.parseSize("2 MiB"), 2 * 1024 * 1024)
        XCTAssertNil(ByteTools.parseSize("banana"))
        XCTAssertFalse(ByteTools.human(2048).isEmpty)
        XCTAssertEqual(TimeTools.dateToUnix(Date(timeIntervalSince1970: 42)), 42)
    }

    func testChecksumManifestRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveXManifest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("hello.txt")
        try Data("hello".utf8).write(to: file)
        let manifest = try ChecksumManifest.make(for: [file])
        XCTAssertEqual(ChecksumManifest.parse(manifest).count, 1)
        let results = ChecksumManifest.verify(manifest: manifest, in: dir)
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].ok, results[0].detail)
        try Data("tampered".utf8).write(to: file)
        XCTAssertFalse(ChecksumManifest.verify(manifest: manifest, in: dir)[0].ok)
    }

    func testBatchRenamePlanAndDuplicates() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveXRename-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.txt")
        let b = dir.appendingPathComponent("b.txt")
        let c = dir.appendingPathComponent("c.txt")
        try Data("same".utf8).write(to: a)
        try Data("same".utf8).write(to: b)
        try Data("diff".utf8).write(to: c)
        let plan = BatchRename.plan(files: [a, b], prefix: "x-", suffix: "",
                                    find: "", replace: "", numbered: true, start: 1)
        XCTAssertEqual(plan.map(\.newName), ["x-a-001.txt", "x-b-002.txt"])
        let groups = DuplicateFinder.find(in: [a, b, c])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].files.count, 2)
    }

    func testStorageCategories() {
        XCTAssertEqual(StorageAnalyzer.category(forExtension: "zip"), "Archives")
        XCTAssertEqual(StorageAnalyzer.category(forExtension: "iso"), "Disc images")
        XCTAssertEqual(StorageAnalyzer.category(forExtension: "mp4"), "Media")
        XCTAssertEqual(StorageAnalyzer.category(forExtension: "png"), "Images")
        XCTAssertEqual(StorageAnalyzer.category(forExtension: "ipa"), "Apps & packages")
    }

    func testArchiveCompareDiff() {
        let diff = ArchiveCompare.diff(a: ["a", "b"], b: ["b", "c"])
        XCTAssertEqual(diff.onlyA, ["a"])
        XCTAssertEqual(diff.onlyB, ["c"])
        XCTAssertEqual(diff.common, 1)
    }

    func testTorrentInspector() throws {
        // Minimal single-file torrent: info{name, length, piece length, pieces}
        let pieces = Data(repeating: 0xAB, count: 20)
        var torrent = Data("d8:announce9:udp://t:14:infod6:lengthi12345e4:name8:file.bin12:piece lengthi16384e6:pieces20:".utf8)
        torrent.append(pieces)
        torrent.append(Data("ee".utf8))
        let info = try TorrentInspector.parse(torrent)
        XCTAssertEqual(info.name, "file.bin")
        XCTAssertEqual(info.totalBytes, 12345)
        XCTAssertEqual(info.pieceLength, 16384)
        XCTAssertEqual(info.pieceCount, 1)
        XCTAssertEqual(info.infoHashHex.count, 40)
        XCTAssertTrue(TorrentInspector.magnetLink(for: info).hasPrefix("magnet:?xt=urn:btih:"))
    }

    func testPlaylistInspector() {
        let text = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
        low.m3u8
        #EXTINF:6.0,
        seg1.ts
        #EXTINF:6.0,
        seg2.ts
        """
        let info = MediaTools.playlistInfo(text)
        XCTAssertEqual(info.segments, 2)
        XCTAssertEqual(info.totalDuration, 12, accuracy: 0.001)
        XCTAssertFalse(info.isEncrypted)
        XCTAssertEqual(info.variants, ["low.m3u8"])
    }

    func testPreviewKindClassification() {
        XCTAssertEqual(ArchivePreview.Kind(name: "a/b/photo.PNG"), .image)
        XCTAssertEqual(ArchivePreview.Kind(name: "notes.md"), .text)
        XCTAssertEqual(ArchivePreview.Kind(name: "doc.pdf"), .pdf)
        XCTAssertEqual(ArchivePreview.Kind(name: "game.iso"), .other)
    }

    func testPreviewCapIsBounded() {
        XCTAssertEqual(ArchivePreview.maxPreviewBytes, 64 * 1024 * 1024)
    }

    func testRarDetection() {
        XCTAssertTrue(ArchivePreview.isRar(URL(fileURLWithPath: "/tmp/x.part1.rar")))
        XCTAssertFalse(ArchivePreview.isRar(URL(fileURLWithPath: "/tmp/x.zip")))
    }

    func testSplitRarContinuationGuidance() {
        let note = ContainerInspector.splitRarNote(
            for: URL(fileURLWithPath: "/tmp/game.part2.rar"))
        XCTAssertTrue(note?.contains("part 2") == true)
    }
}
