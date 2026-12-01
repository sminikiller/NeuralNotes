import Compression
import Foundation

/// A temporary Office copy for static study. Unchanged ZIP members keep their
/// original compressed bytes, including photos, fonts, charts and embedded media.
enum StaticPresentation {
    struct Result: Sendable {
        let url: URL
        let paperSize: CGSize
    }

    static func prepare(_ source: URL, showAnimatedObjects: Bool) throws -> Result? {
        guard source.pathExtension.lowercased() == "pptx" else { return nil }
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 22, size < 300_000_000 else { return nil }
        let zip = try Data(contentsOf: source, options: .mappedIfSafe)
        guard zip.count > 22, let end = (max(0, zip.count - 65_557)...(zip.count - 22)).reversed().first(where: {
            zip.number(at: $0, bytes: 4) == 0x06054b50 && $0 + 22 + zip.number(at: $0 + 20, bytes: 2) == zip.count
        }) else { return nil }
        let directory = zip.number(at: end + 16, bytes: 4)
        let count = zip.number(at: end + 10, bytes: 2)
        guard zip.number(at: end + 4, bytes: 4) == 0, directory < end, count < 65_535 else { return nil }

        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { return nil }
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: target) } }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var written = 0, cursor = directory
        var headers = Data()
        var paperSize = CGSize(width: 960, height: 540)
        for _ in 0..<count {
            try Task.checkCancellation()
            guard cursor + 46 <= end, zip.number(at: cursor, bytes: 4) == 0x02014b50 else { return nil }
            let nameLength = zip.number(at: cursor + 28, bytes: 2)
            let next = cursor + 46 + nameLength + zip.number(at: cursor + 30, bytes: 2) + zip.number(at: cursor + 32, bytes: 2)
            guard next <= end else { return nil }
            let oldOffset = zip.number(at: cursor + 42, bytes: 4)
            let compressed = zip.number(at: cursor + 20, bytes: 4)
            guard oldOffset + 30 <= directory, zip.number(at: oldOffset, bytes: 4) == 0x04034b50 else { return nil }
            let start = oldOffset + 30 + zip.number(at: oldOffset + 26, bytes: 2) + zip.number(at: oldOffset + 28, bytes: 2)
            guard start + compressed <= directory else { return nil }
            let nameBytes = zip[(cursor + 46)..<(cursor + 46 + nameLength)]
            let name = String(decoding: nameBytes, as: UTF8.self)
            var central = zip.subdata(in: cursor..<next)
            central.setNumber(written, at: 42, bytes: 4)
            let flags = zip.number(at: cursor + 8, bytes: 2) & ~8
            guard flags & 1 == 0 else { return nil }
            central.setNumber(flags, at: 8, bytes: 2)

            let member = zip[start..<(start + compressed)]
            var replacement: Data?
            let presentation = name == "ppt/presentation.xml"
            let slide = name.range(of: #"^ppt/slides/slide[0-9]+\.xml$"#, options: .regularExpression) != nil
            let relationships = name.range(of: #"^ppt/slides/_rels/slide[0-9]+\.xml\.rels$"#, options: .regularExpression) != nil
            if presentation || slide || relationships {
                let plain = zip.number(at: cursor + 24, bytes: 4)
                let method = zip.number(at: cursor + 10, bytes: 2)
                guard let xml = xmlString(member, size: plain, method: method) else { return nil }
                if presentation { paperSize = slideSize(xml) ?? paperSize }
                else {
                    let cleaned = relationships ? removeComments(xml) : studySlide(xml, showAnimatedObjects: showAnimatedObjects)
                    if cleaned != xml { replacement = Data(cleaned.utf8) }
                }
            }

            // The common 26-byte part of the central header also exists in the
            // local header. Rebuild local sizes so no data descriptors are needed.
            if let replacement {
                central.setNumber(0, at: 10, bytes: 2)
                central.setNumber(crc32(replacement), at: 16, bytes: 4)
                central.setNumber(replacement.count, at: 20, bytes: 4)
                central.setNumber(replacement.count, at: 24, bytes: 4)
            }
            var local = Data([0x50, 0x4b, 0x03, 0x04])
            local.append(central[6..<30])
            local.append(contentsOf: [0, 0])
            local.append(nameBytes)
            try output.write(contentsOf: local)
            try output.write(contentsOf: replacement ?? member)
            written += local.count + (replacement?.count ?? member.count)
            headers.append(central); cursor = next
        }
        guard cursor == end, written < Int(UInt32.max), headers.count < Int(UInt32.max) else { return nil }
        try output.write(contentsOf: headers)
        var footer = zip.subdata(in: end..<(end + 22))
        footer.setNumber(headers.count, at: 12, bytes: 4)
        footer.setNumber(written, at: 16, bytes: 4)
        footer.setNumber(0, at: 20, bytes: 2)
        try output.write(contentsOf: footer)
        try output.close()
        keep = true
        return Result(url: target, paperSize: paperSize)
    }

    private static func xmlString(_ data: Data, size: Int, method: Int) -> String? {
        guard size > 0, size <= 24_000_000 else { return nil }
        if method == 0, data.count == size { return String(data: data, encoding: .utf8) }
        guard method == 8, !data.isEmpty else { return nil }
        var decoded = Data(count: size)
        let result = decoded.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, size,
                    source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return result == size ? String(data: decoded, encoding: .utf8) : nil
    }

    static func studySlide(_ xml: String, showAnimatedObjects: Bool) -> String {
        guard let timing = xml.range(of: #"<([\w.-]+:)?timing\b[^>]*>[\s\S]*?</([\w.-]+:)?timing\s*>"#, options: .regularExpression) else { return xml }
        let hidden = showAnimatedObjects ? [] : EntryAnimations.hiddenIDs(in: String(xml[timing]))
        var result = xml
        result.removeSubrange(timing)
        guard !hidden.isEmpty, let shapes = try? NSRegularExpression(
            pattern: #"<((?:[\w.-]+:)?(?:sp|pic|cxnSp|graphicFrame))(?=[\s>])[^>]*>[\s\S]*?</\1\s*>"#),
              let identifier = try? NSRegularExpression(pattern: #"<(?:[\w.-]+:)?cNvPr\b[^>]*\sid\s*=\s*"([0-9]+)""#) else { return result }
        for match in shapes.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let shape = String(result[range])
            guard let match = identifier.firstMatch(in: shape, range: NSRange(shape.startIndex..., in: shape)),
                  let id = Range(match.range(at: 1), in: shape), hidden.contains(String(shape[id])) else { continue }
            result.removeSubrange(range)
        }
        return result
    }

    static func removeComments(_ xml: String) -> String {
        xml.replacingOccurrences(
            of: #"<(?:[\w.-]+:)?Relationship\b(?=[^>]*\bType\s*=\s*["'][^"']*/(?:comments?|modernComment|threadedComments)["'])[^>]*/\s*>"#,
            with: "", options: [.regularExpression, .caseInsensitive])
    }

    private static func slideSize(_ xml: String) -> CGSize? {
        guard let tag = xml.range(of: #"<(?:[\w.-]+:)?sldSz\b[^>]*>"#, options: .regularExpression) else { return nil }
        let element = String(xml[tag])
        func dimension(_ key: String) -> Double? {
            guard let attr = element.range(of: "\\b" + key + "\\s*=\\s*\"[0-9]+\"", options: .regularExpression) else { return nil }
            return Double(element[attr].filter(\.isNumber))
        }
        guard let w = dimension("cx"), let h = dimension("cy"), w > 0, h > 0 else { return nil }
        let scale = 960 / max(w, h)
        return CGSize(width: w * scale, height: h * scale)
    }

    private static let crcTable = (0..<256).map { value in
        (0..<8).reduce(UInt32(value)) { crc, _ in (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
    }
    private static func crc32(_ data: Data) -> Int {
        let value = data.reduce(UInt32.max) { crc, byte in (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 255)] }
        return Int(~value)
    }
}

private final class EntryAnimations: NSObject, XMLParserDelegate {
    private var stack: [String?] = []
    private var firstEffect: [String: String] = [:]
    static func hiddenIDs(in xml: String) -> Set<String> {
        let delegate = EntryAnimations()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return Set(delegate.firstEffect.compactMap { $0.value == "entr" ? $0.key : nil })
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        let element = elementName.split(separator: ":").last
        let inherited = stack.last ?? nil
        let transition = attributes["transition"]
        let effect = attributes["presetClass"] ?? (transition == "in" ? "entr" : (transition == "out" ? "exit" : nil))
        stack.append(effect ?? inherited)
        if element == "spTgt", let id = attributes["spid"], let active = stack.last ?? nil, firstEffect[id] == nil {
            firstEffect[id] = active
        }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
    }
}

private extension Data {
    func number(at offset: Int, bytes: Int) -> Int {
        (0..<bytes).reduce(0) { $0 | (Int(self[offset + $1]) << ($1 * 8)) }
    }
    mutating func setNumber(_ value: Int, at offset: Int, bytes: Int) {
        for byte in 0..<bytes { self[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
    }
}
