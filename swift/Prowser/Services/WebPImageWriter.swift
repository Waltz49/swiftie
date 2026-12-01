import CoreGraphics
import Foundation
import WebP
import libwebp

/// WebP encoding via libwebp. macOS ImageIO can decode WebP but cannot create WebP destinations.
enum WebPImageWriter {
    enum WriteError: LocalizedError {
        case muxFailed

        var errorDescription: String? {
            switch self {
            case .muxFailed: return "Failed to write WebP metadata"
            }
        }
    }

    static func write(
        image: CGImage,
        to url: URL,
        sourcePathForMetadata: String? = nil,
        metadataExifTiff: Data? = nil,
        lossless: Bool = false,
        compressionMethod: Int = 6,
        inputIsCanonicalRGBA8: Bool = false,
        atomicWrite: Bool = true
    ) throws {
        let raster = inputIsCanonicalRGBA8
            ? image
            : canonicalRGBA8Image(from: image)
        let encoded = try encode(
            raster,
            lossless: lossless,
            compressionMethod: compressionMethod
        )

        var output = encoded
        let exifChunk = metadataExifTiff
            ?? sourcePathForMetadata.flatMap { extractExifChunk(from: $0) }
        if let exifChunk {
            output = try muxExifChunk(into: encoded, exif: exifChunk)
        }

        try output.write(to: url, options: atomicWrite ? .atomic : [])
    }

    private static func encode(
        _ image: CGImage,
        lossless: Bool,
        compressionMethod: Int
    ) throws -> Data {
        let encoder = WebPEncoder()
        var config = WebPEncoderConfig.preset(.picture, quality: 95)
        config.method = max(0, min(6, compressionMethod))
        config.threadLevel = 1
        if lossless {
            config.lossless = 1
        }
        return try encoder.encode(RGBA: image, config: config)
    }

    /// Normalize arbitrary CGImage channel layouts before passing bytes to `WebPPictureImportRGBA`.
    private static func canonicalRGBA8Image(from image: CGImage) -> CGImage {
        let width = image.width
        let height = image.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return image
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private static func extractExifChunk(from path: String) -> Data? {
        guard let fileData = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return extractExifChunk(from: fileData)
    }

    static func extractXMPChunk(from webpData: Data) -> Data? {
        webpData.withUnsafeBytes { rawBuffer -> Data? in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var input = WebPData(bytes: base, size: webpData.count)
            guard let mux = WebPMuxCreate(&input, 1) else { return nil }
            defer { WebPMuxDelete(mux) }

            var chunk = WebPData()
            let status = "XMP ".withCString { fourcc in
                WebPMuxGetChunk(mux, fourcc, &chunk)
            }
            guard status == WEBP_MUX_OK, chunk.size > 0, let chunkBytes = chunk.bytes else { return nil }
            return Data(bytes: chunkBytes, count: chunk.size)
        }
    }

    static func dataWithReplacedXMPChunk(webpData: Data, xmp: Data) throws -> Data {
        try muxXMPChunk(into: webpData, xmp: xmp)
    }

    static func dataWithoutXMPChunk(webpData: Data) throws -> Data {
        var assembled = Data()
        let muxError: WebPMuxError = webpData.withUnsafeBytes { webpBuffer in
            guard let webpBase = webpBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return WEBP_MUX_INVALID_ARGUMENT
            }
            var webpInput = WebPData(bytes: webpBase, size: webpData.count)
            guard let mux = WebPMuxCreate(&webpInput, 1) else {
                return WEBP_MUX_BAD_DATA
            }
            defer { WebPMuxDelete(mux) }

            guard "XMP ".withCString({ WebPMuxDeleteChunk(mux, $0) }) == WEBP_MUX_OK else {
                return WEBP_MUX_NOT_FOUND
            }

            var output = WebPData()
            guard WebPMuxAssemble(mux, &output) == WEBP_MUX_OK, let outBytes = output.bytes else {
                return WEBP_MUX_BAD_DATA
            }
            assembled = Data(bytes: outBytes, count: output.size)
            WebPDataClear(&output)
            return WEBP_MUX_OK
        }
        guard muxError == WEBP_MUX_OK || muxError == WEBP_MUX_NOT_FOUND else {
            throw WriteError.muxFailed
        }
        return muxError == WEBP_MUX_NOT_FOUND ? webpData : assembled
    }

