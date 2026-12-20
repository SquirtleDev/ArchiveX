import Foundation
import Compression
import zlib
import libzstd

/// Progress callback: fraction 0...1 (or -1 when indeterminate) and a label.
typealias ArchiveProgressHandler = (Double, String) -> Void

enum StreamCodec: String, CaseIterable {
    case gzip = "gz"
    case xz = "xz"
    case zstd = "zst"
    case lz4 = "lz4"
    case brotli = "br"

    var displayName: String {
        switch self {
        case .gzip: return "gzip"
        case .xz: return "XZ"
        case .zstd: return "Zstandard"
        case .lz4: return "LZ4 frame"
        case .brotli: return "Brotli"
        }
    }
}

/// Single-stream codecs (one file in, one file out). TAR variants are built by
/// piping a TAR archive through these codecs in ArchiveService.
enum StreamCompression {
    private static let chunkSize = 256 * 1024  // bounded buffers: peak RAM stays flat on huge files

    static func compressFile(_ source: URL, to destination: URL, codec: StreamCodec,
                             progress: ArchiveProgressHandler? = nil) throws {
        try transform(source, to: destination, codec: codec, compress: true, progress: progress)
    }

    static func decompressFile(_ source: URL, to destination: URL, codec: StreamCodec,
                               progress: ArchiveProgressHandler? = nil) throws {
        try transform(source, to: destination, codec: codec, compress: false, progress: progress)
    }

