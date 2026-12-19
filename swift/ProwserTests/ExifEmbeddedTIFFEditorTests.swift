import CoreGraphics
import Foundation
@testable import Prowser
import XCTest

final class ExifEmbeddedTIFFEditorTests: XCTestCase {
    func testStripDateTimeFromWebPExifChunk() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("prowser-exif-date-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let path = directory.appendingPathComponent("dated.webp").path
        let image = try makeRGBAImage(width: 32, height: 32)
        let tiffWithDate = try makeTIFFWith0thDateTime("2021:05:06 07:08:09")
        try WebPImageWriter.write(
            image: image,
            to: URL(fileURLWithPath: path),
            metadataExifTiff: tiffWithDate,
            compressionMethod: 0,
            inputIsCanonicalRGBA8: true
        )

        XCTAssertNotNil(ExifService.exifTimestamp(path: path))
        try ExifService.deleteExifDate(path: path)
        XCTAssertNil(ExifService.exifTimestamp(path: path))
    }

    private func makeRGBAImage(width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let image = context.makeImage() else {
            throw NSError(domain: "ExifEmbeddedTIFFEditorTests", code: 1)
        }
        return image
    }

  /// Big-endian IFD0 with DateTime (tag 306) only.
    private func makeTIFFWith0thDateTime(_ value: String) throws -> Data {
        var dateBytes = Data(value.utf8)
        dateBytes.append(0)
        let dateCount = UInt32(dateBytes.count)
        let dateOffset: UInt32 = 32

        var tiff = Data()
        tiff.append(contentsOf: [0x4D, 0x4D, 0x00, 0x2A])
        let ifdOffset: UInt32 = 8
        tiff.appendBE(ifdOffset)
        tiff.appendBE(UInt16(1))
        tiff.appendIFDEntry(tag: 0x0132, type: 2, count: dateCount, valueOrOffset: dateOffset)
        tiff.appendBE(UInt32(0))
        while tiff.count < Int(dateOffset) {
            tiff.append(0)
        }
        tiff.append(dateBytes)
        return tiff
    }
}

private extension Data {
    mutating func appendBE(_ value: UInt16) {
        var v = value.bigEndian
        append(Data(bytes: &v, count: 2))
    }

    mutating func appendBE(_ value: UInt32) {
        var v = value.bigEndian
        append(Data(bytes: &v, count: 4))
    }

    mutating func appendIFDEntry(tag: UInt16, type: UInt16, count: UInt32, valueOrOffset: UInt32) {
        appendBE(tag)
        appendBE(type)
        appendBE(count)
        appendBE(valueOrOffset)
    }
}