    static func extractExifChunk(from webpData: Data) -> Data? {
        webpData.withUnsafeBytes { rawBuffer -> Data? in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var input = WebPData(bytes: base, size: webpData.count)
            guard let mux = WebPMuxCreate(&input, 1) else { return nil }
            defer { WebPMuxDelete(mux) }

            var chunk = WebPData()
            let status = "EXIF".withCString { fourcc in
                WebPMuxGetChunk(mux, fourcc, &chunk)
            }
            guard status == WEBP_MUX_OK, chunk.size > 0, let chunkBytes = chunk.bytes else { return nil }
            return Data(bytes: chunkBytes, count: chunk.size)
        }
    }
    static func dataWithReplacedExifChunk(webpData: Data, exifTiff: Data) throws -> Data {
        try muxExifChunk(into: webpData, exif: exifTiff)
    }

    /// Remove the WebP ``EXIF`` chunk (e.g. after clearing the only metadata tag).
    static func dataWithoutExifChunk(webpData: Data) throws -> Data {
        var assembled = Data()
        let muxError: WebPMuxError = webpData.withUnsafeBytes { webpBuffer in
            guard let webpBase = webpBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return WEBP_MUX_INVALID_ARGUMENT
            }
            var webpInput = WebPData(bytes: webpBase, size: webpData.count)
            guard let mux = WebPMuxCreate(&webpInput, 1) else {
                return WEBP_MUX_BAD_DATA
            }
            defer { WebPMuxDelete(mux) }

            guard "EXIF".withCString({ WebPMuxDeleteChunk(mux, $0) }) == WEBP_MUX_OK else {
                return WEBP_MUX_NOT_FOUND
            }

            var output = WebPData()
            guard WebPMuxAssemble(mux, &output) == WEBP_MUX_OK, let outBytes = output.bytes else {
                return WEBP_MUX_BAD_DATA
            }
            assembled = Data(bytes: outBytes, count: output.size)
            WebPDataClear(&output)
            return WEBP_MUX_OK
        }
        guard muxError == WEBP_MUX_OK || muxError == WEBP_MUX_NOT_FOUND else {
            throw WriteError.muxFailed
        }
        return muxError == WEBP_MUX_NOT_FOUND ? webpData : assembled
    }

    private static func muxXMPChunk(into webpData: Data, xmp: Data) throws -> Data {
        var assembled = Data()
        let muxError: WebPMuxError = webpData.withUnsafeBytes { webpBuffer in
            xmp.withUnsafeBytes { xmpBuffer in
                guard let webpBase = webpBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let xmpBase = xmpBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return WEBP_MUX_INVALID_ARGUMENT
                }
                var webpInput = WebPData(bytes: webpBase, size: webpData.count)
                guard let mux = WebPMuxCreate(&webpInput, 1) else {
                    return WEBP_MUX_BAD_DATA
                }
                defer { WebPMuxDelete(mux) }

                var xmpData = WebPData(bytes: xmpBase, size: xmp.count)
                guard "XMP ".withCString({ WebPMuxSetChunk(mux, $0, &xmpData, 1) }) == WEBP_MUX_OK else {
                    return WEBP_MUX_BAD_DATA
                }

                var output = WebPData()
                guard WebPMuxAssemble(mux, &output) == WEBP_MUX_OK, let outBytes = output.bytes else {
                    return WEBP_MUX_BAD_DATA
                }
                assembled = Data(bytes: outBytes, count: output.size)
                WebPDataClear(&output)
                return WEBP_MUX_OK
            }
        }
        guard muxError == WEBP_MUX_OK else { throw WriteError.muxFailed }
        return assembled
    }

    private static func muxExifChunk(into webpData: Data, exif: Data) throws -> Data {
        var assembled = Data()
        let muxError: WebPMuxError = webpData.withUnsafeBytes { webpBuffer in
            exif.withUnsafeBytes { exifBuffer in
                guard let webpBase = webpBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let exifBase = exifBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return WEBP_MUX_INVALID_ARGUMENT
                }
                var webpInput = WebPData(bytes: webpBase, size: webpData.count)
                guard let mux = WebPMuxCreate(&webpInput, 1) else {
                    return WEBP_MUX_BAD_DATA
                }
                defer { WebPMuxDelete(mux) }

                var exifData = WebPData(bytes: exifBase, size: exif.count)
                guard "EXIF".withCString({ WebPMuxSetChunk(mux, $0, &exifData, 1) }) == WEBP_MUX_OK else {
                    return WEBP_MUX_BAD_DATA
                }

                var output = WebPData()
                guard WebPMuxAssemble(mux, &output) == WEBP_MUX_OK, let outBytes = output.bytes else {
                    return WEBP_MUX_BAD_DATA
                }
                assembled = Data(bytes: outBytes, count: output.size)
                WebPDataClear(&output)
                return WEBP_MUX_OK
            }
        }
        guard muxError == WEBP_MUX_OK else { throw WriteError.muxFailed }
        return assembled
    }
}
