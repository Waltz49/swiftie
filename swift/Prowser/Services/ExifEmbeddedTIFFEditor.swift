import Foundation

/// Edit embedded TIFF EXIF blobs (WebP EXIF chunk, PNG ``eXIf``, JPEG APP1 payload) without ImageIO encode.
enum ExifEmbeddedTIFFEditor {
    private static let maxIFDEntries = 256
    private static let maxTagByteCount = 16 * 1024 * 1024
    private static let tagDateTime0th: UInt16 = 0x0132
    private static let tagExifIFD: UInt16 = 0x8769
    private static let tagGPSIFD: UInt16 = 0x8825
    private static let tagDateTimeOriginal: UInt16 = 0x9003
    private static let tagDateTimeDigitized: UInt16 = 0x9004

    /// DateTimeOriginal, DateTimeDigitized, Image DateTime (Python ``DATE_TIME_TAG_IDS`` order).
    static func exifDateTimeString(fromEmbeddedTIFF tiff: Data) -> String? {
        guard isValidTIFFHeader(tiff),
              let ifd0Raw = readUInt32(tiff, 4, littleEndian: tiffIsLittleEndian(tiff)) else {
            return nil
        }
        let littleEndian = tiffIsLittleEndian(tiff)
        let ifd0 = Int(ifd0Raw)
        if let exifIFD = pointerOffset(in: tiff, ifdOffset: ifd0, tag: tagExifIFD, littleEndian: littleEndian) {
            for tag in [tagDateTimeOriginal, tagDateTimeDigitized] {
                if let value = asciiTagValue(in: tiff, ifdOffset: exifIFD, tag: tag, littleEndian: littleEndian) {
                    return value
                }
            }
        }
        return asciiTagValue(in: tiff, ifdOffset: ifd0, tag: tagDateTime0th, littleEndian: littleEndian)
    }

    /// Remove date/time tags; returns empty `Data` when no metadata remains; `nil` on parse failure.
    static func stripDateTimeTags(from tiff: Data) -> Data? {
        guard isValidTIFFHeader(tiff),
              let ifd0Raw = readUInt32(tiff, 4, littleEndian: tiffIsLittleEndian(tiff)),
              let root = parseIFDNode(tiff: tiff, ifdOffset: Int(ifd0Raw), littleEndian: tiffIsLittleEndian(tiff))
        else { return nil }
        let stripped = stripDates(from: root)
        if stripped.entries.isEmpty { return Data() }
        return packTIFF(header: tiff.prefix(8), root: stripped, littleEndian: tiffIsLittleEndian(tiff))
    }

    static func hasNoRemainingMetadata(_ tiff: Data) -> Bool {
        if tiff.isEmpty { return true }
        guard isValidTIFFHeader(tiff),
              let ifd0Raw = readUInt32(tiff, 4, littleEndian: tiffIsLittleEndian(tiff)),
              let root = parseIFDNode(tiff: tiff, ifdOffset: Int(ifd0Raw), littleEndian: tiffIsLittleEndian(tiff))
        else { return true }
        return root.entries.isEmpty
    }

    // MARK: - IFD tree

    private struct Entry {
        var tag: UInt16
        var type: UInt16
        var count: UInt32
        var inlineField: Data
        var payload: Data?
        var child: Node?
    }

    private struct Node {
        var entries: [Entry]
    }

    private static func parseIFDNode(tiff: Data, ifdOffset: Int, littleEndian: Bool) -> Node? {
        guard let rawEntries = readFlatIFDEntries(tiff: tiff, ifdOffset: ifdOffset, littleEndian: littleEndian) else {
            return nil
        }
        var entries: [Entry] = []
        for raw in rawEntries {
            var child: Node?
            if raw.tag == tagExifIFD || raw.tag == tagGPSIFD,
               raw.count == 1, raw.type == 4,
               let childOffset = pointerValue(for: raw, littleEndian: littleEndian) {
                child = parseIFDNode(tiff: tiff, ifdOffset: childOffset, littleEndian: littleEndian)
            }
            entries.append(
                Entry(
                    tag: raw.tag,
                    type: raw.type,
                    count: raw.count,
                    inlineField: raw.inlineField,
                    payload: raw.payload,
                    child: child
                )
            )
        }
        return Node(entries: entries)
    }

    private static func stripDates(from node: Node) -> Node {
        var kept: [Entry] = []
        for var entry in node.entries {
            if entry.tag == tagDateTime0th { continue }
            if entry.tag == tagDateTimeOriginal || entry.tag == tagDateTimeDigitized { continue }
            if let child = entry.child {
                let strippedChild = stripDates(from: child)
                if strippedChild.entries.isEmpty { continue }
                entry.child = strippedChild
                entry.payload = nil
            }
            kept.append(entry)
        }
        return Node(entries: kept)
    }

