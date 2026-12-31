import Foundation
import zlib

// MARK: - Pure-Swift Zero-Dependency ZIP Writer (zlib CRC32 + raw deflate / store)

struct ZIPArchiveWriter: Sendable {
    private struct Entry: Sendable {
        let name: String
        let data: Data
        let storeOnly: Bool
    }

    private var entries: [Entry] = []

    mutating func addFile(path: String, data: Data, storeOnly: Bool = false) {
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        entries.append(Entry(name: clean, data: data, storeOnly: storeOnly))
    }

    mutating func addText(path: String, text: String) {
        addFile(path: path, data: Data(text.utf8), storeOnly: false)
    }

    func finalize() throws -> Data {
        guard entries.count <= Int(UInt16.max) else {
            throw OfficeBuilderError.invalidSpec("ZIP 條目數量超過上限（\(entries.count)）。")
        }
        var archive = Data()
        var centralDir = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            guard nameData.count <= Int(UInt16.max) else {
                throw OfficeBuilderError.invalidSpec("ZIP 檔名過長：\(entry.name.prefix(64))")
            }
            guard entry.data.count <= Int(UInt32.max) else {
                throw OfficeBuilderError.invalidSpec("ZIP 條目超過 4 GB 上限：\(entry.name)")
            }
            let crc = Self.computeCRC32(entry.data)
            let uncompressedSize = UInt32(entry.data.count)
            let method: UInt16
            let payload: Data
            if entry.storeOnly || entry.data.isEmpty {
                method = 0
                payload = entry.data
            } else if let deflated = Self.rawDeflate(entry.data), deflated.count < entry.data.count {
                method = 8
                payload = deflated
            } else {
                method = 0
                payload = entry.data
            }
            guard payload.count <= Int(UInt32.max),
                  archive.count <= Int(UInt32.max) - 30 - nameData.count - payload.count else {
                throw OfficeBuilderError.invalidSpec("ZIP 檔案總大小超過 4 GB 上限。")
            }
            let compressedSize = UInt32(payload.count)
            let localHeaderOffset = UInt32(archive.count)

            // Local File Header
            archive.appendLE(UInt32(0x04034B50))
            archive.appendLE(UInt16(20)) // version needed
            archive.appendLE(UInt16(0x0800)) // UTF-8 filename flag
            archive.appendLE(method)
            archive.appendLE(UInt16(0)) // mod time
            archive.appendLE(UInt16(0x5821)) // mod date
            archive.appendLE(crc)
            archive.appendLE(compressedSize)
            archive.appendLE(uncompressedSize)
            archive.appendLE(UInt16(nameData.count))
            archive.appendLE(UInt16(0)) // extra length
            archive.append(nameData)
            archive.append(payload)

            // Central Directory Header
            centralDir.appendLE(UInt32(0x02014B50))
            centralDir.appendLE(UInt16(20)) // version made by
            centralDir.appendLE(UInt16(20)) // version needed
            centralDir.appendLE(UInt16(0x0800)) // UTF-8
            centralDir.appendLE(method)
            centralDir.appendLE(UInt16(0))
            centralDir.appendLE(UInt16(0x5821))
            centralDir.appendLE(crc)
            centralDir.appendLE(compressedSize)
            centralDir.appendLE(uncompressedSize)
            centralDir.appendLE(UInt16(nameData.count))
            centralDir.appendLE(UInt16(0)) // extra len
            centralDir.appendLE(UInt16(0)) // comment len
            centralDir.appendLE(UInt16(0)) // disk number
            centralDir.appendLE(UInt16(0)) // internal attrs
            centralDir.appendLE(UInt32(0)) // external attrs
            centralDir.appendLE(localHeaderOffset)
            centralDir.append(nameData)
        }

        guard centralDir.count <= Int(UInt32.max),
              archive.count <= Int(UInt32.max) - centralDir.count - 22 else {
            throw OfficeBuilderError.invalidSpec("ZIP 中央目錄超過 4 GB 上限。")
        }
        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDir.count)
        archive.append(centralDir)

        // End of Central Directory
        archive.appendLE(UInt32(0x06054B50))
        archive.appendLE(UInt16(0))
        archive.appendLE(UInt16(0))
        archive.appendLE(UInt16(entries.count))
        archive.appendLE(UInt16(entries.count))
        archive.appendLE(cdSize)
        archive.appendLE(cdOffset)
        archive.appendLE(UInt16(0))
        return archive
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw -> UInt32 in
            guard let ptr = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            let val = zlib.crc32(0, ptr, uInt(data.count))
            return UInt32(truncatingIfNeeded: val)
        }
    }

    private static func rawDeflate(_ input: Data) -> Data? {
        guard !input.isEmpty else { return Data() }
        var stream = z_stream()
        let initErr = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initErr == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var status: Int32 = Z_OK

        input.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: inBase)
            stream.avail_in = uInt(input.count)
            while status != Z_STREAM_END {
                let produced = buffer.withUnsafeMutableBytes { rawOut -> Int in
                    guard let outBase = rawOut.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                    stream.next_out = outBase
                    stream.avail_out = uInt(chunkSize)
                    status = deflate(&stream, Z_FINISH)
                    return chunkSize - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(buffer, count: produced)
                }
                if status != Z_OK && status != Z_STREAM_END {
                    break
                }
            }
        }
        return status == Z_STREAM_END ? output : nil
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}

// MARK: - Zero-Dependency OOXML Office Deliverable Builder (PPTX / DOCX / XLSX)

enum OfficeBuilderError: LocalizedError, Sendable {
    case invalidSpec(String)
    case missingImage(String)
    case visualGateFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidSpec(let m), .missingImage(let m), .visualGateFailed(let m):
            return m
        }
    }
}

enum OfficeDocumentBuilder {
    struct DeckTheme: Sendable {
        let primary: String
        let secondary: String
        let accent: String
        let darkBg: String
        let lightBg: String
        let cardBg: String
        let textDark: String
        let textMuted: String
        let textLight: String
        let textLightMuted: String
        let border: String
        let rule: String
    }

    static let themes: [String: DeckTheme] = [
        "illustrated_atlas": DeckTheme(
            primary: "163838", secondary: "355453", accent: "A63422",
            darkBg: "173C3C", lightBg: "FAF5E9", cardBg: "F2ECE0",
            textDark: "1A2424", textMuted: "686158", textLight: "FAF5E9",
            textLightMuted: "C6D4CE", border: "D8CFC0", rule: "BAAEA0"
        ),
        "executive_editorial": DeckTheme(
            primary: "0F172A", secondary: "334155", accent: "0284C7",
            darkBg: "0F172A", lightBg: "F8FAFC", cardBg: "FFFFFF",
            textDark: "0F172A", textMuted: "475569", textLight: "F8FAFC",
            textLightMuted: "CBD5E1", border: "E2E8F0", rule: "CBD5E1"
        ),
        "midnight_executive": DeckTheme(
            primary: "1E2761", secondary: "3B5998", accent: "2563EB",
            darkBg: "111827", lightBg: "FFFFFF", cardBg: "F3F6FB",
            textDark: "111827", textMuted: "4B5563", textLight: "F9FAFB",
            textLightMuted: "CBD5E1", border: "DCE3F0", rule: "CBD5E1"
        ),
        "teal_trust": DeckTheme(
            primary: "028090", secondary: "00A896", accent: "02C39A",
            darkBg: "062E36", lightBg: "FFFFFF", cardBg: "F0FAF8",
            textDark: "0F2A2E", textMuted: "4B6569", textLight: "F7FEFC",
            textLightMuted: "A7F3D0", border: "CCEBE5", rule: "B7DDD7"
        ),
    ]

