import Foundation
import UIKit
import ImageIO
import AVFoundation
import PDFKit
import CoreImage

/// Offline, inspect-and-convert helpers for media files the user already
/// has on device. Every file-based API accepts local file URLs only and
/// refuses anything else, so nothing here can fetch remote media: an
/// `AVURLAsset` is only ever created for a file URL, and playlist parsing
/// works on text the caller already holds — variant/segment URIs are
/// reported as written, never followed.

enum MediaToolsError: LocalizedError {
    case unsupported(String)
    case invalidInput(String)
    case writeFailure(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let detail): return "Unsupported media: \(detail)"
        case .invalidInput(let detail): return detail
        case .writeFailure(let detail): return "Could not write output: \(detail)"
        }
    }
}

enum MediaTools {

    // MARK: - Images

    /// Pixel dimensions (EXIF orientation applied, so a rotated photo
    /// reports its displayed size), a short format name, and file size.
    /// Returns `nil` for non-file URLs and unreadable/non-image files.
    static func imageInfo(_ url: URL) -> (width: Int, height: Int, format: String, bytes: Int64)? {
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            return nil
        }
        // Orientations 5-8 transpose the image.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let transposed = (5...8).contains(orientation)
        return (
            width: transposed ? height : width,
            height: transposed ? width : height,
            format: formatName(forTypeIdentifier: CGImageSourceGetType(source).map { $0 as String }),
            bytes: fileBytes(url)
        )
    }

    /// Converts a local image to JPEG in the temporary directory and
    /// returns the new file URL (`ArchiveX-….jpg`). Aspect ratio is
    /// preserved; `maxDimension` caps the longer side (never upscales).
    /// EXIF orientation is baked in, transparency is flattened onto
    /// white, and metadata/animation are not carried over (an animated
    /// image converts its first frame). Throws `.unsupported` when the
    /// file cannot be decoded as an image.
    static func convertImage(_ url: URL, toJPEGQuality quality: Double,
                             maxDimension: Int?) throws -> URL {
        guard url.isFileURL else {
            throw MediaToolsError.invalidInput("Image conversion only works on local files.")
        }
        if let maxDimension, maxDimension <= 0 {
            throw MediaToolsError.invalidInput("Maximum dimension must be positive.")
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw MediaToolsError.unsupported("\"\(url.lastPathComponent)\" is not a readable image.")
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              pixelWidth > 0, pixelHeight > 0 else {
            throw MediaToolsError.unsupported("Could not read image dimensions.")
        }

        // Thumbnail decoding downsamples during decode (bounded memory on
        // huge photos) and, with transform, applies EXIF orientation.
        let longestSide = max(pixelWidth, pixelHeight)
        let cap = min(maxDimension ?? longestSide, longestSide)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: cap,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw MediaToolsError.unsupported("Could not decode \"\(url.lastPathComponent)\".")
        }

        let flattened = flattenOntoWhite(decoded) ?? decoded
        let clampedQuality = min(max(quality, 0.0), 1.0)
        guard let jpeg = UIImage(cgImage: flattened)
            .jpegData(compressionQuality: CGFloat(clampedQuality)) else {
            throw MediaToolsError.unsupported("Could not encode JPEG output.")
        }
        let output = temporaryOutputURL(stem: url.deletingPathExtension().lastPathComponent,
                                        extension: "jpg")
        do {
            try jpeg.write(to: output, options: .atomic)
        } catch {
            throw MediaToolsError.writeFailure(error.localizedDescription)
        }
        return output
    }

    /// Crisp QR code image (integer-scaled, no interpolation blur), or
    /// `nil` for empty/overlong text.
    static func qrCodeImage(text: String) -> UIImage? {
        guard !text.isEmpty,
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }

    // MARK: - PDF

    static func pdfInfo(_ url: URL) -> (pages: Int, title: String?, bytes: Int64)? {
        guard url.isFileURL, let document = PDFDocument(url: url) else { return nil }
        let rawTitle = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        let title = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            pages: document.pageCount,
            title: (title?.isEmpty == false) ? title : nil,
            bytes: fileBytes(url)
        )
    }

    /// Merges local PDFs, in the given order, into one temporary file
    /// (`ArchiveX-….pdf`). Throws if any input is not a readable PDF
    /// with at least one page.
    static func mergePDFs(_ urls: [URL]) throws -> URL {
        guard !urls.isEmpty else {
            throw MediaToolsError.invalidInput("No PDFs to merge.")
        }
        let merged = PDFDocument()
        for url in urls {
            guard url.isFileURL else {
                throw MediaToolsError.invalidInput("PDF merging only works on local files.")
            }
            guard let document = PDFDocument(url: url), document.pageCount > 0 else {
                throw MediaToolsError.unsupported("\"\(url.lastPathComponent)\" is not a readable PDF.")
            }
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                // Copy so pages are not pulled out of the source document.
                let copy = (page.copy() as? PDFPage) ?? page
                merged.insert(copy, at: merged.pageCount)
            }
        }
        guard merged.pageCount > 0, let data = merged.dataRepresentation() else {
            throw MediaToolsError.unsupported("Merged PDF could not be produced.")
        }
        let output = temporaryOutputURL(stem: "merged", extension: "pdf")
        do {
            try data.write(to: output, options: .atomic)
        } catch {
            throw MediaToolsError.writeFailure(error.localizedDescription)
        }
        return output
    }

    /// Extracts embedded text from up to `maxPages` pages. Returns `nil`
    /// for unreadable PDFs and for PDFs with no extractable text (for
    /// example scanned pages — no OCR is performed), and `""` when
    /// `maxPages` is not positive.
    static func pdfText(_ url: URL, maxPages: Int) -> String? {
        guard url.isFileURL, let document = PDFDocument(url: url) else { return nil }
        guard maxPages > 0 else { return "" }
        var chunks: [String] = []
        for index in 0..<min(maxPages, document.pageCount) {
            if let text = document.page(at: index)?.string?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                chunks.append(text)
            }
        }
        let joined = chunks.joined(separator: "\n\n")
        return joined.isEmpty ? nil : joined
    }

    // MARK: - Audio / video

    /// Duration, displayed video size (preferred transform applied;
    /// `0 × 0` when there is no video track), and track presence for a
    /// local media file. Returns `nil` for non-file URLs and files
    /// AVFoundation cannot read any track from.
    static func mediaInfo(_ url: URL) async
        -> (durationSeconds: Double, width: Int, height: Int, hasAudio: Bool, hasVideo: Bool)? {
        guard url.isFileURL else { return nil }
        let asset = AVURLAsset(url: url)
        do {
            async let duration = asset.load(.duration)
            async let tracks = asset.load(.tracks)
            let (loadedDuration, loadedTracks) = try await (duration, tracks)
            guard !loadedTracks.isEmpty else { return nil }

            let hasAudio = loadedTracks.contains { $0.mediaType == .audio }
            let hasVideo = loadedTracks.contains { $0.mediaType == .video }

            var width = 0
            var height = 0
            if let videoTrack = loadedTracks.first(where: { $0.mediaType == .video }) {
                let naturalSize = try await videoTrack.load(.naturalSize)
                let transform = try await videoTrack.load(.preferredTransform)
                let displayed = CGRect(origin: .zero, size: naturalSize).applying(transform)
                width = Int(abs(displayed.width).rounded())
                height = Int(abs(displayed.height).rounded())
            }

            let seconds = CMTimeGetSeconds(loadedDuration)
            return (
                durationSeconds: seconds.isFinite ? max(seconds, 0) : 0,
                width: width,
                height: height,
                hasAudio: hasAudio,
                hasVideo: hasVideo
            )
        } catch {
            return nil
        }
    }

    // MARK: - M3U / HLS playlist text

    /// Offline inspection of playlist *text* (M3U or HLS). Nothing is
    /// fetched: variant URIs are returned exactly as written.
    ///
    /// - `segments`: media segment URIs (after `#EXTINF`); for a plain
    ///   M3U with no HLS tags, bare URI lines count as segments.
    /// - `variants`: variant playlist URIs from a master playlist
    ///   (after `#EXT-X-STREAM-INF`).
    /// - `isEncrypted`: an `#EXT-X-KEY` / `#EXT-X-SESSION-KEY` whose
    ///   `METHOD` is not `NONE`.
    /// - `totalDuration`: sum of `#EXTINF` durations in seconds.
    static func playlistInfo(_ text: String)
        -> (segments: Int, variants: [String], isEncrypted: Bool, totalDuration: Double) {
        var segmentCount = 0
        var bareURICount = 0
        var variants: [String] = []
        var isEncrypted = false
        var totalDuration = 0.0
        var sawSegmentTag = false
        var sawVariantTag = false
        var expectVariantURI = false
        var expectSegmentURI = false

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("#") {
                if line.hasPrefix("#EXT-X-STREAM-INF") {
                    sawVariantTag = true
                    expectVariantURI = true
                    expectSegmentURI = false
                } else if line.hasPrefix("#EXTINF") {
                    sawSegmentTag = true
                    expectSegmentURI = true
                    expectVariantURI = false
                    if let colon = line.firstIndex(of: ":") {
                        let rest = line[line.index(after: colon)...]
                        let number = rest.prefix { $0 != "," }
                        if let duration = Double(number.trimmingCharacters(in: .whitespaces)),
                           duration.isFinite, duration > 0 {
                            totalDuration += duration
                        }
                    }
                } else if line.hasPrefix("#EXT-X-KEY") || line.hasPrefix("#EXT-X-SESSION-KEY") {
                    if let method = attributeValue(named: "METHOD", in: line),
                       method.uppercased() != "NONE" {
                        isEncrypted = true
                    }
                } else {
                    expectVariantURI = false
                    expectSegmentURI = false
                }
                continue
            }

            // A URI line.
            if expectVariantURI {
                variants.append(line)
            } else if expectSegmentURI {
                segmentCount += 1
            } else {
                bareURICount += 1
            }
            expectVariantURI = false
            expectSegmentURI = false
        }

        // Plain M3U (no HLS segment/variant tags): bare URIs are segments.
        if !sawSegmentTag && !sawVariantTag {
            segmentCount = bareURICount
        }
        return (
            segments: segmentCount,
            variants: variants,
            isEncrypted: isEncrypted,
            totalDuration: totalDuration
        )
    }

    // MARK: - Helpers

    private static func fileBytes(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values?.fileSize {
            return Int64(size)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func temporaryOutputURL(stem: String, extension ext: String) -> URL {
        let cleaned = String(
            stem.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.prefix(40))
        let base = cleaned.isEmpty ? "output" : cleaned
        let name = "ArchiveX-\(base)-\(UUID().uuidString).\(ext)"
        return FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }

    private static func formatName(forTypeIdentifier identifier: String?) -> String {
        switch identifier {
        case "public.jpeg": return "JPEG"
        case "public.png": return "PNG"
        case "public.heic": return "HEIC"
        case "public.heif": return "HEIF"
        case "public.avif": return "AVIF"
        case "com.compuserve.gif": return "GIF"
        case "public.tiff": return "TIFF"
        case "com.microsoft.bmp": return "BMP"
        case "org.webmproject.webp": return "WebP"
        case "public.svg-image": return "SVG"
        case .some(let other):
            let tail = other.split(separator: ".").last.map(String.init) ?? other
            return tail.uppercased()
        case .none:
            return "Unknown"
        }
    }

    /// Composites an image with alpha onto white so JPEG encoding does
    /// not turn transparency black. Returns `nil` when no flattening is
    /// needed or the bitmap context cannot be created.
    private static func flattenOntoWhite(_ image: CGImage) -> CGImage? {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return nil
        default:
            break
        }
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// Reads `NAME=value` from an HLS tag line, honoring quoted values
    /// that may contain commas.
    private static func attributeValue(named name: String, in line: String) -> String? {
        guard let nameRange = line.range(of: name + "=") else { return nil }
        let rest = line[nameRange.upperBound...]
        if rest.hasPrefix("\"") {
            let afterQuote = rest.dropFirst()
            guard let end = afterQuote.firstIndex(of: "\"") else { return nil }
            return String(afterQuote[..<end])
        }
        return String(rest.prefix { $0 != "," })
            .trimmingCharacters(in: .whitespaces)
    }
}