    private static func packTIFF(header: Data, root: Node, littleEndian: Bool) -> Data {
        var out = Data(header.prefix(8))
        if out.count < 8 { out.append(Data(count: 8 - out.count)) }
        appendUInt32(&out, 8, at: 4, littleEndian: littleEndian)
        var heap = Data()
        appendNode(root, littleEndian: littleEndian, at: 8, out: &out, heap: &heap)
        alignHeap(&heap)
        out.append(heap)
        return out
    }

    private static func appendNode(
        _ node: Node,
        littleEndian: Bool,
        at offset: Int,
        out: inout Data,
        heap: inout Data
    ) {
        while out.count < offset {
            out.append(0)
        }
        let ifdStart = out.count
        let tableBytes = 2 + node.entries.count * 12 + 4

        var childBlobs: [Data] = []
        for entry in node.entries where entry.child != nil {
            var childOut = Data()
            var childHeap = Data()
            appendNode(entry.child!, littleEndian: littleEndian, at: 0, out: &childOut, heap: &childHeap)
            alignHeap(&childHeap)
            childOut.append(childHeap)
            childBlobs.append(childOut)
        }

        var childCursor = ifdStart + tableBytes
        var childIndex = 0
        var records: [(UInt16, UInt16, UInt32, UInt32)] = []

        for entry in node.entries {
            if entry.child != nil {
                let ptr = UInt32(childCursor)
                records.append((entry.tag, 4, 1, ptr))
                childCursor += childBlobs[childIndex].count
                childIndex += 1
                continue
            }
            let payload = entryPayloadData(entry)
            if payload.count <= 4 {
                var field = Data(count: 4)
                field.replaceSubrange(0..<min(4, payload.count), with: payload.prefix(4))
                records.append((entry.tag, entry.type, entry.count, inlineUInt32(field, littleEndian: littleEndian)))
            } else {
                let baseAfterIFD = ifdStart + tableBytes + childBlobs.reduce(0) { $0 + $1.count }
                alignHeap(&heap)
                let ptr = UInt32(baseAfterIFD + heap.count)
                heap.append(payload)
                records.append((entry.tag, entry.type, entry.count, ptr))
            }
        }

        appendUInt16(&out, UInt16(node.entries.count), littleEndian: littleEndian)
        for record in records {
            appendUInt16(&out, record.0, littleEndian: littleEndian)
            appendUInt16(&out, record.1, littleEndian: littleEndian)
            appendUInt32(&out, record.2, littleEndian: littleEndian)
            appendUInt32(&out, record.3, littleEndian: littleEndian)
        }
        appendUInt32(&out, 0, littleEndian: littleEndian)
        for blob in childBlobs {
            out.append(blob)
        }
    }

    // MARK: - Parse helpers

    private struct FlatEntry {
        var tag: UInt16
        var type: UInt16
        var count: UInt32
        var inlineField: Data
        var payload: Data?
    }

    private static func readFlatIFDEntries(tiff: Data, ifdOffset: Int, littleEndian: Bool) -> [FlatEntry]? {
        guard ifdOffset >= 0, ifdOffset + 2 <= tiff.count else { return nil }
        guard let entryCountRaw = readUInt16(tiff, ifdOffset, littleEndian: littleEndian) else { return nil }
        guard entryCountRaw <= maxIFDEntries else { return nil }
        let entryCount = Int(entryCountRaw)
        var index = ifdOffset + 2
        var entries: [FlatEntry] = []
        for _ in 0..<entryCount {
            guard index + 12 <= tiff.count else { return nil }
            guard let tag = readUInt16(tiff, index, littleEndian: littleEndian),
                  let type = readUInt16(tiff, index + 2, littleEndian: littleEndian),
                  let count = readUInt32(tiff, index + 4, littleEndian: littleEndian),
                  let valueOrOffset = readUInt32(tiff, index + 8, littleEndian: littleEndian)
            else { return nil }
            guard count <= maxTagByteCount else { return nil }
            let inlineField = Data(tiff[(index + 8)..<(index + 12)])
            var payload: Data?
            if count > 4 {
                let start = Int(valueOrOffset)
                let end = start + Int(count)
                guard start >= 0, end <= tiff.count else { return nil }
                payload = Data(tiff[start..<end])
            } else if count > 0 {
                payload = Data(inlineField.prefix(Int(count)))
            }
            entries.append(FlatEntry(tag: tag, type: type, count: count, inlineField: inlineField, payload: payload))
            index += 12
        }
        return entries
    }

    private static func pointerOffset(in tiff: Data, ifdOffset: Int, tag: UInt16, littleEndian: Bool) -> Int? {
        guard let entries = readFlatIFDEntries(tiff: tiff, ifdOffset: ifdOffset, littleEndian: littleEndian),
              let entry = entries.first(where: { $0.tag == tag })
        else { return nil }
        return pointerValue(for: entry, littleEndian: littleEndian)
    }

