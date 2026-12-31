import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import WorkspacePilot

final class OfficeDocumentExtractorTests: XCTestCase {
    func testExtractsDocxParagraphsAndMarkdownTable() async throws {
        let docXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:p><w:r><w:t>香港財富傳承方案</w:t></w:r></w:p>
            <w:tbl>
              <w:tr>
                <w:tc><w:p><w:r><w:t>年期</w:t></w:r></w:p></w:tc>
                <w:tc><w:p><w:r><w:t>保證回報</w:t></w:r></w:p></w:tc>
              </w:tr>
              <w:tr>
                <w:tc><w:p><w:r><w:t>10年</w:t></w:r></w:p></w:tc>
                <w:tc><w:p><w:r><w:t>4.2%</w:t></w:r></w:p></w:tc>
              </w:tr>
            </w:tbl>
          </w:body>
        </w:document>
        """
        let zipData = buildStoredZip([("word/document.xml", Data(docXML.utf8))])
        let text = try OfficeDocumentExtractor.extractText(from: zipData, fileName: "proposal.docx")
        XCTAssertTrue(text.contains("香港財富傳承方案"))
        XCTAssertTrue(text.contains("| 年期 | 保證回報 |"))
        XCTAssertTrue(text.contains("| 10年 | 4.2% |"))

        let attachment = try await AttachmentStore.shared.prepare(zipData, name: "proposal.docx", type: .data)
        defer { try? FileManager.default.removeItem(at: attachment.url) }
        XCTAssertEqual(attachment.mimeType, "text/plain")
        let parts = try await AttachmentStore.shared.parts([attachment])
        XCTAssertTrue(parts[0].contains("4.2%"))
    }

    func testExtractsXlsxSharedStringsAndNamedSheets() throws {
        let workbook = """
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets><sheet name="回報測算" sheetId="1" r:id="rId1"/></sheets>
        </workbook>
        """
        let rels = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Target="worksheets/sheet1.xml"/>
        </Relationships>
        """
        let sst = """
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <si><t>Item</t></si>
          <si><t>示例项目</t></si>
        </sst>
        """
        let sheet1 = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">
              <c r="A1" t="s"><v>0</v></c>
              <c r="B1" t="inlineStr"><is><t>Amount</t></is></c>
            </row>
            <row r="2">
              <c r="A2" t="s"><v>1</v></c>
              <c r="B2"><v>500000</v></c>
            </row>
          </sheetData>
        </worksheet>
        """
        let zipData = buildStoredZip([
            ("xl/workbook.xml", Data(workbook.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(rels.utf8)),
            ("xl/sharedStrings.xml", Data(sst.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheet1.utf8)),
        ])
        let text = try OfficeDocumentExtractor.extractText(from: zipData, fileName: "calc.xlsx")
        XCTAssertTrue(text.contains("### 工作表：回報測算"))
        XCTAssertTrue(text.contains("| Item | Amount |"))
        XCTAssertTrue(text.contains("| 示例项目 | 500000 |"))
    }

    func testExtractsPptxSlidesInNumericOrder() throws {
        let slide2 = "<p:sld><a:p><a:t>第二頁結論</a:t></a:p></p:sld>"
        let slide10 = "<p:sld><a:p><a:t>第十頁附錄</a:t></a:p></p:sld>"
        let slide1 = "<p:sld><a:p><a:t>第一頁封面</a:t></a:p></p:sld>"
        let zipData = buildStoredZip([
            ("ppt/slides/slide10.xml", Data(slide10.utf8)),
            ("ppt/slides/slide2.xml", Data(slide2.utf8)),
            ("ppt/slides/slide1.xml", Data(slide1.utf8)),
        ])
        let text = try OfficeDocumentExtractor.extractText(from: zipData, fileName: "deck.pptx")
        let r1 = try XCTUnwrap(text.range(of: "第一頁封面"))
        let r2 = try XCTUnwrap(text.range(of: "第二頁結論"))
        let r10 = try XCTUnwrap(text.range(of: "第十頁附錄"))
        XCTAssertLessThan(r1.lowerBound, r2.lowerBound)
        XCTAssertLessThan(r2.lowerBound, r10.lowerBound)
    }

    func testRejectsPathTraversalEntriesInZip() throws {
        let zipData = buildStoredZip([
            ("../evil.xml", Data("bad".utf8)),
            ("word/document.xml", Data("<w:document><w:p><w:r><w:t>安全內容</w:t></w:r></w:p></w:document>".utf8)),
        ])
        let names = try OfficeDocumentExtractor.ZIPArchiveReader.listEntryNames(in: zipData)
        XCTAssertFalse(names.contains("../evil.xml"))
        XCTAssertTrue(names.contains("word/document.xml"))
        let text = try OfficeDocumentExtractor.extractText(from: zipData, fileName: "safe.docx")
        XCTAssertEqual(text, "安全內容")
    }

    private func buildStoredZip(_ files: [(String, Data)]) -> Data {
        var localData = Data()
        var centralDir = Data()
        var entries: [(name: Data, payload: Data, offset: UInt32)] = []

        for (name, payload) in files {
            let nameBytes = Data(name.utf8)
            let offset = UInt32(localData.count)
            localData.appendUInt32(0x04034b50)
            localData.appendUInt16(20)
            localData.appendUInt16(0)
            localData.appendUInt16(0) // stored
            localData.appendUInt16(0)
            localData.appendUInt16(0)
            localData.appendUInt32(0)
            localData.appendUInt32(UInt32(payload.count))
            localData.appendUInt32(UInt32(payload.count))
            localData.appendUInt16(UInt16(nameBytes.count))
            localData.appendUInt16(0)
            localData.append(nameBytes)
            localData.append(payload)
            entries.append((nameBytes, payload, offset))
        }

        let cdOffset = UInt32(localData.count)
        for e in entries {
            centralDir.appendUInt32(0x02014b50)
            centralDir.appendUInt16(20)
            centralDir.appendUInt16(20)
            centralDir.appendUInt16(0)
            centralDir.appendUInt16(0)
            centralDir.appendUInt16(0)
            centralDir.appendUInt16(0)
            centralDir.appendUInt32(0)
            centralDir.appendUInt32(UInt32(e.payload.count))
            centralDir.appendUInt32(UInt32(e.payload.count))
            centralDir.appendUInt16(UInt16(e.name.count))
            centralDir.appendUInt16(0)
            centralDir.appendUInt16(0)
            centralDir.appendUInt16(0)
            centralDir.appendUInt16(0)
            centralDir.appendUInt32(0)
            centralDir.appendUInt32(e.offset)
            centralDir.append(e.name)
        }

        var eocd = Data()
        eocd.appendUInt32(0x06054b50)
        eocd.appendUInt16(0)
        eocd.appendUInt16(0)
        eocd.appendUInt16(UInt16(entries.count))
        eocd.appendUInt16(UInt16(entries.count))
        eocd.appendUInt32(UInt32(centralDir.count))
        eocd.appendUInt32(cdOffset)
        eocd.appendUInt16(0)

        return localData + centralDir + eocd
    }
}

private extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
