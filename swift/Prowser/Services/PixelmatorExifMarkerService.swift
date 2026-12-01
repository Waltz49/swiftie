import Darwin
import Foundation
import ImageIO

/// Detects and removes the harmless EXIF tags Pixelmator Pro adds to otherwise metadata-light files.
///
/// The TIFF directory is edited in place without decoding or re-encoding image pixels.
enum PixelmatorExifMarkerService {
    struct Markers: Equatable {
        let labels: [String]
    }

    private static let orientationTag: UInt16 = 0x0112
    private static let softwareTag: UInt16 = 0x0131
    static func markers(for path: String) -> Markers? {
        guard ExifService.canWriteExif(path: path),
              FileManager.default.fileExists(atPath: path),
              let tiff = embeddedTIFF(path: path),
              let fields = markerFields(in: tiff) else {
            return nil
        }

        let displayedSoftware = ExifService.loadRecord(for: path).software
        let effectiveSoftware = fields.software ?? displayedSoftware
        let hasNormalOrientation = fields.orientation == 1
        let hasPixelmatorSoftware = effectiveSoftware.map(isPixelmatorSoftware) == true
        guard hasNormalOrientation || hasPixelmatorSoftware else { return nil }
        guard fields.orientation == nil || hasNormalOrientation else { return nil }
        guard effectiveSoftware == nil || hasPixelmatorSoftware else { return nil }
        // A Pixelmator Software value definitively identifies the marker and can be removed while
        // preserving dates and other metadata. Keep the stricter lightweight-EXIF rule when the
        // only evidence is Orientation: Normal, since that tag is also written by cameras.
        if !hasPixelmatorSoftware {
            guard !hasDisplayedMetadataBeyondMarkers(path: path) else { return nil }
        }

        var labels: [String] = []
        if hasNormalOrientation {
            labels.append("Orientation: Normal")
        }
        if hasPixelmatorSoftware, let software = effectiveSoftware {
            labels.append("Software: \(software)")
        }
        return labels.isEmpty ? nil : Markers(labels: labels)
    }

    @discardableResult
    static func removeMarkers(from path: String) throws -> Bool {
        guard markers(for: path) != nil else { return false }
        let url = URL(fileURLWithPath: path)
        let original = try Data(contentsOf: url)
        var output = original
        var fileChanged = false

        if var tiff = embeddedTIFF(from: output), removeMarkerEntries(from: &tiff.data) {
            output = try applyEmbeddedTIFF(tiff, to: output)
            fileChanged = true
        }

        if url.pathExtension.lowercased() == "webp", try stripPixelmatorCreatorToolFromWebP(&output) {
            fileChanged = true
        }

        guard fileChanged else { return false }

        var fileStat = stat()
        let hasStat = path.withCString { lstat($0, &fileStat) == 0 }
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".prowser-pixelmator-markers-\(UUID().uuidString)")
            .appendingPathExtension(url.pathExtension)
        defer { try? FileManager.default.removeItem(at: temp) }
        try output.write(to: temp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        if hasStat {
            var times = [fileStat.st_atimespec, fileStat.st_mtimespec]
            _ = times.withUnsafeMutableBufferPointer {
                utimensat(AT_FDCWD, path, $0.baseAddress, 0)
            }
        }
        return markers(for: path) == nil
    }