    private static func transform(_ source: URL, to destination: URL, codec: StreamCodec,
                                  compress: Bool, progress: ArchiveProgressHandler?) throws {
        let manager = FileManager.default
        let total = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard manager.createFile(atPath: destination.path, contents: nil) else {
            throw ArchiveServiceError.outputExists
        }
        do {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }

            var processed: Int64 = 0
            func report(_ label: String) {
                let fraction = total > 0 ? min(1, Double(processed) / Double(total)) : -1
                progress?(fraction, label)
            }
            func nextChunk() throws -> Data {
                try Task.checkCancellation()
                let data = try input.read(upToCount: chunkSize) ?? Data()
                processed += Int64(data.count)
                report(compress ? "Compressing \(codec.displayName)" : "Decompressing \(codec.displayName)")
                return data
            }

            switch codec {
            case .gzip:
                try gzipTransform(nextChunk: nextChunk, output: output, compress: compress)
            case .zstd:
                try zstdTransform(nextChunk: nextChunk, output: output, compress: compress)
            case .xz, .lz4, .brotli:
                let algorithm: Algorithm
                switch codec {
                case .xz: algorithm = .lzma      // Apple LZMA is LZMA2 in an XZ container.
                case .lz4: algorithm = .lz4      // LZ4 frame format.
                default: algorithm = .brotli
                }
                try filterTransform(nextChunk: nextChunk, output: output,
                                    algorithm: algorithm, compress: compress)
            }
            try output.synchronize()
            progress?(1, compress ? "Compressed" : "Decompressed")
        } catch {
            try? manager.removeItem(at: destination)
            if error is CancellationError { throw error }
            if let serviceError = error as? ArchiveServiceError { throw serviceError }
            throw ArchiveServiceError.operationFailed(
                "\(compress ? "Compression" : "Decompression") failed for \(codec.displayName). The stream may be damaged or use an unsupported variant. Details: \(error.localizedDescription)")
        }
    }

    // MARK: - gzip / raw DEFLATE via zlib

    private static func gzipTransform(nextChunk: () throws -> Data, output: FileHandle, compress: Bool) throws {
        var stream = z_stream()
        let status: Int32
        if compress {
            status = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, MAX_WBITS + 16,
                                   MAX_MEM_LEVEL, Z_DEFAULT_STRATEGY, ZLIB_VERSION,
                                   Int32(MemoryLayout<z_stream>.size))
        } else {
            // 32 = auto-detect gzip or zlib header.
            status = inflateInit2_(&stream, MAX_WBITS + 32, ZLIB_VERSION,
                                   Int32(MemoryLayout<z_stream>.size))
        }
        guard status == Z_OK else {
            throw ArchiveServiceError.operationFailed("zlib could not start (code \(status)).")
        }
        defer { if compress { deflateEnd(&stream) } else { inflateEnd(&stream) } }

        var outBuffer = [UInt8](repeating: 0, count: chunkSize)
        var finished = false
        while !finished {
            let chunk = try nextChunk()
            let isLast = chunk.isEmpty
            try chunk.withUnsafeBytes { raw in
                stream.next_in = UnsafeMutablePointer<Bytef>(
                    mutating: raw.baseAddress?.assumingMemoryBound(to: Bytef.self))
                stream.avail_in = uInt(chunk.count)
                repeat {
                    let produced: Int = try outBuffer.withUnsafeMutableBytes { outRaw in
                        stream.next_out = outRaw.baseAddress?.assumingMemoryBound(to: Bytef.self)
                        stream.avail_out = uInt(chunkSize)
                        let result = compress
                            ? deflate(&stream, isLast ? Z_FINISH : Z_NO_FLUSH)
                            : inflate(&stream, Z_NO_FLUSH)
                        if compress {
                            guard result == Z_OK || result == Z_STREAM_END || result == Z_BUF_ERROR else {
                                throw ArchiveServiceError.operationFailed("gzip compression failed (zlib code \(result)).")
                            }
                            if result == Z_STREAM_END { finished = true }
                        } else {
                            guard result == Z_OK || result == Z_STREAM_END else {
                                throw ArchiveServiceError.operationFailed("gzip decompression failed; the stream is damaged (zlib code \(result)).")
                            }
                            if result == Z_STREAM_END { finished = true }
                        }
                        return chunkSize - Int(stream.avail_out)
                    }
                    if produced > 0 { try output.write(contentsOf: Data(outBuffer[0..<produced])) }
                } while stream.avail_out == 0 && !finished
            }
            if isLast && !finished {
                if compress {
                    throw ArchiveServiceError.operationFailed("gzip compression did not finish.")
                }
                throw ArchiveServiceError.operationFailed("The gzip stream ended early; the file is truncated.")
            }
        }
    }

    /// Raw DEFLATE inflate for ZIP entries. Returns nil on corrupt data.
    static func inflateRaw(_ data: Data, expectedSize: Int) -> Data? {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION,
                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var output = Data(count: expectedSize)
        let result: Int32 = data.withUnsafeBytes { rawIn in
            output.withUnsafeMutableBytes { rawOut in
                stream.next_in = UnsafeMutablePointer<Bytef>(
                    mutating: rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self))
                stream.avail_in = uInt(data.count)
                stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                stream.avail_out = uInt(expectedSize)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END || (result == Z_OK && stream.avail_out == 0) else { return nil }
        return output
    }

    // MARK: - Zstandard via bundled libzstd streaming API

    private static func zstdTransform(nextChunk: () throws -> Data, output: FileHandle, compress: Bool) throws {
        if compress {
            guard let cstream = ZSTD_createCStream() else {
                throw ArchiveServiceError.operationFailed("Zstandard encoder could not start.")
            }
            defer { ZSTD_freeCStream(cstream) }
            guard ZSTD_isError(ZSTD_initCStream(cstream, 3)) == 0 else {
                throw ArchiveServiceError.operationFailed("Zstandard encoder could not initialize.")
            }
            var outBuffer = [UInt8](repeating: 0, count: chunkSize)
            var done = false
            while !done {
                let chunk = try nextChunk()
                let isLast = chunk.isEmpty
                try chunk.withUnsafeBytes { raw in
                    var inBuffer = ZSTD_inBuffer(src: raw.baseAddress, size: chunk.count, pos: 0)
                    repeat {
                        let produced: Int = try outBuffer.withUnsafeMutableBytes { outRaw in
                            var zOut = ZSTD_outBuffer(dst: outRaw.baseAddress, size: chunkSize, pos: 0)
                            let remaining = ZSTD_compressStream2(
                                cstream, &zOut, &inBuffer, isLast ? ZSTD_e_end : ZSTD_e_continue)
                            guard ZSTD_isError(remaining) == 0 else {
                                throw ArchiveServiceError.operationFailed("Zstandard compression failed.")
                            }
                            if isLast && remaining == 0 { done = true }
                            return zOut.pos
                        }
                        if produced > 0 { try output.write(contentsOf: Data(outBuffer[0..<produced])) }
                    } while inBuffer.pos < inBuffer.size || (isLast && !done)
                }
            }
        } else {
            guard let dstream = ZSTD_createDStream() else {
                throw ArchiveServiceError.operationFailed("Zstandard decoder could not start.")
            }
            defer { ZSTD_freeDStream(dstream) }
            guard ZSTD_isError(ZSTD_initDStream(dstream)) == 0 else {
                throw ArchiveServiceError.operationFailed("Zstandard decoder could not initialize.")
            }
            var outBuffer = [UInt8](repeating: 0, count: chunkSize)
            var sawFrameEnd = false
            while true {
                let chunk = try nextChunk()
                if chunk.isEmpty { break }
                try chunk.withUnsafeBytes { raw in
                    var inBuffer = ZSTD_inBuffer(src: raw.baseAddress, size: chunk.count, pos: 0)
                    while inBuffer.pos < inBuffer.size {
                        let produced: Int = try outBuffer.withUnsafeMutableBytes { outRaw in
                            var zOut = ZSTD_outBuffer(dst: outRaw.baseAddress, size: chunkSize, pos: 0)
                            let hint = ZSTD_decompressStream(dstream, &zOut, &inBuffer)
                            guard ZSTD_isError(hint) == 0 else {
                                throw ArchiveServiceError.operationFailed("Zstandard decompression failed; the stream is damaged.")
                            }
                            sawFrameEnd = hint == 0
                            return zOut.pos
                        }
                        if produced > 0 { try output.write(contentsOf: Data(outBuffer[0..<produced])) }
                    }
                }
            }
            guard sawFrameEnd else {
                throw ArchiveServiceError.operationFailed("The Zstandard stream ended early; the file is truncated.")
            }
        }
    }

    // MARK: - XZ / LZ4 frame / Brotli via Apple Compression filters

    private static func filterTransform(nextChunk: () throws -> Data, output: FileHandle,
                                        algorithm: Algorithm, compress: Bool) throws {
        var writeError: Error?
        let filter = try OutputFilter(compress ? .compress : .decompress, using: algorithm,
                                      bufferCapacity: chunkSize) { data in
            guard let data, !data.isEmpty else { return }
            do { try output.write(contentsOf: data) } catch { writeError = error }
        }
        while true {
            let chunk = try nextChunk()
            if chunk.isEmpty { break }
            try filter.write(chunk)
            if let writeError { throw writeError }
        }
        try filter.finalize()
        if let writeError { throw writeError }
    }
}