    private static func pointerValue(for entry: FlatEntry, littleEndian: Bool) -> Int? {
        guard entry.count == 1, entry.type == 4 else { return nil }
        if let payload = entry.payload, payload.count >= 4 {
            return Int(readUInt32(payload, 0, littleEndian: littleEndian) ?? 0)
        }
        return Int(inlineUInt32(entry.inlineField, littleEndian: littleEndian))
    }

    private static func entryPayloadData(_ entry: Entry) -> Data {
        if let payload = entry.payload { return payload }
        return Data(entry.inlineField.prefix(Int(entry.count)))
    }

    private static func asciiTagValue(
        in tiff: Data,
        ifdOffset: Int,
        tag: UInt16,
        littleEndian: Bool
    ) -> String? {
        guard let entries = readFlatIFDEntries(tiff: tiff, ifdOffset: ifdOffset, littleEndian: littleEndian),
              let entry = entries.first(where: { $0.tag == tag }),
              entry.type == 2, entry.count > 0
        else { return nil }
        let payload = entry.payload ?? Data(entry.inlineField.prefix(Int(entry.count)))
        let trimmed = payload.trimmingNullsAndPadding()
        guard let string = String(data: trimmed, encoding: .ascii) ?? String(data: trimmed, encoding: .utf8) else {
            return nil
        }
        let stripped = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? nil : stripped
    }

    // MARK: - Primitives

    private static func isValidTIFFHeader(_ tiff: Data) -> Bool {
        let sig = tiff.prefix(2)
        return sig == Data([0x49, 0x49]) || sig == Data([0x4D, 0x4D])
    }

    private static func tiffIsLittleEndian(_ tiff: Data) -> Bool {
        tiff.prefix(2) == Data([0x49, 0x49])
    }

    private static func alignHeap(_ heap: inout Data) {
        while heap.count % 4 != 0 {
            heap.append(0)
        }
    }

    private static func readUInt16(_ data: Data, _ offset: Int, littleEndian: Bool) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let b0 = data[offset]
        let b1 = data[offset + 1]
        return littleEndian ? (UInt16(b1) << 8 | UInt16(b0)) : (UInt16(b0) << 8 | UInt16(b1))
    }

    private static func readUInt32(_ data: Data, _ offset: Int, littleEndian: Bool) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let b0 = data[offset]
        let b1 = data[offset + 1]
        let b2 = data[offset + 2]
        let b3 = data[offset + 3]
        if littleEndian {
            return UInt32(b0) | (UInt32(b1) << 8) | (UInt32(b2) << 16) | (UInt32(b3) << 24)
        }
        return (UInt32(b0) << 24) | (UInt32(b1) << 16) | (UInt32(b2) << 8) | UInt32(b3)
    }

    private static func inlineUInt32(_ field: Data, littleEndian: Bool) -> UInt32 {
        var padded = Data(count: 4)
        padded.replaceSubrange(0..<min(4, field.count), with: field.prefix(4))
        return readUInt32(padded, 0, littleEndian: littleEndian) ?? 0
    }

    private static func appendUInt16(_ data: inout Data, _ value: UInt16, littleEndian: Bool) {
        if littleEndian {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
        } else {
            data.append(UInt8((value >> 8) & 0xFF))
            data.append(UInt8(value & 0xFF))
        }
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32, littleEndian: Bool) {
        if littleEndian {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
            data.append(UInt8((value >> 16) & 0xFF))
            data.append(UInt8((value >> 24) & 0xFF))
        } else {
            data.append(UInt8((value >> 24) & 0xFF))
            data.append(UInt8((value >> 16) & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
            data.append(UInt8(value & 0xFF))
        }
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32, at offset: Int, littleEndian: Bool) {
        var bytes = Data(count: 4)
        if littleEndian {
            bytes[0] = UInt8(value & 0xFF)
            bytes[1] = UInt8((value >> 8) & 0xFF)
            bytes[2] = UInt8((value >> 16) & 0xFF)
            bytes[3] = UInt8((value >> 24) & 0xFF)
        } else {
            bytes[0] = UInt8((value >> 24) & 0xFF)
            bytes[1] = UInt8((value >> 16) & 0xFF)
            bytes[2] = UInt8((value >> 8) & 0xFF)
            bytes[3] = UInt8(value & 0xFF)
        }
        data.replaceSubrange(offset..<(offset + 4), with: bytes)
    }
}

private extension Data {
    func trimmingNullsAndPadding() -> Data {
        if isEmpty { return self }
        return withUnsafeBytes { raw -> Data in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return self }
            var start = 0
            var end = count
            while start < end, base[start] == 0 { start += 1 }
            while end > start, base[end - 1] == 0 { end -= 1 }
            return subdata(in: start..<end)
        }
    }
}