    private static func hasDisplayedMetadataBeyondMarkers(path: String) -> Bool {
        let record = ExifService.loadRecord(for: path)
        if record.exifDate != nil
            || record.camera != nil
            || (record.orientation != nil && record.orientation != "Normal")
            || record.lens != nil
            || record.location != nil
            || record.exposure != nil
            || record.aperture != nil
            || record.iso != nil
            || record.focalLength != nil
            || record.artist != nil
            || !record.extraFields.isEmpty {
            return true
        }
        if let software = record.software,
           !isPixelmatorSoftware(software) {
            return true
        }

        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return true
        }
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        if nonEmpty(tiff[kCGImagePropertyTIFFCopyright]) {
            return true
        }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        if nonEmpty(exif[kCGImagePropertyExifLensMake])
            || nonEmpty(exif[kCGImagePropertyExifSceneType]) {
            return true
        }
        return false
    }

    private static func nonEmpty(_ value: Any?) -> Bool {
        guard let value else { return false }
        if let string = value as? String {
            return !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let data = value as? Data { return !data.isEmpty }
        return true
    }

    private struct MarkerFields {
        let orientation: Int?
        let software: String?
    }

    private static func markerFields(in tiff: Data) -> MarkerFields? {
        guard let header = tiffHeader(tiff),
              let entries = ifdEntries(in: tiff, offset: header.ifd0Offset, littleEndian: header.littleEndian) else {
            return nil
        }
        var orientation: Int?
        var software: String?
        for entry in entries {
            if entry.tag == orientationTag, entry.type == 3, entry.count == 1 {
                orientation = Int(readUInt16(tiff, entry.entryOffset + 8, littleEndian: header.littleEndian) ?? 0)
            } else if entry.tag == softwareTag, entry.type == 2 {
                guard let bytes = entryValue(in: tiff, entry: entry, littleEndian: header.littleEndian) else {
                    continue
                }
                software = String(data: bytes, encoding: .utf8)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
            }
        }
        return MarkerFields(orientation: orientation, software: software)
    }

    private static func removeMarkerEntries(from tiff: inout Data) -> Bool {
        guard let header = tiffHeader(tiff),
              let entries = ifdEntries(in: tiff, offset: header.ifd0Offset, littleEndian: header.littleEndian) else {
            return false
        }
        let removableOffsets = entries.compactMap { entry -> Int? in
            if entry.tag == orientationTag, entry.type == 3, entry.count == 1,
               readUInt16(tiff, entry.entryOffset + 8, littleEndian: header.littleEndian) == 1 {
                return entry.entryOffset
            }
            if entry.tag == softwareTag, entry.type == 2,
               let bytes = entryValue(in: tiff, entry: entry, littleEndian: header.littleEndian),
               let value = String(data: bytes, encoding: .utf8)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0")),
               isPixelmatorSoftware(value) {
                return entry.entryOffset
            }
            return nil
        }
        guard !removableOffsets.isEmpty else { return false }

        let kept = entries.filter { !removableOffsets.contains($0.entryOffset) }
            .map { Data(tiff[$0.entryOffset..<($0.entryOffset + 12)]) }
        let entriesStart = header.ifd0Offset + 2
        let oldNextIFDOffset = entriesStart + entries.count * 12
        guard oldNextIFDOffset + 4 <= tiff.count else { return false }
        let nextIFDPointer = Data(tiff[oldNextIFDOffset..<(oldNextIFDOffset + 4)])
        for (index, bytes) in kept.enumerated() {
            let destination = entriesStart + index * 12
            tiff.replaceSubrange(destination..<(destination + 12), with: bytes)
        }
        let newNextIFDOffset = entriesStart + kept.count * 12
        tiff.replaceSubrange(newNextIFDOffset..<(newNextIFDOffset + 4), with: nextIFDPointer)
        if newNextIFDOffset + 4 < oldNextIFDOffset + 4 {
            tiff.replaceSubrange(
                (newNextIFDOffset + 4)..<(oldNextIFDOffset + 4),
                with: Data(repeating: 0, count: oldNextIFDOffset - newNextIFDOffset)
            )
        }
        writeUInt16(UInt16(kept.count), to: &tiff, at: header.ifd0Offset,
                    littleEndian: header.littleEndian)
        return true
    }

    private static func isPixelmatorSoftware(_ value: String) -> Bool {
        value.range(of: "Pixelmator", options: .caseInsensitive) != nil
    }

    private static func applyEmbeddedTIFF(_ embedded: EmbeddedTIFF, to original: Data) throws -> Data {
        switch embedded.container {
        case .jpeg(let range):
            var changed = original
            changed.replaceSubrange(range, with: embedded.data)
            return changed
        case .png(let chunkOffset, let payloadRange):
            var changed = original
            changed.replaceSubrange(payloadRange, with: embedded.data)
            let crcInput = changed[(chunkOffset + 4)..<payloadRange.upperBound]
            writeUInt32BE(crc32(crcInput), to: &changed, at: payloadRange.upperBound)
            return changed
        case .webp:
            return try WebPImageWriter.dataWithReplacedExifChunk(webpData: original, exifTiff: embedded.data)
        case .tiff:
            return embedded.data
        }
    }

    /// Pixelmator Pro stamps ``Software`` via the WebP XMP ``CreatorTool`` (ImageIO surfaces it as TIFF Software).
    private static func stripPixelmatorCreatorToolFromWebP(_ webp: inout Data) throws -> Bool {
        guard let xmp = WebPImageWriter.extractXMPChunk(from: webp),
              var xml = String(data: xmp, encoding: .utf8),
              xml.localizedCaseInsensitiveContains("pixelmator") else {
            return false
        }
        let originalXML = xml
        xml = removingPixelmatorCreatorTool(from: xml)
        guard xml != originalXML else { return false }
        if xml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            webp = try WebPImageWriter.dataWithoutXMPChunk(webpData: webp)
            return true
        }
        webp = try WebPImageWriter.dataWithReplacedXMPChunk(webpData: webp, xmp: Data(xml.utf8))
        return true
    }

    private static func removingPixelmatorCreatorTool(from xml: String) -> String {
        let patterns = [
            #"<xmp:CreatorTool>[^<]*Pixelmator[^<]*</xmp:CreatorTool>\s*"#,
            #"<tiff:Software>[^<]*Pixelmator[^<]*</tiff:Software>\s*"#,
            #"<(?:\w+:)?CreatorTool>[^<]*Pixelmator[^<]*</(?:\w+:)?CreatorTool>\s*"#,
        ]
        var updated = xml
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let range = NSRange(updated.startIndex..., in: updated)
            updated = regex.stringByReplacingMatches(in: updated, range: range, withTemplate: "")
        }
        return updated
    }

    private struct TIFFHeader {
        let littleEndian: Bool
        let ifd0Offset: Int
    }

    private struct IFDEntry {
        let tag: UInt16
        let type: UInt16
        let count: Int
        let valueOffset: Int
        let entryOffset: Int
    }

    private static func tiffHeader(_ data: Data) -> TIFFHeader? {
        guard data.count >= 8 else { return nil }
        let littleEndian: Bool
        if data.prefix(2) == Data([0x49, 0x49]) {
            littleEndian = true
        } else if data.prefix(2) == Data([0x4D, 0x4D]) {
            littleEndian = false
        } else {
            return nil
        }
        guard readUInt16(data, 2, littleEndian: littleEndian) == 42,
              let offset = readUInt32(data, 4, littleEndian: littleEndian),
              Int(offset) + 2 <= data.count else {
            return nil
        }
        return TIFFHeader(littleEndian: littleEndian, ifd0Offset: Int(offset))
    }

    private static func ifdEntries(in data: Data, offset: Int, littleEndian: Bool) -> [IFDEntry]? {
        guard let count = readUInt16(data, offset, littleEndian: littleEndian), count <= 1024 else { return nil }
        var result: [IFDEntry] = []
        for index in 0..<Int(count) {
            let entryOffset = offset + 2 + index * 12
            guard entryOffset + 12 <= data.count,
                  let tag = readUInt16(data, entryOffset, littleEndian: littleEndian),
                  let type = readUInt16(data, entryOffset + 2, littleEndian: littleEndian),
                  let rawCount = readUInt32(data, entryOffset + 4, littleEndian: littleEndian),
                  let rawOffset = readUInt32(data, entryOffset + 8, littleEndian: littleEndian) else {
                return nil
            }
            result.append(IFDEntry(
                tag: tag,
                type: type,
                count: Int(rawCount),
                valueOffset: Int(rawOffset),
                entryOffset: entryOffset
            ))
        }
        return result
    }

    private static func entryValue(in data: Data, entry: IFDEntry, littleEndian: Bool) -> Data? {
        let byteCount: Int
        switch entry.type {
        case 1, 2, 7: byteCount = entry.count
        case 3: byteCount = entry.count * 2
        case 4, 9: byteCount = entry.count * 4
        case 5, 10: byteCount = entry.count * 8
        default: return nil
        }
        guard byteCount >= 0, byteCount <= 16 * 1024 * 1024 else { return nil }
        let start = byteCount <= 4 ? entry.entryOffset + 8 : entry.valueOffset
        guard start >= 0, start + byteCount <= data.count else { return nil }
        return Data(data[start..<(start + byteCount)])
    }

    private enum Container {
        case jpeg(Range<Int>)
        case png(chunkOffset: Int, payloadRange: Range<Int>)
        case webp
        case tiff
    }

    private struct EmbeddedTIFF {
        var data: Data
        let container: Container
    }

    private static func embeddedTIFF(path: String) -> Data? {
        guard let file = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return embeddedTIFF(from: file)?.data
    }

    private static func embeddedTIFF(from file: Data) -> EmbeddedTIFF? {
        if file.count >= 2, file[0] == 0xFF, file[1] == 0xD8 {
            var index = 2
            while index + 4 <= file.count {
                guard file[index] == 0xFF else { return nil }
                let marker = file[index + 1]
                if marker == 0xDA || marker == 0xD9 { break }
                let length = Int(file[index + 2]) << 8 | Int(file[index + 3])
                guard length >= 2, index + 2 + length <= file.count else { return nil }
                if marker == 0xE1, length >= 8 {
                    let payload = index + 4
                    if file[payload..<(payload + 6)] == Data("Exif\0\0".utf8) {
                        let range = (payload + 6)..<(index + 2 + length)
                        return EmbeddedTIFF(data: Data(file[range]), container: .jpeg(range))
                    }
                }
                index += 2 + length
            }
            return nil
        }
        if file.count >= 8, file.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            var offset = 8
            while offset + 12 <= file.count {
                let length = Int(readUInt32BE(file, offset))
                let end = offset + 12 + length
                guard end <= file.count else { return nil }
                if file[(offset + 4)..<(offset + 8)] == Data("eXIf".utf8) {
                    let range = (offset + 8)..<(offset + 8 + length)
                    return EmbeddedTIFF(
                        data: Data(file[range]),
                        container: .png(chunkOffset: offset + 4, payloadRange: range)
                    )
                }
                offset = end
            }
            return nil
        }
        if file.count >= 12,
           file.prefix(4) == Data("RIFF".utf8),
           file[8..<12] == Data("WEBP".utf8),
           let exif = WebPImageWriter.extractExifChunk(from: file) {
            return EmbeddedTIFF(data: exif, container: .webp)
        }
        if tiffHeader(file) != nil {
            return EmbeddedTIFF(data: file, container: .tiff)
        }
        return nil
    }

    private static func readUInt16(_ data: Data, _ offset: Int, littleEndian: Bool) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        if littleEndian {
            return UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
        }
        return UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
    }

    private static func readUInt32(_ data: Data, _ offset: Int, littleEndian: Bool) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        if littleEndian {
            return UInt32(data[offset])
                | UInt32(data[offset + 1]) << 8
                | UInt32(data[offset + 2]) << 16
                | UInt32(data[offset + 3]) << 24
        }
        return UInt32(data[offset]) << 24
            | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8
            | UInt32(data[offset + 3])
    }

    private static func readUInt32BE(_ data: Data, _ offset: Int) -> UInt32 {
        readUInt32(data, offset, littleEndian: false) ?? 0
    }

    private static func writeUInt16(_ value: UInt16, to data: inout Data, at offset: Int, littleEndian: Bool) {
        if littleEndian {
            data[offset] = UInt8(value & 0xFF)
            data[offset + 1] = UInt8(value >> 8)
        } else {
            data[offset] = UInt8(value >> 8)
            data[offset + 1] = UInt8(value & 0xFF)
        }
    }

    private static func writeUInt32BE(_ value: UInt32, to data: inout Data, at offset: Int) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    private static func crc32(_ data: Data.SubSequence) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xEDB8_8320 : 0)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
