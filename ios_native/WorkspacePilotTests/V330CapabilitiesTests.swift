import XCTest
@testable import WorkspacePilot

final class V330CapabilitiesTests: XCTestCase {
    private func makeTestPNG(width: Int = 64, height: Int = 48) -> Data {
        // Build a valid minimal RGB PNG using CoreGraphics via UIImage.
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        let img = renderer.image { ctx in
            UIColor(red: 0.09, green: 0.24, blue: 0.24, alpha: 1.0).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return img.pngData() ?? Data()
    }

    func testOfficePPTXVisualGateAndRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-pilot-office-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let badSpec: [String: Any] = [
            "slides": [
                ["layout": "cover", "title": "A"],
                ["layout": "content", "title": "B", "bullets": ["重點"]],
                ["layout": "closing", "title": "C"],
            ],
        ]
        XCTAssertThrowsError(
            try OfficeDocumentBuilder.buildPPTX(
                spec: badSpec,
                outputURL: tmp.appendingPathComponent("bad.pptx"),
                resolveImageData: { _ in throw OfficeBuilderError.missingImage("missing") }
            )
        )

        let png = makeTestPNG()
        let okSpec: [String: Any] = [
            "deckTitle": "Workspace Pilot HK",
            "slides": [
                ["layout": "cover", "title": "香港繁體簡報", "subtitle": "測試封面", "imagePath": "assets/cover.png"],
                ["layout": "kpi_grid", "title": "核心指標", "metrics": [["value": "99%", "label": "可用率"]]],
                ["layout": "closing", "title": "謝謝"],
            ],
        ]
        let outPPTX = tmp.appendingPathComponent("ok.pptx")
        let built = try OfficeDocumentBuilder.buildPPTX(spec: okSpec, outputURL: outPPTX) { _ in (png, "png") }
        XCTAssertEqual(built.slideCount, 3)
        XCTAssertEqual(built.imageCount, 1)
        XCTAssertEqual(built.theme, "illustrated_atlas")
        let pptxText = try OfficeDocumentExtractor.extractText(from: Data(contentsOf: outPPTX), fileName: "ok.pptx")
        XCTAssertTrue(pptxText.contains("香港繁體簡報"))

        let outDOCX = tmp.appendingPathComponent("ok.docx")
        let docSpec: [String: Any] = [
            "title": "示例项目报告",
            "blocks": [
                ["type": "h1", "text": "執行摘要"],
                ["type": "callout", "text": "關鍵結論已核實"],
                ["type": "table", "headers": ["項目", "數值"], "rows": [["回報率", "6.2%"]]],
            ],
        ]
        let builtDoc = try OfficeDocumentBuilder.buildDOCX(spec: docSpec, outputURL: outDOCX) { _ in (png, "png") }
        XCTAssertGreaterThan(builtDoc.bytes, 100)
        let docText = try OfficeDocumentExtractor.extractText(from: Data(contentsOf: outDOCX), fileName: "ok.docx")
        XCTAssertTrue(docText.contains("示例项目报告"))

        let outXLSX = tmp.appendingPathComponent("ok.xlsx")
        let xlsxSpec: [String: Any] = [
            "sheets": [
                ["name": "Summary", "rows": [["Item", "Amount"], ["A", 100], ["B", 200], ["Total", "=SUM(B2:B3)"]]],
            ],
        ]
        let builtXls = try OfficeDocumentBuilder.buildXLSX(spec: xlsxSpec, outputURL: outXLSX)
        XCTAssertEqual(builtXls.sheetCount, 1)
        let xlsText = try OfficeDocumentExtractor.extractText(from: Data(contentsOf: outXLSX), fileName: "ok.xlsx")
        XCTAssertTrue(xlsText.contains("Summary"))
    }

    func testUserMemoryRedactionAndProjectHandoffAndMultiHunkPatch() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-pilot-mem-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let userStore = UserMemoryStore(globalDirURL: tmp.appendingPathComponent(".global", isDirectory: true))
        let saved = try await userStore.saveContent("偏好：PingFang HK\ntoken=sk-1234567890abcdefghijklmnop")
        XCTAssertFalse(saved.content.contains("sk-1234567890"))
        XCTAssertTrue(saved.content.contains("[REDACTED]"))

        let wsStore = SandboxWorkspaceStore(rootURL: tmp.appendingPathComponent("projects", isDirectory: true))
        let dir = try await wsStore.ensureProject(slug: "hk-test", displayName: "香港項目", goal: "驗證自動交接")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: "MEMORY.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: ".workspace-pilot/HANDOFF.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: ".workspace-pilot/project.json").path))

        let handoff = try await wsStore.autoRecordTurnHandoff(
            projectSlug: "hk-test",
            summary: "已完成簡報初稿",
            touchedFiles: ["outputs/deck.pptx"]
        )
        XCTAssertTrue(handoff.contains("已完成簡報初稿"))

        _ = try await wsStore.writeTextFile(projectSlug: "hk-test", relativePath: "notes.txt", content: "line1\nline2\nline3\n")
        let patch = """
        *** Begin Patch
        *** Update File: notes.txt
        @@
         line1
        -line2
        +LINE2
        *** Update File: notes.txt
        @@
        -line3
        +LINE3
        *** End Patch
        """
        _ = try await wsStore.applyPatch(projectSlug: "hk-test", patchText: patch)
        let after = try await wsStore.readFileWithLineNumbers(projectSlug: "hk-test", relativePath: "notes.txt")
        XCTAssertTrue(after.contains("LINE2"))
        XCTAssertTrue(after.contains("LINE3"))
    }

    func testEightTurnRetrospectionThresholdAndReset() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-pilot-retro-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = UserMemoryStore(globalDirURL: tmp)
        XCTAssertEqual(UserMemoryStore.retrospectionInterval, 8)
        for turn in 1..<8 {
            let shouldRun = try await store.recordSubstantiveTurn()
            XCTAssertFalse(shouldRun, "Turn \(turn) should not trigger retrospection yet")
        }
        let eighthTriggers = try await store.recordSubstantiveTurn()
        XCTAssertTrue(eighthTriggers, "Turn 8 must trigger automatic retrospection")

        let completed = try await store.markRetrospectionCompleted(appendingDigest: "- 已驗證第 8 輪自動復盤觸發與歸零")
        XCTAssertEqual(completed.substantiveTurnCount, 0)
        XCTAssertNotNil(completed.lastRetrospectionAt)
        XCTAssertTrue(completed.content.contains("已驗證第 8 輪自動復盤觸發與歸零"))
    }
}