    private static let emuPerInch: Double = 914_400.0
    private static let slideW = Int((13.333 * emuPerInch).rounded())
    private static let slideH = Int((7.5 * emuPerInch).rounded())

    private static func inches(_ v: Double) -> Int {
        guard v.isFinite else { return 0 }
        let clamped = min(100.0, max(-100.0, v))
        return Int((clamped * emuPerInch).rounded())
    }

    private static func xmlEsc(_ s: String) -> String {
        var sanitized = String()
        sanitized.reserveCapacity(s.count)
        for scalar in s.unicodeScalars {
            let v = scalar.value
            // Strip illegal XML 1.0 control characters (e.g. \f from PDF/KB text).
            if v == 0x9 || v == 0xA || v == 0xD ||
                (v >= 0x20 && v <= 0xD7FF) ||
                (v >= 0xE000 && v <= 0xFFFD) ||
                (v >= 0x10000 && v <= 0x10FFFF) {
                sanitized.unicodeScalars.append(scalar)
            }
        }
        return sanitized
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func sanitizedHexColor(_ raw: String?, fallback: String) -> String {
        guard let raw else { return fallback }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, cleaned.allSatisfy({ $0.isHexDigit }) else { return fallback }
        return cleaned.uppercased()
    }

    private static func imageSize(data: Data, ext: String) -> (w: Int, h: Int, normExt: String) {
        let bytes = [UInt8](data)
        if bytes.count >= 24 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            let w = (Int(bytes[16]) << 24) | (Int(bytes[17]) << 16) | (Int(bytes[18]) << 8) | Int(bytes[19])
            let h = (Int(bytes[20]) << 24) | (Int(bytes[21]) << 16) | (Int(bytes[22]) << 8) | Int(bytes[23])
            if w > 0 && h > 0 { return (w, h, "png") }
        }
        if bytes.count >= 12 && bytes[0] == 0xFF && bytes[1] == 0xD8 {
            var i = 2
            while i + 3 < bytes.count {
                if bytes[i] != 0xFF { i += 1; continue }
                while i < bytes.count && bytes[i] == 0xFF { i += 1 }
                guard i < bytes.count else { break }
                let marker = bytes[i]
                i += 1
                if marker == 0xD8 || marker == 0xD9 || marker == 0x00 || (marker >= 0xD0 && marker <= 0xD7) { continue }
                guard i + 1 < bytes.count else { break }
                let segLen = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
                guard segLen >= 2, i + segLen <= bytes.count else { break }
                if marker >= 0xC0 && marker <= 0xC3, i + 6 < bytes.count {
                    let h = (Int(bytes[i + 3]) << 8) | Int(bytes[i + 4])
                    let w = (Int(bytes[i + 5]) << 8) | Int(bytes[i + 6])
                    if w > 0 && h > 0 { return (w, h, "jpeg") }
                }
                i += segLen
            }
        }
        let lower = ext.lowercased() == "jpg" ? "jpeg" : ext.lowercased()
        return (1536, 1024, lower.isEmpty ? "png" : lower)
    }

    private static func coverCrop(w: Int, h: Int, boxW: Double, boxH: Double) -> (Int, Int, Int, Int) {
        let ir = Double(max(w, 1)) / Double(max(h, 1))
        let br = max(boxW, 0.01) / max(boxH, 0.01)
        if ir > br {
            let crop = Int((((1.0 - br / ir) / 2.0) * 100_000.0).rounded())
            return (crop, 0, crop, 0)
        }
        if br > ir {
            let crop = Int((((1.0 - ir / br) / 2.0) * 100_000.0).rounded())
            return (0, crop, 0, crop)
        }
        return (0, 0, 0, 0)
    }

    private static func pRun(
        _ text: String,
        sizePt: Double,
        color: String,
        bold: Bool = false,
        align: String = "l",
        bullet: Bool = false,
        spaceAfterPt: Double = 8,
        cjkFont: String = "PingFang HK",
        latinFont: String = "Arial"
    ) -> String {
        let sz = Int((sizePt * 100.0).rounded())
        let spc = Int((spaceAfterPt * 100.0).rounded())
        let b = bold ? " b=\"1\"" : ""
        let bu = bullet ? "<a:buFont typeface=\"Arial\"/><a:buChar char=\"•\"/>" : "<a:buNone/>"
        let ind = bullet ? " marL=\"285750\" indent=\"-200025\"" : ""
        return """
        <a:p><a:pPr algn="\(align)"\(ind)><a:spcAft><a:spcPts val="\(spc)"/></a:spcAft>\(bu)</a:pPr><a:r><a:rPr lang="zh-HK" sz="\(sz)"\(b) dirty="0"><a:solidFill><a:srgbClr val="\(color)"/></a:solidFill><a:latin typeface="\(xmlEsc(latinFont))"/><a:ea typeface="\(xmlEsc(cjkFont))"/><a:cs typeface="\(xmlEsc(cjkFont))"/></a:rPr><a:t>\(xmlEsc(text))</a:t></a:r></a:p>
        """
    }

    private static func rectShape(
        id: Int, name: String, x: Double, y: Double, w: Double, h: Double,
        fill: String? = nil, border: String? = nil, rounded: Bool = false,
        paragraphs: [String] = [], valign: String = "t", padIn: Double = 0.08
    ) -> String {
        let geom = rounded ? "roundRect" : "rect"
        let av = rounded ? "<a:gd name=\"adj\" fmla=\"val 6500\"/>" : ""
        let fillXML = fill.map { "<a:solidFill><a:srgbClr val=\"\($0)\"/></a:solidFill>" } ?? "<a:noFill/>"
        let lnXML = border.map { "<a:ln w=\"12700\"><a:solidFill><a:srgbClr val=\"\($0)\"/></a:solidFill></a:ln>" } ?? "<a:ln><a:noFill/></a:ln>"
        let pad = inches(padIn)
        let tx = paragraphs.isEmpty ? "<a:p><a:endParaRPr lang=\"zh-HK\"/></a:p>" : paragraphs.joined()
        return """
        <p:sp><p:nvSpPr><p:cNvPr id="\(id)" name="\(xmlEsc(name))"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="\(inches(x))" y="\(inches(y))"/><a:ext cx="\(inches(w))" cy="\(inches(h))"/></a:xfrm><a:prstGeom prst="\(geom)"><a:avLst>\(av)</a:avLst></a:prstGeom>\(fillXML)\(lnXML)</p:spPr><p:txBody><a:bodyPr wrap="square" lIns="\(pad)" tIns="\(pad)" rIns="\(pad)" bIns="\(pad)" anchor="\(valign)"/><a:lstStyle/>\(tx)</p:txBody></p:sp>
        """
    }

