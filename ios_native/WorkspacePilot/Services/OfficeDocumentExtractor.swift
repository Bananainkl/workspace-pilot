import Foundation
import zlib

/// Zero-dependency pure-Swift extractor for modern Office XML containers
/// (`.docx`, `.xlsx`, `.pptx`) backed by `libz.tbd` raw deflate inflation.
/// Rejects zip-bombs and unsafe traversal paths before extracting.
enum OfficeDocumentExtractor {
    private static let maxEntryUncompressedBytes = 16 * 1024 * 1024
    private static let maxTotalUncompressedBytes = 32 * 1024 * 1024
    private static let maxEntries = 2000

    enum Kind: String, Sendable {
        case docx
        case xlsx
        case pptx
    }

    static func detectKind(fileName: String, data: Data) -> Kind? {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".docx") { return .docx }
        if lower.hasSuffix(".xlsx") { return .xlsx }
        if lower.hasSuffix(".pptx") { return .pptx }
        guard data.starts(with: [0x50, 0x4B, 0x03, 0x04]),
              let names = try? ZIPArchiveReader.listEntryNames(in: data) else {
            return nil
        }
        if names.contains("word/document.xml") { return .docx }
        if names.contains("xl/workbook.xml") { return .xlsx }
        if names.contains(where: { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }) {
            return .pptx
        }
        return nil
    }

    static func extractText(from data: Data, fileName: String, maxChars: Int = 120_000) throws -> String {
        guard let kind = detectKind(fileName: fileName, data: data) else {
            throw WorkspaceError("無法識別 Office 文件格式：\(fileName)")
        }
        let zip = try ZIPArchiveReader(data: data)
        let raw: String
        switch kind {
        case .docx:
            raw = try extractDocx(zip: zip)
        case .xlsx:
            raw = try extractXlsx(zip: zip)
        case .pptx:
            raw = try extractPptx(zip: zip)
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw WorkspaceError("此 Office 文件不包含可讀取的文字內容。")
        }
        if trimmed.count > maxChars {
            return String(trimmed.prefix(maxChars)) + "\n\n[…文件過長（共 \(trimmed.count) 字），已截取前 \(maxChars) 字，建議分段提問…]"
        }
        return trimmed
    }

    // MARK: - DOCX

    private static func extractDocx(zip: ZIPArchiveReader) throws -> String {
        guard let xmlData = try zip.extract(path: "word/document.xml") else {
            throw WorkspaceError("DOCX 缺少 word/document.xml。")
        }
        let parser = DocxXMLParser()
        let xml = XMLParser(data: xmlData)
        xml.delegate = parser
        guard xml.parse() else {
            throw WorkspaceError("DOCX 內容解析失敗。")
        }
        return parser.outputLines.joined(separator: "\n\n")
    }

    private final class DocxXMLParser: NSObject, XMLParserDelegate {
        var outputLines: [String] = []
        private var tableDepth = 0
        private var inRow = false
        private var inCell = false
        private var inText = false
        private var currentParagraph = ""
        private var currentRow: [String] = []
        private var currentCell = ""
        private var tableRows: [[String]] = []
        private var tableStack: [[[String]]] = []
        private var rowStack: [[String]] = []
        private var cellStack: [String] = []

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = localName(elementName)
            switch local {
            case "tbl":
                if tableDepth > 0 {
                    tableStack.append(tableRows)
                    rowStack.append(currentRow)
                    cellStack.append(currentCell)
                }
                tableDepth += 1
                tableRows = []
            case "tr":
                inRow = true
                currentRow = []
            case "tc":
                inCell = true
                currentCell = ""
            case "p":
                if !inCell { currentParagraph = "" }
            case "t":
                inText = true
            case "tab":
                if inCell { currentCell.append("\t") } else { currentParagraph.append(" ") }
            case "br":
                if inCell { currentCell.append(" ") } else { currentParagraph.append("\n") }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard inText else { return }
            if inCell { currentCell.append(string) } else { currentParagraph.append(string) }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let local = localName(elementName)
            switch local {
            case "t":
                inText = false
            case "p":
                if inCell {
                    let clean = currentCell.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty && !clean.hasSuffix(" ") {
                        currentCell.append(" ")
                    }
                } else {
                    let clean = currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { outputLines.append(clean) }
                    currentParagraph = ""
                }
            case "tc":
                if inRow {
                    let cleaned = currentCell
                        .replacingOccurrences(of: "\n", with: " ")
                        .replacingOccurrences(of: "|", with: "\\|")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    currentRow.append(cleaned)
                }
                inCell = false
                currentCell = ""
            case "tr":
                if tableDepth > 0 && !currentRow.isEmpty {
                    tableRows.append(currentRow)
                }
                inRow = false
                currentRow = []
            case "tbl":
                if !tableRows.isEmpty {
                    let rendered = renderMarkdownTable(tableRows)
                    if tableDepth == 1 {
                        outputLines.append(rendered)
                        tableRows = []
                    } else if let prevCell = cellStack.popLast() {
                        let flat = tableRows.map { $0.joined(separator: " / ") }.joined(separator: "; ")
                        let restored = prevCell.isEmpty ? flat : "\(prevCell) \(flat)"
                        currentRow = rowStack.popLast() ?? []
                        tableRows = tableStack.popLast() ?? []
                        currentCell = restored
                        inCell = true
                        inRow = true
                        tableDepth = max(0, tableDepth - 1)
                        return
                    }
                }
                if tableDepth > 1 {
                    currentCell = cellStack.popLast() ?? ""
                    currentRow = rowStack.popLast() ?? []
                    tableRows = tableStack.popLast() ?? []
                    inCell = true
                    inRow = true
                } else {
                    tableRows = []
                }
                tableDepth = max(0, tableDepth - 1)
            default:
                break
            }
        }
    }

    // MARK: - XLSX

    private static func extractXlsx(zip: ZIPArchiveReader) throws -> String {
        let sharedStrings: [String]
        if let sstData = try zip.extract(path: "xl/sharedStrings.xml") {
            let p = SharedStringsParser()
            let xml = XMLParser(data: sstData)
            xml.delegate = p
            sharedStrings = xml.parse() ? p.strings : []
        } else {
            sharedStrings = []
        }

        var relTargets: [String: String] = [:]
        if let relData = try zip.extract(path: "xl/_rels/workbook.xml.rels") {
            let p = RelsParser()
            let xml = XMLParser(data: relData)
            xml.delegate = p
            if xml.parse() { relTargets = p.targets }
        }

        var sheetSpecs: [(name: String, path: String)] = []
        if let wbData = try zip.extract(path: "xl/workbook.xml") {
            let p = WorkbookParser()
            let xml = XMLParser(data: wbData)
            xml.delegate = p
            if xml.parse() {
                for sheet in p.sheets {
                    let target = relTargets[sheet.rId] ?? ""
                    let normalized = normalizeWorkbookTarget(target)
                    if !normalized.isEmpty {
                        sheetSpecs.append((name: sheet.name, path: normalized))
                    }
                }
            }
        }

        if sheetSpecs.isEmpty {
            let fallback = zip.entryNames
                .filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
                .sorted(by: numericPathOrder)
            sheetSpecs = fallback.enumerated().map { ("Sheet\($0.offset + 1)", $0.element) }
        }

        var sections: [String] = []
        for spec in sheetSpecs {
            guard let sData = try zip.extract(path: spec.path) else { continue }
            let parser = WorksheetParser(sharedStrings: sharedStrings)
            let xml = XMLParser(data: sData)
            xml.delegate = parser
            guard xml.parse(), !parser.rows.isEmpty else { continue }
            sections.append("### 工作表：\(spec.name)\n\n\(renderMarkdownTable(parser.rows))")
        }
        return sections.joined(separator: "\n\n")
    }

    private static func normalizeWorkbookTarget(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("/") {
            return String(trimmed.dropFirst())
        }
        if trimmed.hasPrefix("xl/") {
            return trimmed
        }
        return "xl/\(trimmed)"
    }

    private final class SharedStringsParser: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var inSi = false
        private var inT = false
        private var inPhonetic = false
        private var buffer = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = localName(elementName)
            if local == "si" {
                inSi = true
                buffer = ""
            } else if local == "rPh" {
                inPhonetic = true
            } else if local == "t" && inSi && !inPhonetic {
                inT = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inT && !inPhonetic { buffer.append(string) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let local = localName(elementName)
            if local == "rPh" {
                inPhonetic = false
            } else if local == "t" {
                inT = false
            } else if local == "si" {
                strings.append(buffer)
                inSi = false
                buffer = ""
            }
        }
    }

    private final class RelsParser: NSObject, XMLParserDelegate {
        var targets: [String: String] = [:]

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if localName(elementName) == "Relationship",
               let id = attributeDict["Id"],
               let target = attributeDict["Target"] {
                targets[id] = target
            }
        }
    }

    private final class WorkbookParser: NSObject, XMLParserDelegate {
        var sheets: [(name: String, rId: String)] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if localName(elementName) == "sheet",
               let name = attributeDict["name"] {
                let rId = attributeDict["r:id"] ?? attributeDict.first(where: { $0.key.hasSuffix(":id") || $0.key == "id" })?.value ?? ""
                sheets.append((name: name, rId: rId))
            }
        }
    }

    private final class WorksheetParser: NSObject, XMLParserDelegate {
        let sharedStrings: [String]
        var rows: [[String]] = []
        private var currentCells: [(col: Int, value: String)] = []
        private var currentRef = ""
        private var currentType = ""
        private var inValue = false
        private var inFormula = false
        private var inInlineText = false
        private var buffer = ""
        private var formulaBuffer = ""

        init(sharedStrings: [String]) {
            self.sharedStrings = sharedStrings
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = localName(elementName)
            switch local {
            case "row":
                currentCells = []
            case "c":
                currentRef = attributeDict["r"] ?? ""
                currentType = attributeDict["t"] ?? ""
                buffer = ""
                formulaBuffer = ""
            case "v":
                inValue = true
                buffer = ""
            case "f":
                inFormula = true
                formulaBuffer = ""
            case "t":
                if currentType == "inlineStr" {
                    inInlineText = true
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inValue || inInlineText {
                buffer.append(string)
            } else if inFormula {
                formulaBuffer.append(string)
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let local = localName(elementName)
            switch local {
            case "v":
                inValue = false
            case "f":
                inFormula = false
            case "t":
                inInlineText = false
            case "c":
                let resolved: String
                if currentType == "s", let idx = Int(buffer.trimmingCharacters(in: .whitespacesAndNewlines)),
                   sharedStrings.indices.contains(idx) {
                    resolved = sharedStrings[idx]
                } else if currentType == "b" {
                    resolved = buffer.trimmingCharacters(in: .whitespacesAndNewlines) == "1" ? "TRUE" : "FALSE"
                } else if !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resolved = buffer
                } else if !formulaBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resolved = "=\(formulaBuffer.trimmingCharacters(in: .whitespacesAndNewlines))"
                } else {
                    resolved = buffer
                }
                let cleaned = resolved
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "|", with: "\\|")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let colIdx = columnIndex(from: currentRef) ?? currentCells.count
                currentCells.append((col: colIdx, value: cleaned))
                currentType = ""
                currentRef = ""
                buffer = ""
            case "row":
                guard !currentCells.isEmpty else { return }
                let maxCol = min(64, currentCells.map(\.col).max() ?? 0)
                var row = [String](repeating: "", count: maxCol + 1)
                for cell in currentCells where cell.col >= 0 && cell.col <= maxCol {
                    row[cell.col] = cell.value
                }
                if row.contains(where: { !$0.isEmpty }) {
                    rows.append(row)
                }
                currentCells = []
            default:
                break
            }
        }
    }

    // MARK: - PPTX

    private static func extractPptx(zip: ZIPArchiveReader) throws -> String {
        let slides = zip.entryNames
            .filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
            .sorted(by: numericPathOrder)
        var sections: [String] = []
        for (idx, path) in slides.enumerated() {
            guard let data = try zip.extract(path: path) else { continue }
            let parser = PptxSlideParser()
            let xml = XMLParser(data: data)
            xml.delegate = parser
            guard xml.parse() else { continue }
            let body = parser.lines.joined(separator: "\n")
            if !body.isEmpty {
                sections.append("### 第 \(idx + 1) 頁\n\n\(body)")
            }
        }
        return sections.joined(separator: "\n\n")
    }

    private final class PptxSlideParser: NSObject, XMLParserDelegate {
        var lines: [String] = []
        private var inText = false
        private var currentParagraph = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = localName(elementName)
            if local == "p" {
                currentParagraph = ""
            } else if local == "t" {
                inText = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { currentParagraph.append(string) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let local = localName(elementName)
            if local == "t" {
                inText = false
            } else if local == "p" {
                let clean = currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { lines.append(clean) }
                currentParagraph = ""
            }
        }
    }

    // MARK: - Helpers

    private static func localName(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...])
        }
        return elementName
    }

    private static func columnIndex(from cellRef: String) -> Int? {
        guard !cellRef.isEmpty else { return nil }
        var value = 0
        var seenLetter = false
        let lowerRef = cellRef.uppercased()
        for scalar in lowerRef.unicodeScalars {
            if scalar.value >= 65 && scalar.value <= 90 {
                seenLetter = true
                if value > 16_384 {
                    return 16_384
                }
                value = value * 26 + Int(scalar.value - 64)
                if value > 16_384 {
                    return 16_384
                }
            } else {
                break
            }
        }
        return seenLetter ? (value - 1) : nil
    }

    private static func numericPathOrder(_ a: String, _ b: String) -> Bool {
        let numA = trailingDigits(a)
        let numB = trailingDigits(b)
        if numA != numB { return numA < numB }
        return a < b
    }

    private static func trailingDigits(_ s: String) -> Int {
        let digits = s.reversed().drop { !$0.isNumber }.prefix { $0.isNumber }.reversed()
        return Int(String(digits)) ?? Int.max
    }

    private static func renderMarkdownTable(_ rows: [[String]]) -> String {
        guard !rows.isEmpty else { return "" }
        let width = max(1, min(40, rows.map(\.count).max() ?? 1))
        func formatRow(_ row: [String]) -> String {
            let padded = (0..<width).map { $0 < row.count ? row[$0] : "" }
            return "| " + padded.joined(separator: " | ") + " |"
        }
        var lines: [String] = []
        lines.append(formatRow(rows[0]))
        lines.append("| " + [String](repeating: "---", count: width).joined(separator: " | ") + " |")
        for row in rows.dropFirst() {
            lines.append(formatRow(row))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Minimal Safe ZIP Reader

    struct ZIPEntry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
    }

    final class ZIPArchiveReader {
        private let bytes: [UInt8]
        private let entriesByName: [String: ZIPEntry]
        private var totalExtractedBytes = 0

        var entryNames: [String] { Array(entriesByName.keys) }

        init(data: Data) throws {
            let raw = [UInt8](data)
            self.bytes = raw
            let parsed = try Self.parseCentralDirectory(bytes: raw)
            var map: [String: ZIPEntry] = [:]
            for entry in parsed {
                map[entry.name] = entry
            }
            self.entriesByName = map
        }

        static func listEntryNames(in data: Data) throws -> Set<String> {
            let entries = try parseCentralDirectory(bytes: [UInt8](data))
            return Set(entries.map(\.name))
        }

        func extract(path: String) throws -> Data? {
            guard let entry = entriesByName[path] else { return nil }
            guard Int(entry.uncompressedSize) <= OfficeDocumentExtractor.maxEntryUncompressedBytes else {
                throw WorkspaceError("Office 內部條目過大，已拒絕解壓：\(path)")
            }
            guard totalExtractedBytes + Int(entry.uncompressedSize) <= OfficeDocumentExtractor.maxTotalUncompressedBytes else {
                throw WorkspaceError("Office 檔案解壓總量超過上限（32 MB）。")
            }

            let offset = Int(entry.localHeaderOffset)
            guard offset + 30 <= bytes.count, Self.readUInt32(bytes, offset) == 0x04034b50 else {
                throw WorkspaceError("ZIP 檔案標頭損毀：\(path)")
            }
            let nameLen = Int(Self.readUInt16(bytes, offset + 26))
            let extraLen = Int(Self.readUInt16(bytes, offset + 28))
            let dataStart = offset + 30 + nameLen + extraLen
            let compLen = Int(entry.compressedSize)
            guard dataStart >= 0, compLen >= 0, dataStart + compLen <= bytes.count else {
                throw WorkspaceError("ZIP 資料區間越界：\(path)")
            }

            let payload = Array(bytes[dataStart..<(dataStart + compLen)])
            let out: Data
            switch entry.compressionMethod {
            case 0:
                out = Data(payload)
            case 8:
                out = try rawInflate(payload, limit: OfficeDocumentExtractor.maxEntryUncompressedBytes)
            default:
                throw WorkspaceError("不支援的 ZIP 壓縮方式（\(entry.compressionMethod)）：\(path)")
            }
            totalExtractedBytes += out.count
            return out
        }

        private static func parseCentralDirectory(bytes: [UInt8]) throws -> [ZIPEntry] {
            guard bytes.count >= 22 else { throw WorkspaceError("檔案過短，非有效 ZIP / Office 文件。") }
            let searchStart = max(0, bytes.count - 65557)
            var eocdOffset: Int?
            var i = bytes.count - 22
            while i >= searchStart {
                if readUInt32(bytes, i) == 0x06054b50 {
                    eocdOffset = i
                    break
                }
                i -= 1
            }
            guard let eocd = eocdOffset else {
                throw WorkspaceError("找不到 ZIP 目錄尾端（非有效 Office 文件）。")
            }
            let entryCount = Int(readUInt16(bytes, eocd + 10))
            let cdOffset = Int(readUInt32(bytes, eocd + 16))
            guard entryCount >= 0, entryCount <= OfficeDocumentExtractor.maxEntries, cdOffset >= 0 else {
                throw WorkspaceError("Office ZIP 目錄數量異常。")
            }

            var cursor = cdOffset
            var entries: [ZIPEntry] = []
            entries.reserveCapacity(entryCount)
            for _ in 0..<entryCount {
                guard cursor + 46 <= bytes.count, readUInt32(bytes, cursor) == 0x02014b50 else {
                    throw WorkspaceError("ZIP 中央目錄損毀。")
                }
                let method = readUInt16(bytes, cursor + 10)
                let compSize = readUInt32(bytes, cursor + 20)
                let uncompSize = readUInt32(bytes, cursor + 24)
                let nameLen = Int(readUInt16(bytes, cursor + 28))
                let extraLen = Int(readUInt16(bytes, cursor + 30))
                let commentLen = Int(readUInt16(bytes, cursor + 32))
                let localOffset = readUInt32(bytes, cursor + 42)
                let nameStart = cursor + 46
                let nameEnd = nameStart + nameLen
                guard nameEnd <= bytes.count else {
                    throw WorkspaceError("ZIP 檔名區間越界。")
                }
                let name = String(decoding: bytes[nameStart..<nameEnd], as: UTF8.self)
                cursor = nameEnd + extraLen + commentLen
                if name.hasPrefix("/") || name.contains("..") || name.contains("\\") {
                    continue
                }
                entries.append(ZIPEntry(
                    name: name,
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset
                ))
            }
            return entries
        }

        private static func readUInt16(_ b: [UInt8], _ offset: Int) -> UInt16 {
            UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
        }

        private static func readUInt32(_ b: [UInt8], _ offset: Int) -> UInt32 {
            UInt32(b[offset])
                | (UInt32(b[offset + 1]) << 8)
                | (UInt32(b[offset + 2]) << 16)
                | (UInt32(b[offset + 3]) << 24)
        }

        private func rawInflate(_ input: [UInt8], limit: Int) throws -> Data {
            var stream = z_stream()
            // Raw deflate (-MAX_WBITS) as used in standard ZIP entries.
            let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard initStatus == Z_OK else {
                throw WorkspaceError("ZIP 解壓初始化失敗。")
            }
            defer { inflateEnd(&stream) }

            var output = Data()
            let chunkSize = 64 * 1024
            var buffer = [UInt8](repeating: 0, count: chunkSize)
            var errorStatus: Int32 = Z_OK
            var exceededLimit = false

            input.withUnsafeBytes { rawIn in
                guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
                stream.next_in = UnsafeMutablePointer(mutating: inBase)
                stream.avail_in = uInt(input.count)
                var finished = false
                while !finished {
                    buffer.withUnsafeMutableBytes { rawOut in
                        guard let outBase = rawOut.bindMemory(to: Bytef.self).baseAddress else {
                            finished = true
                            return
                        }
                        stream.next_out = outBase
                        stream.avail_out = uInt(chunkSize)
                        let status = inflate(&stream, Z_NO_FLUSH)
                        let produced = chunkSize - Int(stream.avail_out)
                        if produced > 0 {
                            if output.count + produced > limit {
                                exceededLimit = true
                                finished = true
                                return
                            }
                            output.append(outBase, count: produced)
                        }
                        if status == Z_STREAM_END {
                            finished = true
                        } else if status != Z_OK {
                            errorStatus = status
                            finished = true
                        } else if stream.avail_in == 0 && stream.avail_out > 0 {
                            finished = true
                        }
                    }
                }
            }
            if exceededLimit {
                throw WorkspaceError("Office 內部條目解壓超過大小限制。")
            }
            guard errorStatus == Z_OK else {
                throw WorkspaceError("ZIP 資料解壓失敗（錯誤碼 \(errorStatus)）。")
            }
            return output
        }
    }
}
