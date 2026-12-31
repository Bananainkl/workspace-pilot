import XCTest
@testable import WorkspacePilot

final class SessionMemoryLedgerTests: XCTestCase {
    func testLegacySessionWithoutLedgerDecodesCleanly() throws {
        let json = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "title": "舊會話",
          "createdAt": "2026-12-20T00:00:00Z",
          "updatedAt": "2026-12-20T00:00:00Z",
          "messages": [],
          "pinned": false
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let session = try decoder.decode(ChatSession.self, from: Data(json.utf8))
        XCTAssertEqual(session.title, "舊會話")
        XCTAssertNil(session.memoryLedger)
    }

    func testLedgerMergeDeduplicatesAndRendersAnchor() {
        var ledger = SessionMemoryLedger()
        ledger.merge(
            goal: "比較 GS 與 LV2 並產出香港繁體摘要",
            addFacts: ["GS 第20年預期IRR 5.8%", "GS 第20年預期IRR 5.8%", "LV2 幣種選項：USD/HKD"],
            steps: [
                LedgerStep(title: "核對官方單張", status: .done),
                LedgerStep(title: "起草客戶方案", status: .inProgress),
            ],
            addArtifacts: ["proposal.docx", "proposal.docx", "calc.xlsx"]
        )
        XCTAssertEqual(ledger.confirmedFacts.count, 2)
        XCTAssertEqual(ledger.artifacts.count, 2)
        let prompt = ledger.renderAnchorPrompt() ?? ""
        XCTAssertTrue(prompt.contains("<workspace-pilot-session-ledger>"))
        XCTAssertTrue(prompt.contains("GS 第20年預期IRR 5.8%"))
        XCTAssertTrue(prompt.contains("- [x] 核對官方單張"))
        XCTAssertTrue(prompt.contains("- [/] 起草客戶方案"))
        XCTAssertTrue(prompt.contains("calc.xlsx"))
    }

    func testCompactionPreservesSessionLedgerToolOutputs() {
        let bulky = String(repeating: "A", count: 4000)
        let ledgerOut = "<workspace-pilot-session-ledger>\n" + String(repeating: "事實：4.2%\n", count: 350) + "</workspace-pilot-session-ledger>"
        let messages: [[String: Any]] = [
            ["role": "tool", "content": ledgerOut],
            ["role": "tool", "content": bulky],
            ["role": "tool", "content": "recent"],
        ]
        let compacted = AppController.compactHistoricalToolMessages(messages, keepRecentVerbatim: 1, maxOldChars: 200)
        XCTAssertEqual(compacted[0]["content"] as? String, ledgerOut)
        XCTAssertTrue((compacted[1]["content"] as? String)?.contains("歷史檢索原文已摺疊") == true)
        XCTAssertEqual(compacted[2]["content"] as? String, "recent")
    }

    func testNativeToolsSchemaExposesSessionMemoryTools() {
        let names = OpenAIRelayClient.nativeToolsSchema.compactMap {
            ($0["function"] as? [String: Any])?["name"] as? String
        }
        XCTAssertTrue(names.contains("session_memory_read"))
        XCTAssertTrue(names.contains("session_memory_update"))
    }

    func testLegacyChatMessageDecodesWithoutAutoResumePendingAndRoundTrips() throws {
        let legacyJSON = """
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "role": "assistant",
          "content": "partial",
          "createdAt": "2026-12-20T00:00:00Z",
          "citations": [],
          "mediaItems": [],
          "toolEvents": []
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ChatMessage.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.autoResumePending)

        var pending = decoded
        pending.checkpointWireJSON = "[{\"role\":\"user\",\"content\":\"hi\"}]"
        pending.completedRounds = 4
        pending.canResume = true
        pending.autoResumePending = true

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let roundTripped = try decoder.decode(ChatMessage.self, from: encoder.encode(pending))
        XCTAssertEqual(roundTripped.completedRounds, 4)
        XCTAssertEqual(roundTripped.canResume, true)
        XCTAssertEqual(roundTripped.autoResumePending, true)
        XCTAssertEqual(roundTripped.checkpointWireJSON, pending.checkpointWireJSON)
    }
}