    private static func picShape(id: Int, name: String, rid: String, x: Double, y: Double, w: Double, h: Double, crop: (Int, Int, Int, Int)? = nil) -> String {
        let cropXML = crop.map { "<a:srcRect l=\"\($0.0)\" t=\"\($0.1)\" r=\"\($0.2)\" b=\"\($0.3)\"/>" } ?? ""
        return """
        <p:pic><p:nvPicPr><p:cNvPr id="\(id)" name="\(xmlEsc(name))"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="\(rid)"/>\(cropXML)<a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr><a:xfrm><a:off x="\(inches(x))" y="\(inches(y))"/><a:ext cx="\(inches(w))" cy="\(inches(h))"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>
        """
    }

    // MARK: - PPTX Builder

    static func buildPPTX(
        spec: [String: Any],
        outputURL: URL,
        resolveImageData: (String) throws -> (data: Data, ext: String)
    ) throws -> (bytes: Int, slideCount: Int, imageCount: Int, theme: String) {
        let themeName = (spec["theme"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "illustrated_atlas"
        let theme = themes[themeName] ?? themes["illustrated_atlas"]!
        let cjkFont = (spec["cjkFont"] as? String) ?? "PingFang HK"
        let deckTitle = (spec["deckTitle"] as? String) ?? (spec["title"] as? String) ?? ""
        let allowTextOnly = (spec["allowTextOnly"] as? Bool) ?? false
        guard let slidesSpec = spec["slides"] as? [[String: Any]], !slidesSpec.isEmpty else {
            throw OfficeBuilderError.invalidSpec("slides 必須為至少包含 1 頁的陣列。")
        }

        var mediaFiles: [(path: String, data: Data, ext: String)] = []
        var slideEntries: [(xml: String, rels: String)] = []

        for (i, sl) in slidesSpec.enumerated() {
            let idx = i + 1
            let layout = ((sl["layout"] as? String) ?? "content").lowercased()
            let isDark = ["cover", "section", "closing"].contains(layout)
            let bgHex = isDark ? theme.darkBg : theme.lightBg
            var shapes: [String] = []
            var rels: [(String, String, String)] = [
                ("rId1", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout", "../slideLayouts/slideLayout1.xml"),
            ]
            var nextRid = 2
            var spId = 2
            func nextID() -> Int { defer { spId += 1 }; return spId }

            func embedImage(_ rawPath: String) throws -> (rid: String, w: Int, h: Int) {
                let loaded = try resolveImageData(rawPath)
                let dim = imageSize(data: loaded.data, ext: loaded.ext)
                let mIdx = mediaFiles.count + 1
                mediaFiles.append(("ppt/media/image\(mIdx).\(dim.normExt)", loaded.data, dim.normExt))
                let rid = "rId\(nextRid)"
                nextRid += 1
                rels.append((rid, "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image", "../media/image\(mIdx).\(dim.normExt)"))
                return (rid, dim.w, dim.h)
            }

            func addHeader(_ title: String, subtitle: String, kicker: String) {
                let titleY = kicker.isEmpty ? 0.45 : 0.62
                if !kicker.isEmpty {
                    shapes.append(rectShape(id: nextID(), name: "Kicker", x: 0.7, y: 0.32, w: 11.9, h: 0.3, paragraphs: [pRun(kicker.uppercased(), sizePt: 10.5, color: theme.accent, bold: true, spaceAfterPt: 0, cjkFont: cjkFont)], padIn: 0))
                }
                shapes.append(rectShape(id: nextID(), name: "Title", x: 0.7, y: titleY, w: 11.9, h: 0.72, paragraphs: [pRun(title, sizePt: 28, color: theme.primary, bold: true, spaceAfterPt: 2, cjkFont: cjkFont)], padIn: 0))
                if !subtitle.isEmpty {
                    shapes.append(rectShape(id: nextID(), name: "Subtitle", x: 0.7, y: titleY + 0.68, w: 11.9, h: 0.42, paragraphs: [pRun(subtitle, sizePt: 13.5, color: theme.textMuted, spaceAfterPt: 0, cjkFont: cjkFont)], padIn: 0))
                }
            }

            let title = (sl["title"] as? String) ?? ""
            let subtitle = (sl["subtitle"] as? String) ?? ""
            let kicker = (sl["kicker"] as? String) ?? ""

            switch layout {
            case "cover":
                let imgPath = (sl["imagePath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let hasImg = !imgPath.isEmpty
                let textW = hasImg ? 5.4 : 11.4
                if hasImg {
                    let em = try embedImage(imgPath)
                    let crop = coverCrop(w: em.w, h: em.h, boxW: 6.783, boxH: 7.5)
                    shapes.append(picShape(id: nextID(), name: "CoverHero", rid: em.rid, x: 6.55, y: 0, w: 6.783, h: 7.5, crop: crop))
                    shapes.append(rectShape(id: nextID(), name: "CoverSeam", x: 6.51, y: 0, w: 0.045, h: 7.5, fill: theme.accent))
                }
                if !kicker.isEmpty {
                    shapes.append(rectShape(id: nextID(), name: "Kicker", x: 0.85, y: 1.55, w: textW, h: 0.4, paragraphs: [pRun(kicker, sizePt: 12.5, color: theme.textLightMuted, bold: true, spaceAfterPt: 0, cjkFont: cjkFont)], padIn: 0))
                }
                shapes.append(rectShape(id: nextID(), name: "CoverTitle", x: 0.85, y: 2.15, w: textW, h: 2.05, paragraphs: [pRun(title, sizePt: hasImg ? 38 : 44, color: theme.textLight, bold: true, spaceAfterPt: 10, cjkFont: cjkFont)], padIn: 0))
                shapes.append(rectShape(id: nextID(), name: "CoverAccent", x: 0.85, y: 4.3, w: 1.35, h: 0.055, fill: theme.accent))
                if !subtitle.isEmpty {
                    shapes.append(rectShape(id: nextID(), name: "CoverSubtitle", x: 0.85, y: 4.58, w: textW, h: 1.05, paragraphs: [pRun(subtitle, sizePt: 16.5, color: theme.textLightMuted, spaceAfterPt: 0, cjkFont: cjkFont)], padIn: 0))
                }
                if let meta = sl["meta"] as? String, !meta.isEmpty {
                    shapes.append(rectShape(id: nextID(), name: "CoverMeta", x: 0.85, y: 6.45, w: textW, h: 0.45, paragraphs: [pRun(meta, sizePt: 12, color: theme.textLightMuted, spaceAfterPt: 0, cjkFont: cjkFont)], padIn: 0))
                }

            case "section", "closing":
                let imgPath = (sl["imagePath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let hasImg = !imgPath.isEmpty
                if hasImg {
                    let em = try embedImage(imgPath)
                    let crop = coverCrop(w: em.w, h: em.h, boxW: 5.183, boxH: 7.5)
                    shapes.append(picShape(id: nextID(), name: "SectionImg", rid: em.rid, x: 8.15, y: 0, w: 5.183, h: 7.5, crop: crop))
                    shapes.append(rectShape(id: nextID(), name: "SectionSeam", x: 8.11, y: 0, w: 0.04, h: 7.5, fill: theme.accent))
                }
                let tw = hasImg ? 6.5 : 11.333
                let tx = hasImg ? 0.85 : 1.0
                let align = hasImg ? "l" : "ctr"
                shapes.append(rectShape(id: nextID(), name: "CenterTitle", x: tx, y: 2.8, w: tw, h: 1.35, paragraphs: [pRun(title, sizePt: 38, color: theme.textLight, bold: true, align: align, cjkFont: cjkFont)], valign: "ctr", padIn: 0))
                if !subtitle.isEmpty {
                    shapes.append(rectShape(id: nextID(), name: "CenterSub", x: tx, y: 4.3, w: tw, h: 0.85, paragraphs: [pRun(subtitle, sizePt: 17, color: theme.textLightMuted, align: align, cjkFont: cjkFont)], padIn: 0))
                }

            case "kpi_grid":
                addHeader(title, subtitle: subtitle, kicker: kicker)
                let metrics = Array(((sl["metrics"] as? [[String: Any]]) ?? []).prefix(4))
                let n = max(metrics.count, 1)
                let gap = 0.34
                let cw = (11.933 - gap * Double(n - 1)) / Double(n)
                for (mi, m) in metrics.enumerated() {
                    let cx = 0.7 + Double(mi) * (cw + gap)
                    shapes.append(rectShape(id: nextID(), name: "KpiBar\(mi)", x: cx, y: 2.08, w: cw, h: 0.06, fill: mi == 0 ? theme.accent : theme.primary))
                    var ps = [
                        pRun((m["value"] as? String) ?? "", sizePt: 40, color: theme.primary, bold: true, spaceAfterPt: 10, cjkFont: cjkFont, latinFont: "Georgia"),
                        pRun((m["label"] as? String) ?? "", sizePt: 15.5, color: theme.textDark, bold: true, spaceAfterPt: 8, cjkFont: cjkFont),
                    ]
                    if let d = m["detail"] as? String, !d.isEmpty {
                        ps.append(pRun(d, sizePt: 12.5, color: theme.textMuted, spaceAfterPt: 0, cjkFont: cjkFont))
                    }
                    shapes.append(rectShape(id: nextID(), name: "KpiCard\(mi)", x: cx, y: 2.14, w: cw, h: 4.1, fill: theme.cardBg, border: theme.border, paragraphs: ps, valign: "ctr", padIn: 0.28))
                }

            case "image_split":
                addHeader(title, subtitle: subtitle, kicker: kicker)
                let side = ((sl["imageSide"] as? String) ?? "right").lowercased()
                let textX = side == "left" ? 6.95 : 0.7
                let imgX = side == "left" ? 0.7 : 6.45
                let bullets = (sl["bullets"] as? [String]) ?? []
                let ps = bullets.map { pRun($0, sizePt: 15, color: theme.textDark, bullet: true, spaceAfterPt: 12, cjkFont: cjkFont) }
                shapes.append(rectShape(id: nextID(), name: "SplitText", x: textX, y: 2.02, w: 5.55, h: 4.55, paragraphs: ps, padIn: 0.1))
                if let imgPath = sl["imagePath"] as? String, !imgPath.isEmpty {
                    let em = try embedImage(imgPath)
                    let ratio = Double(max(em.w, 1)) / Double(max(em.h, 1))
                    let boxW = 6.18, boxH = 4.68
                    let drawW = (boxW / boxH > ratio) ? boxH * ratio : boxW
                    let drawH = (boxW / boxH > ratio) ? boxH : boxW / ratio
                    shapes.append(picShape(id: nextID(), name: "SlideImg", rid: em.rid, x: imgX + (boxW - drawW) / 2, y: 1.98 + (boxH - drawH) / 2, w: drawW, h: drawH))
                }

            case "dual_image_compare":
                addHeader(title, subtitle: subtitle, kicker: kicker)
                let pairs: [(String, String, String, String, Double, String)] = [
                    ("leftImagePath", "leftTitle", "leftCaption", "leftBullets", 0.7, theme.primary),
                    ("rightImagePath", "rightTitle", "rightCaption", "rightBullets", 6.85, theme.accent),
                ]
                for (pi, specPair) in pairs.enumerated() {
                    shapes.append(rectShape(id: nextID(), name: "DualBar\(pi)", x: specPair.4, y: 1.98, w: 5.75, h: 0.05, fill: specPair.5))
                    if let dt = sl[specPair.1] as? String, !dt.isEmpty {
                        shapes.append(rectShape(id: nextID(), name: "DualTitle\(pi)", x: specPair.4, y: 2.1, w: 5.75, h: 0.42, paragraphs: [pRun(dt, sizePt: 17, color: theme.primary, bold: true, spaceAfterPt: 0, cjkFont: cjkFont)], padIn: 0))
                    }
                    if let ip = sl[specPair.0] as? String, !ip.isEmpty {
                        let em = try embedImage(ip)
                        let crop = coverCrop(w: em.w, h: em.h, boxW: 5.75, boxH: 2.9)
                        shapes.append(picShape(id: nextID(), name: "DualImg\(pi)", rid: em.rid, x: specPair.4, y: 2.58, w: 5.75, h: 2.9, crop: crop))
                    }
                    var ps: [String] = []
                    if let cap = sl[specPair.2] as? String, !cap.isEmpty {
                        ps.append(pRun(cap, sizePt: 12.5, color: theme.textMuted, spaceAfterPt: 5, cjkFont: cjkFont))
                    }
                    for b in (sl[specPair.3] as? [String]) ?? [] {
                        ps.append(pRun(b, sizePt: 13, color: theme.textDark, bullet: true, spaceAfterPt: 4, cjkFont: cjkFont))
                    }
                    if !ps.isEmpty {
                        shapes.append(rectShape(id: nextID(), name: "DualBody\(pi)", x: specPair.4, y: 5.58, w: 5.75, h: 1.15, paragraphs: ps, padIn: 0.04))
                    }
                }

            case "table":
                addHeader(title, subtitle: subtitle, kicker: kicker)
                let headers = (sl["headers"] as? [String]) ?? []
                let rows = (sl["rows"] as? [[String]]) ?? []
                let ncols = max(headers.count, rows.map(\.count).max() ?? 1, 1)
                let colW = inches(11.933 / Double(ncols))
                let gridXML = (0..<ncols).map { _ in "<a:gridCol w=\"\(colW)\"/>" }.joined()
                let totalRows = max(rows.count + (headers.isEmpty ? 0 : 1), 1)
                let rowH = inches(4.65 / Double(totalRows))
                var trs: [String] = []
                if !headers.isEmpty {
                    let cells = (0..<ncols).map { c in
                        let txt = c < headers.count ? headers[c] : ""
                        return "<a:tc><a:txBody><a:bodyPr anchor=\"ctr\"/><a:lstStyle/>\(pRun(txt, sizePt: 13.5, color: theme.textLight, bold: true, spaceAfterPt: 0, cjkFont: cjkFont))</a:txBody><a:tcPr marL=\"120000\" marR=\"120000\"><a:solidFill><a:srgbClr val=\"\(theme.primary)\"/></a:solidFill></a:tcPr></a:tc>"
                    }.joined()
                    trs.append("<a:tr h=\"\(rowH)\">\(cells)</a:tr>")
                }
                for (ri, row) in rows.enumerated() {
                    let fill = ri % 2 == 0 ? "FFFFFF" : theme.cardBg
                    let cells = (0..<ncols).map { c in
                        let txt = c < row.count ? row[c] : ""
                        return "<a:tc><a:txBody><a:bodyPr anchor=\"ctr\"/><a:lstStyle/>\(pRun(txt, sizePt: 12.5, color: theme.textDark, spaceAfterPt: 0, cjkFont: cjkFont))</a:txBody><a:tcPr marL=\"120000\" marR=\"120000\"><a:solidFill><a:srgbClr val=\"\(fill)\"/></a:solidFill></a:tcPr></a:tc>"
                    }.joined()
                    trs.append("<a:tr h=\"\(rowH)\">\(cells)</a:tr>")
                }
                let tid = nextID()
                shapes.append("<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id=\"\(tid)\" name=\"Table \(tid)\"/><p:cNvGraphicFramePr><a:graphicFrameLocks noGrp=\"1\"/></p:cNvGraphicFramePr><p:nvPr/></p:nvGraphicFramePr><p:xfrm><a:off x=\"\(inches(0.7))\" y=\"\(inches(1.98))\"/><a:ext cx=\"\(inches(11.933))\" cy=\"\(inches(4.65))\"/></p:xfrm><a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/table\"><a:tbl><a:tblPr firstRow=\"1\" bandRow=\"1\"/><a:tblGrid>\(gridXML)</a:tblGrid>\(trs.joined())</a:tbl></a:graphicData></a:graphic></p:graphicFrame>")

            case "two_column":
                addHeader(title, subtitle: subtitle, kicker: kicker)
                let cols: [(String, String, String, Double, String)] = [
                    ("leftTitle", "leftItems", "leftBullets", 0.7, theme.primary),
                    ("rightTitle", "rightItems", "rightBullets", 6.85, theme.accent),
                ]
                for (ci, col) in cols.enumerated() {
                    shapes.append(rectShape(id: nextID(), name: "ColBar\(ci)", x: col.3, y: 1.98, w: 5.75, h: 0.045, fill: col.4))
                    var ps: [String] = []
                    if let ct = sl[col.0] as? String, !ct.isEmpty {
                        ps.append(pRun(ct, sizePt: 19, color: theme.primary, bold: true, spaceAfterPt: 14, cjkFont: cjkFont))
                    }
                    let items = (sl[col.1] as? [String]) ?? (sl[col.2] as? [String]) ?? []
                    for item in items {
                        ps.append(pRun(item, sizePt: 14.5, color: theme.textDark, bullet: true, spaceAfterPt: 10, cjkFont: cjkFont))
                    }
                    shapes.append(rectShape(id: nextID(), name: "Col\(ci)", x: col.3, y: 2.1, w: 5.75, h: 4.55, paragraphs: ps, padIn: 0.14))
                }

            default:
                addHeader(title, subtitle: subtitle, kicker: kicker)
                let bullets = (sl["bullets"] as? [String]) ?? []
                let ps = bullets.map { pRun($0, sizePt: 16, color: theme.textDark, bullet: true, spaceAfterPt: 14, cjkFont: cjkFont) }
                if let imgPath = sl["imagePath"] as? String, !imgPath.isEmpty {
                    shapes.append(rectShape(id: nextID(), name: "ContentText", x: 0.7, y: 2.02, w: 5.65, h: 4.55, paragraphs: ps, padIn: 0.1))
                    let em = try embedImage(imgPath)
                    let ratio = Double(max(em.w, 1)) / Double(max(em.h, 1))
                    let boxW = 6.03, boxH = 4.65
                    let drawW = (boxW / boxH > ratio) ? boxH * ratio : boxW
                    let drawH = (boxW / boxH > ratio) ? boxH : boxW / ratio
                    shapes.append(picShape(id: nextID(), name: "ContentImg", rid: em.rid, x: 6.6 + (boxW - drawW) / 2, y: 1.98 + (boxH - drawH) / 2, w: drawW, h: drawH))
                } else {
                    shapes.append(rectShape(id: nextID(), name: "ContentText", x: 0.7, y: 2.02, w: 11.933, h: 4.55, paragraphs: ps, padIn: 0.1))
                }
            }

            if layout != "cover" {
                if !isDark {
                    shapes.append(rectShape(id: nextID(), name: "FooterRule", x: 0.7, y: 6.96, w: 11.933, h: 0.014, fill: theme.rule))
                }
                let numColor = isDark ? theme.textLightMuted : theme.textMuted
                let src = ((sl["source"] as? String) ?? deckTitle).trimmingCharacters(in: .whitespacesAndNewlines)
                if !src.isEmpty {
                    shapes.append(rectShape(id: nextID(), name: "FooterSource", x: 0.7, y: 7.02, w: 9.8, h: 0.32, paragraphs: [pRun(src, sizePt: 9.5, color: numColor, spaceAfterPt: 0, cjkFont: cjkFont)], padIn: 0))
                }
                shapes.append(rectShape(id: nextID(), name: "SlideNum", x: 11.6, y: 7.02, w: 1.033, h: 0.32, paragraphs: [pRun("\(idx)", sizePt: 10, color: numColor, align: "r", spaceAfterPt: 0, cjkFont: cjkFont, latinFont: "Georgia")], padIn: 0))
            }

            let slideXML = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?><p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="\(bgHex)"/></a:solidFill><a:effectLst/></p:bgPr></p:bg><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>\(shapes.joined())</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>
            """
            let relsXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                + rels.map { "<Relationship Id=\"\($0.0)\" Type=\"\($0.1)\" Target=\"\($0.2)\"/>" }.joined()
                + "</Relationships>"
            slideEntries.append((slideXML, relsXML))
        }

        if slidesSpec.count >= 3 && mediaFiles.isEmpty && !allowTextOnly {
            throw OfficeBuilderError.visualGateFailed(
                "PPT 視覺門禁攔截：多頁簡報（≥3 頁）必須內嵌至少 1 張配圖（建議先調用 generate_image 以 size=\"1536x1024\"、filename=\"assets/slide_cover.png\" 生成 2–4 張無文字配圖後再生成簡報；僅在用戶明確要求純文字時才設 allowTextOnly=true）。"
            )
        }

        var zip = ZIPArchiveWriter()
        let exts = Set(mediaFiles.map(\.ext))
        var defaults = [
            "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>",
            "<Default Extension=\"xml\" ContentType=\"application/xml\"/>",
        ]
        if exts.contains("png") { defaults.append("<Default Extension=\"png\" ContentType=\"image/png\"/>") }
        if exts.contains("jpeg") { defaults.append("<Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/>") }
        var overrides = [
            "<Override PartName=\"/ppt/presentation.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml\"/>",
            "<Override PartName=\"/ppt/slideMasters/slideMaster1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml\"/>",
            "<Override PartName=\"/ppt/slideLayouts/slideLayout1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml\"/>",
            "<Override PartName=\"/ppt/theme/theme1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>",
        ]
        for i in 1...slideEntries.count {
            overrides.append("<Override PartName=\"/ppt/slides/slide\(i).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>")
        }
        zip.addText(path: "[Content_Types].xml", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">\(defaults.joined())\(overrides.joined())</Types>")
        zip.addText(path: "_rels/.rels", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"ppt/presentation.xml\"/></Relationships>")

        let sldIds = (0..<slideEntries.count).map { "<p:sldId id=\"\(256 + $0)\" r:id=\"rId\($0 + 2)\"/>" }.joined()
        zip.addText(path: "ppt/presentation.xml", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><p:presentation xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst><p:sldIdLst>\(sldIds)</p:sldIdLst><p:sldSz cx=\"\(slideW)\" cy=\"\(slideH)\" type=\"screen16x9\"/><p:notesSz cx=\"\(slideH)\" cy=\"\(slideW)\"/></p:presentation>")
        let pRels = ["<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/>"]
            + (0..<slideEntries.count).map { "<Relationship Id=\"rId\($0 + 2)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide\($0 + 1).xml\"/>" }
        zip.addText(path: "ppt/_rels/presentation.xml.rels", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(pRels.joined())</Relationships>")
        zip.addText(path: "ppt/slideMasters/slideMaster1.xml", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><p:sldMaster xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld><p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/><p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst></p:sldMaster>")
        zip.addText(path: "ppt/slideMasters/_rels/slideMaster1.xml.rels", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/><Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme\" Target=\"../theme/theme1.xml\"/></Relationships>")
        zip.addText(path: "ppt/slideLayouts/slideLayout1.xml", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><p:sldLayout xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" type=\"blank\" preserve=\"1\"><p:cSld name=\"Blank\"><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>")
        zip.addText(path: "ppt/slideLayouts/_rels/slideLayout1.xml.rels", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"../slideMasters/slideMaster1.xml\"/></Relationships>")
        zip.addText(path: "ppt/theme/theme1.xml", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><a:theme xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" name=\"Workspace Pilot Theme\"><a:themeElements><a:clrScheme name=\"Custom\"><a:dk1><a:srgbClr val=\"111827\"/></a:dk1><a:lt1><a:srgbClr val=\"FFFFFF\"/></a:lt1><a:dk2><a:srgbClr val=\"\(theme.primary)\"/></a:dk2><a:lt2><a:srgbClr val=\"\(theme.cardBg)\"/></a:lt2><a:accent1><a:srgbClr val=\"\(theme.primary)\"/></a:accent1><a:accent2><a:srgbClr val=\"\(theme.secondary)\"/></a:accent2><a:accent3><a:srgbClr val=\"\(theme.accent)\"/></a:accent3><a:accent4><a:srgbClr val=\"64748B\"/></a:accent4><a:accent5><a:srgbClr val=\"0EA5E9\"/></a:accent5><a:accent6><a:srgbClr val=\"10B981\"/></a:accent6><a:hlink><a:srgbClr val=\"2563EB\"/></a:hlink><a:folHlink><a:srgbClr val=\"7C3AED\"/></a:folHlink></a:clrScheme><a:fontScheme name=\"HK\"><a:majorFont><a:latin typeface=\"Arial\"/><a:ea typeface=\"\(xmlEsc(cjkFont))\"/><a:cs typeface=\"\(xmlEsc(cjkFont))\"/></a:majorFont><a:minorFont><a:latin typeface=\"Arial\"/><a:ea typeface=\"\(xmlEsc(cjkFont))\"/><a:cs typeface=\"\(xmlEsc(cjkFont))\"/></a:minorFont></a:fontScheme><a:fmtScheme name=\"Clean\"><a:fillStyleLst><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:fillStyleLst><a:lnStyleLst><a:ln w=\"9525\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln><a:ln w=\"12700\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln><a:ln w=\"19050\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>")
        for (i, se) in slideEntries.enumerated() {
            zip.addText(path: "ppt/slides/slide\(i + 1).xml", text: se.xml)
            zip.addText(path: "ppt/slides/_rels/slide\(i + 1).xml.rels", text: se.rels)
        }
        for mf in mediaFiles {
            zip.addFile(path: mf.path, data: mf.data, storeOnly: true)
        }

        let zipData = try zip.finalize()
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try zipData.write(to: outputURL, options: .atomic)
        return (zipData.count, slideEntries.count, mediaFiles.count, themeName)
    }

    // MARK: - DOCX Builder (A4 Hong Kong Traditional Chinese + PingFang HK)

    static func buildDOCX(
        spec: [String: Any],
        outputURL: URL,
        resolveImageData: (String) throws -> (data: Data, ext: String)
    ) throws -> (bytes: Int, blockCount: Int) {
        let title = (spec["title"] as? String) ?? "報告文件"
        let subtitle = (spec["subtitle"] as? String) ?? ""
        let font = (spec["cjkFont"] as? String) ?? "PingFang HK"
        let accent = sanitizedHexColor(spec["accent"] as? String, fallback: "173C3C")
        let blocks = (spec["blocks"] as? [[String: Any]]) ?? []
        guard !title.isEmpty || !blocks.isEmpty else {
            throw OfficeBuilderError.invalidSpec("DOCX 需要 title 或 blocks。")
        }

        func run(_ text: String, sizePt: Double = 10.5, bold: Bool = false, color: String = "1F2937") -> String {
            let sz = Int((sizePt * 2.0).rounded())
            let b = bold ? "<w:b/>" : ""
            return "<w:r><w:rPr><w:rFonts w:ascii=\"Arial\" w:hAnsi=\"Arial\" w:eastAsia=\"\(xmlEsc(font))\" w:cs=\"\(xmlEsc(font))\"/><w:color w:val=\"\(color)\"/><w:sz w:val=\"\(sz)\"/><w:szCs w:val=\"\(sz)\"/>\(b)</w:rPr><w:t xml:space=\"preserve\">\(xmlEsc(text))</w:t></w:r>"
        }

        var body: [String] = []
        var rels: [(String, String, String)] = []
        var mediaFiles: [(path: String, data: Data, ext: String)] = []
        var nextRid = 2
        var docpr = 1

        body.append("<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"18\" w:space=\"6\" w:color=\"\(accent)\"/></w:pBdr><w:spacing w:before=\"0\" w:after=\"120\"/></w:pPr>\(run(title, sizePt: 22, bold: true, color: accent))</w:p>")
        if !subtitle.isEmpty {
            body.append("<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"200\"/></w:pPr>\(run(subtitle, sizePt: 11, color: "6B7280"))</w:p>")
        }

        for blk in blocks {
            let type = ((blk["type"] as? String) ?? "paragraph").lowercased()
            switch type {
            case "h1", "heading1":
                body.append("<w:p><w:pPr><w:spacing w:before=\"220\" w:after=\"100\"/></w:pPr>\(run((blk["text"] as? String) ?? "", sizePt: 15, bold: true, color: accent))</w:p>")
            case "h2", "heading2":
                body.append("<w:p><w:pPr><w:spacing w:before=\"160\" w:after=\"80\"/></w:pPr>\(run((blk["text"] as? String) ?? "", sizePt: 12.5, bold: true, color: "111827"))</w:p>")
            case "bullet":
                let text = (blk["text"] as? String) ?? ""
                body.append("<w:p><w:pPr><w:ind w:left=\"360\" w:hanging=\"180\"/><w:spacing w:before=\"30\" w:after=\"50\"/></w:pPr>\(run("•  " + text, sizePt: 10.5))</w:p>")
            case "callout":
                let text = (blk["text"] as? String) ?? ""
                body.append("<w:tbl><w:tblPr><w:tblW w:w=\"9026\" w:type=\"dxa\"/><w:tblBorders><w:top w:val=\"none\"/><w:bottom w:val=\"none\"/><w:right w:val=\"none\"/><w:left w:val=\"single\" w:sz=\"24\" w:space=\"0\" w:color=\"\(accent)\"/></w:tblBorders><w:tblCellMar><w:top w:w=\"120\" w:type=\"dxa\"/><w:bottom w:w=\"120\" w:type=\"dxa\"/><w:left w:w=\"180\" w:type=\"dxa\"/><w:right w:w=\"160\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid><w:gridCol w:w=\"9026\"/></w:tblGrid><w:tr><w:tc><w:tcPr><w:tcW w:w=\"9026\" w:type=\"dxa\"/><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F4F1EA\"/></w:tcPr><w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\"/></w:pPr>\(run(text, sizePt: 10.5, bold: true, color: accent))</w:p></w:tc></w:tr></w:tbl><w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"100\"/></w:pPr></w:p>")
            case "table":
                let headers = (blk["headers"] as? [String]) ?? []
                let rows = (blk["rows"] as? [[String]]) ?? []
                let ncols = max(headers.count, rows.map(\.count).max() ?? 1, 1)
                let colW = 9026 / ncols
                let grid = (0..<ncols).map { _ in "<w:gridCol w:w=\"\(colW)\"/>" }.joined()
                var trs: [String] = []
                if !headers.isEmpty {
                    let cs = (0..<ncols).map { c in
                        let t = c < headers.count ? headers[c] : ""
                        return "<w:tc><w:tcPr><w:tcW w:w=\"\(colW)\" w:type=\"dxa\"/><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(accent)\"/></w:tcPr><w:p><w:pPr><w:spacing w:before=\"40\" w:after=\"40\"/></w:pPr>\(run(t, sizePt: 10, bold: true, color: "FFFFFF"))</w:p></w:tc>"
                    }.joined()
                    trs.append("<w:tr>\(cs)</w:tr>")
                }
                for (ri, r) in rows.enumerated() {
                    let fill = ri % 2 == 0 ? "FFFFFF" : "F4F1EA"
                    let cs = (0..<ncols).map { c in
                        let t = c < r.count ? r[c] : ""
                        return "<w:tc><w:tcPr><w:tcW w:w=\"\(colW)\" w:type=\"dxa\"/><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(fill)\"/></w:tcPr><w:p><w:pPr><w:spacing w:before=\"35\" w:after=\"35\"/></w:pPr>\(run(t, sizePt: 9.8))</w:p></w:tc>"
                    }.joined()
                    trs.append("<w:tr>\(cs)</w:tr>")
                }
                body.append("<w:tbl><w:tblPr><w:tblW w:w=\"9026\" w:type=\"dxa\"/><w:tblBorders><w:top w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D1D5DB\"/><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"0\" w:color=\"\(accent)\"/><w:insideH w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"E5E7EB\"/><w:left w:val=\"none\"/><w:right w:val=\"none\"/><w:insideV w:val=\"none\"/></w:tblBorders><w:tblCellMar><w:top w:w=\"80\" w:type=\"dxa\"/><w:bottom w:w=\"80\" w:type=\"dxa\"/><w:left w:w=\"120\" w:type=\"dxa\"/><w:right w:w=\"120\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>\(grid)</w:tblGrid>\(trs.joined())</w:tbl><w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"120\"/></w:pPr></w:p>")
            case "image":
                let raw = (blk["path"] as? String) ?? ""
                let loaded = try resolveImageData(raw)
                let dim = imageSize(data: loaded.data, ext: loaded.ext)
                let mName = "media/image\(mediaFiles.count + 1).\(dim.normExt)"
                mediaFiles.append(("word/\(mName)", loaded.data, dim.normExt))
                let rid = "rId\(nextRid)"; nextRid += 1
                rels.append((rid, "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image", mName))
                let rawWidthIn = (blk["widthInches"] as? Double) ?? 5.6
                let safeWidthIn = rawWidthIn.isFinite ? min(6.5, max(0.5, rawWidthIn)) : 5.6
                let cx = inches(safeWidthIn)
                let aspect = min(10.0, max(0.05, Double(max(dim.h, 1)) / Double(max(dim.w, 1))))
                let cy = Int((Double(cx) * aspect).rounded())
                let id = docpr; docpr += 1
                body.append("<w:p><w:pPr><w:jc w:val=\"center\"/><w:spacing w:before=\"100\" w:after=\"80\"/></w:pPr><w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(cx)\" cy=\"\(cy)\"/><wp:docPr id=\"\(id)\" name=\"Image \(id)\"/><a:graphic xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:nvPicPr><pic:cNvPr id=\"\(id)\" name=\"Image \(id)\"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed=\"\(rid)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>")
            default:
                body.append("<w:p><w:pPr><w:spacing w:before=\"40\" w:after=\"90\" w:line=\"300\" w:lineRule=\"auto\"/></w:pPr>\(run((blk["text"] as? String) ?? "", sizePt: 10.5))</w:p>")
            }
        }

        let sectPr = "<w:sectPr><w:footerReference w:type=\"default\" r:id=\"rId1\"/><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1440\" w:right=\"1440\" w:bottom=\"1440\" w:left=\"1440\" w:header=\"720\" w:footer=\"720\" w:gutter=\"0\"/></w:sectPr>"
        let docXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\"><w:body>\(body.joined())\(sectPr)</w:body></w:document>"
        let footerXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:ftr xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:p><w:pPr><w:jc w:val=\"center\"/></w:pPr>\(run(title + "  ·  第 ", sizePt: 8.5, color: "6B7280"))<w:r><w:fldSimple w:instr=\"PAGE\"/></w:r>\(run(" 頁", sizePt: 8.5, color: "6B7280"))</w:p></w:ftr>"

        var zip = ZIPArchiveWriter()
        let exts = Set(mediaFiles.map(\.ext))
        var defaults = [
            "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>",
            "<Default Extension=\"xml\" ContentType=\"application/xml\"/>",
        ]
        if exts.contains("png") { defaults.append("<Default Extension=\"png\" ContentType=\"image/png\"/>") }
        if exts.contains("jpeg") { defaults.append("<Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/>") }
        zip.addText(path: "[Content_Types].xml", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">\(defaults.joined())<Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/><Override PartName=\"/word/footer1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml\"/></Types>")
        zip.addText(path: "_rels/.rels", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>")
        let relXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer\" Target=\"footer1.xml\"/>"
            + rels.map { "<Relationship Id=\"\($0.0)\" Type=\"\($0.1)\" Target=\"\($0.2)\"/>" }.joined()
            + "</Relationships>"
        zip.addText(path: "word/_rels/document.xml.rels", text: relXML)
        zip.addText(path: "word/document.xml", text: docXML)
        zip.addText(path: "word/footer1.xml", text: footerXML)
        for mf in mediaFiles {
            zip.addFile(path: mf.path, data: mf.data, storeOnly: true)
        }

        let data = try zip.finalize()
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: outputURL, options: .atomic)
        return (data.count, blocks.count)
    }

    // MARK: - XLSX Builder (Multi-sheet Live Excel Formulas)

    static func buildXLSX(spec: [String: Any], outputURL: URL) throws -> (bytes: Int, sheetCount: Int) {
        guard let sheetsSpec = spec["sheets"] as? [[String: Any]], !sheetsSpec.isEmpty else {
            throw OfficeBuilderError.invalidSpec("sheets 必須為至少包含 1 個工作表的陣列。")
        }

        func colName(_ index: Int) -> String {
            var n = index
            var res = ""
            repeat {
                res = String(UnicodeScalar(65 + (n % 26))!) + res
                n = n / 26 - 1
            } while n >= 0
            return res
        }

        var zip = ZIPArchiveWriter()
        var overrides = [
            "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>",
            "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>",
        ]
        var wbSheets: [String] = []
        var wbRels: [String] = ["<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"]
        var usedSheetNames = Set<String>()

        func utf16Prefix(_ s: String, maxUnits: Int) -> String {
            var units = 0
            var out = ""
            for ch in s {
                let u = ch.utf16.count
                if units + u > maxUnits { break }
                out.append(ch)
                units += u
            }
            return out
        }

        func sanitizeSheetName(_ raw: String, index: Int) -> String {
            let forbidden = CharacterSet(charactersIn: "\\/?*[]:")
            var cleaned = raw.unicodeScalars.map { forbidden.contains($0) ? "-" : String($0) }.joined()
            cleaned = cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "'")))
            if cleaned.isEmpty { cleaned = "Sheet\(index)" }
            let base = utf16Prefix(cleaned, maxUnits: 31)
            let safeBase = base.isEmpty ? "Sheet\(index)" : base
            if usedSheetNames.insert(safeBase.lowercased()).inserted {
                return safeBase
            }
            var suffixNum = 2
            while true {
                let suffix = "-\(suffixNum)"
                let candidate = utf16Prefix(safeBase, maxUnits: max(1, 31 - suffix.utf16.count)) + suffix
                if usedSheetNames.insert(candidate.lowercased()).inserted {
                    return candidate
                }
                suffixNum += 1
            }
        }

        for (si, sh) in sheetsSpec.enumerated() {
            let sNum = si + 1
            let name = sanitizeSheetName((sh["name"] as? String) ?? "Sheet\(sNum)", index: sNum)
            let rows = (sh["rows"] as? [[Any]]) ?? []
            let maxCols = max(rows.map(\.count).max() ?? 1, 1)
            let colsXML = (1...maxCols).map { "<col min=\"\($0)\" max=\"\($0)\" width=\"18\" customWidth=\"1\"/>" }.joined()
            var rowsXML: [String] = []
            for (ri, row) in rows.enumerated() {
                let rNum = ri + 1
                var cells: [String] = []
                for (ci, rawVal) in row.enumerated() {
                    let ref = "\(colName(ci))\(rNum)"
                    if rawVal is NSNull {
                        cells.append("<c r=\"\(ref)\" s=\"\(ri == 0 ? 1 : 0)\" t=\"inlineStr\"><is><t></t></is></c>")
                    } else if ri == 0 {
                        let s = "\(rawVal)"
                        cells.append("<c r=\"\(ref)\" s=\"1\" t=\"inlineStr\"><is><t>\(xmlEsc(s))</t></is></c>")
                    } else if let str = rawVal as? String, str.hasPrefix("=") {
                        let expr = String(str.dropFirst())
                        cells.append("<c r=\"\(ref)\" s=\"2\"><f>\(xmlEsc(expr))</f></c>")
                    } else if let num = rawVal as? NSNumber, !(rawVal is Bool), num.doubleValue.isFinite {
                        cells.append("<c r=\"\(ref)\" s=\"3\"><v>\(num.doubleValue)</v></c>")
                    } else if let num = rawVal as? NSNumber, !(rawVal is Bool), !num.doubleValue.isFinite {
                        cells.append("<c r=\"\(ref)\" s=\"0\" t=\"inlineStr\"><is><t></t></is></c>")
                    } else {
                        let s = "\(rawVal)"
                        cells.append("<c r=\"\(ref)\" s=\"0\" t=\"inlineStr\"><is><t>\(xmlEsc(s))</t></is></c>")
                    }
                }
                rowsXML.append("<row r=\"\(rNum)\">\(cells.joined())</row>")
            }
            let sheetXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews><cols>\(colsXML)</cols><sheetData>\(rowsXML.joined())</sheetData></worksheet>"
            zip.addText(path: "xl/worksheets/sheet\(sNum).xml", text: sheetXML)
            overrides.append("<Override PartName=\"/xl/worksheets/sheet\(sNum).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>")
            wbSheets.append("<sheet name=\"\(xmlEsc(name))\" sheetId=\"\(sNum)\" r:id=\"rId\(sNum + 1)\"/>")
            wbRels.append("<Relationship Id=\"rId\(sNum + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(sNum).xml\"/>")
        }

        // Styles: 0=body, 1=header (dark teal bold white), 2=formula (black), 3=numeric input (blue #,##0.00)
        let stylesXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><styleSheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><fonts count=\"4\"><font><sz val=\"11\"/><name val=\"PingFang HK\"/></font><font><b/><sz val=\"11\"/><color rgb=\"FFFFFFFF\"/><name val=\"PingFang HK\"/></font><font><sz val=\"11\"/><color rgb=\"FF111827\"/><name val=\"PingFang HK\"/></font><font><sz val=\"11\"/><color rgb=\"FF1D4ED8\"/><name val=\"PingFang HK\"/></font></fonts><fills count=\"3\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill><fill><patternFill patternType=\"solid\"><fgColor rgb=\"FF173C3C\"/></patternFill></fill></fills><borders count=\"2\"><border/><border><bottom style=\"thin\"><color rgb=\"FFD1D5DB\"/></bottom></border></borders><cellXfs count=\"4\"><xf fontId=\"0\" fillId=\"0\" borderId=\"1\"/><xf fontId=\"1\" fillId=\"2\" borderId=\"1\" applyFont=\"1\" applyFill=\"1\"/><xf fontId=\"2\" fillId=\"0\" borderId=\"1\" numFmtId=\"4\" applyNumberFormat=\"1\" applyFont=\"1\"/><xf fontId=\"3\" fillId=\"0\" borderId=\"1\" numFmtId=\"4\" applyNumberFormat=\"1\" applyFont=\"1\"/></cellXfs></styleSheet>"

        zip.addText(path: "[Content_Types].xml", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>\(overrides.joined())</Types>")
        zip.addText(path: "_rels/.rels", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>")
        zip.addText(path: "xl/workbook.xml", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets>\(wbSheets.joined())</sheets></workbook>")
        zip.addText(path: "xl/_rels/workbook.xml.rels", text: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(wbRels.joined())</Relationships>")
        zip.addText(path: "xl/styles.xml", text: stylesXML)

        let data = try zip.finalize()
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: outputURL, options: .atomic)
        return (data.count, sheetsSpec.count)
    }
}
