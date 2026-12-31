import XCTest
import UniformTypeIdentifiers
@testable import WorkspacePilot

final class OpenAIRelayClientTests: XCTestCase {
    func testNormalizedBaseURLAndDisplayNames() {
        XCTAssertEqual(
            OpenAIRelayClient.normalizedBaseURL("https://api.openai.com"),
            "https://api.openai.com/v1"
        )
        XCTAssertEqual(
            OpenAIRelayClient.normalizedBaseURL("https://api.openai.com/v1/"),
            "https://api.openai.com/v1"
        )
        XCTAssertEqual(RelayModelCatalog.displayName(for: "gpt-6.3-astra"), "GPT 6.3 Astra")
        XCTAssertEqual(RelayModelCatalog.displayName(for: "deepseek-flash"), "DeepSeek Flash")
        XCTAssertEqual(RelayModelCatalog.shortDisplayName(for: "deepseek-flash"), "DeepSeek Flash")
        XCTAssertTrue(RelayModelCatalog.isImageModel("gpt-image-2.6-sunburst"))
        XCTAssertFalse(RelayModelCatalog.isImageModel("gpt-6.3-astra"))
        XCTAssertFalse(RelayModelCatalog.isImageModel("deepseek-flash"))
    }

    func testCuratedThreeModelsAndDeepSeekRouting() {
        XCTAssertEqual(
            RelayModelCatalog.curatedChatModels,
            ["gpt-6.3-astra", "gpt-6.2-sol", "deepseek-flash"]
        )
        XCTAssertEqual(
            RelayModelCatalog.availableCuratedModels(deepSeekEnabled: false),
            ["gpt-6.3-astra", "gpt-6.2-sol"]
        )
        XCTAssertTrue(RelayModelCatalog.isDeepSeekModel("deepseek-flash"))
        XCTAssertFalse(RelayModelCatalog.isDeepSeekModel("gpt-6.3-astra"))

        let dsEndpoint = RelayModelCatalog.endpoint(for: "deepseek-flash")
        XCTAssertTrue(dsEndpoint.isDeepSeek)
        XCTAssertEqual(dsEndpoint.baseURL, GeneratedRelayConfig.deepSeekBaseURL)

        let relayEndpoint = RelayModelCatalog.endpoint(for: "gpt-6.2-sol")
        XCTAssertFalse(relayEndpoint.isDeepSeek)
        XCTAssertEqual(relayEndpoint.baseURL, GeneratedRelayConfig.baseURL)

        XCTAssertEqual(RelayModelCatalog.metadata(for: "gpt-6.3-astra").categoryTitle, "旗艦全能協作")
        XCTAssertEqual(RelayModelCatalog.metadata(for: "gpt-6.2-sol").categoryTitle, "深入分析與複雜任務")
        XCTAssertEqual(RelayModelCatalog.metadata(for: "deepseek-flash").categoryTitle, "極速推理對話")

        var dsOff: [String: Any] = [:]
        OpenAIRelayClient.applyReasoningOptions(to: &dsOff, effort: "off", isDeepSeek: true)
        XCTAssertEqual((dsOff["thinking"] as? [String: String])?["type"], "disabled")
        XCTAssertNil(dsOff["reasoning_effort"])

        var dsHigh: [String: Any] = [:]
        OpenAIRelayClient.applyReasoningOptions(to: &dsHigh, effort: "high", isDeepSeek: true)
        XCTAssertEqual(dsHigh["reasoning_effort"] as? String, "high")
        XCTAssertNil(dsHigh["thinking"])

        var relayOff: [String: Any] = [:]
        OpenAIRelayClient.applyReasoningOptions(to: &relayOff, effort: "off", isDeepSeek: false)
        XCTAssertEqual(relayOff["reasoning_effort"] as? String, "none")
        XCTAssertNil(relayOff["thinking"])

        var relayMed: [String: Any] = [:]
        OpenAIRelayClient.applyReasoningOptions(to: &relayMed, effort: "medium", isDeepSeek: false)
        XCTAssertEqual(relayMed["reasoning_effort"] as? String, "medium")
    }

    func testNativeToolSchemaExposesBrowserSuite() {
        let names = OpenAIRelayClient.nativeToolsSchema.compactMap { entry -> String? in
            (entry["function"] as? [String: Any])?["name"] as? String
        }
        XCTAssertTrue(names.contains("browser_open"))
        XCTAssertTrue(names.contains("browser_read"))
        XCTAssertTrue(names.contains("browser_click"))
        XCTAssertTrue(names.contains("browser_type"))
        XCTAssertTrue(names.contains("browser_scroll"))
        XCTAssertTrue(names.contains("browser_back"))
        XCTAssertTrue(names.contains("browser_request_user"))
        XCTAssertTrue(names.contains("generate_image"))

        let explicitId = UUID()
        let msg = ChatMessage(id: explicitId, role: .assistant, content: "", modelUsed: "gpt-6.3-astra")
        XCTAssertEqual(msg.id, explicitId)
    }

    func testSanitizeRestoredSessionsClearsOrphanedSpinners() {
        let orphanTool = ToolActivityEvent(toolName: "browser_open", summary: "Opening", completed: false)
        let orphanMsg = ChatMessage(
            role: .assistant,
            content: "",
            toolEvents: [orphanTool],
            modelUsed: "gpt-6.3-astra",
            errorText: nil
        )
        let normalMsg = ChatMessage(
            role: .assistant,
            content: "完成回答",
            modelUsed: "gpt-6.3-astra"
        )
        let session = ChatSession(messages: [orphanMsg, normalMsg])
        let sanitized = AppController.sanitizeRestoredSessions([session])

        XCTAssertEqual(sanitized.count, 1)
        XCTAssertNotNil(sanitized[0].messages[0].errorText)
        XCTAssertTrue(sanitized[0].messages[0].toolEvents[0].completed)
        XCTAssertNil(sanitized[0].messages[1].errorText)
    }
}

extension OpenAIRelayClientTests {
    func testAttachmentHistoryAndTranscript() throws {
        let previous = ChatSession(messages: [ChatMessage(role: .user, content: "以前的對話")])
        let legacyData = try JSONEncoder().encode(previous)
        let restored = try JSONDecoder().decode(ChatSession.self, from: legacyData)
        XCTAssertNil(restored.messages.first?.attachments)
        XCTAssertNil(restored.messages.first?.mode)

        let file = ChatAttachment(id: UUID(), fileName: "年報.pdf", mimeType: "text/plain")
        var question = ChatMessage(role: .user, content: "比較", attachments: [file])
        question.mode = .search
        let session = ChatSession(messages: [question, ChatMessage(role: .assistant, content: "摘要")])
        let data = try JSONEncoder().encode(session)
        let loaded = try JSONDecoder().decode(ChatSession.self, from: data)
        XCTAssertEqual(loaded.messages.first?.attachments, [file])
        XCTAssertEqual(loaded.messages.first?.mode, .search)
        XCTAssertTrue(loaded.transcript.contains("年報.pdf"))
        XCTAssertTrue(loaded.transcript.contains("摘要"))
        XCTAssertFalse(loaded.transcript.contains(file.id.uuidString))
    }

    func testSearchAndMultimodalWireFormat() throws {
        let schema = OpenAIRelayClient.nativeToolsSchema
        XCTAssertTrue(schema.contains { ($0["function"] as? [String: Any])?["name"] as? String == "web_search" })
        let photo = "data:image/jpeg;base64,YQ=="
        let wire = AppController.multimodal(text: "整理", parts: ["[p.3] 文件", photo])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(wire))
        XCTAssertEqual(wire.compactMap { $0["type"] as? String }, ["text", "text", "image_url"])
        XCTAssertEqual(wire[1]["text"] as? String, "[p.3] 文件")
        XCTAssertEqual((wire[2]["image_url"] as? [String: String])?["url"], photo)
    }

    func testWorkspaceCodePreservesIndentationAndLanguage() {
        let blocks = MarkdownMessageView.splitBlocks("使用方法\n```swift\n    let number = 42\n```\n完成")
        XCTAssertEqual(blocks.count, 3)
        guard case let .code(language, content) = blocks[1] else { return XCTFail("Missing code block") }
        XCTAssertEqual(language, "swift")
        XCTAssertEqual(content, "    let number = 42")
    }

    @MainActor
    func testImageGenerationWithoutConfigurationFailsLocally() async throws {
        do {
            _ = try await OpenAIRelayClient.shared.generateImage(baseURL: "", apiKey: "", prompt: "測試")
            XCTFail("Unconfigured request must not be sent")
        } catch is WorkspaceError {
            return
        }
    }

    func testOnlyPlainHTTPSConsoleAddresses() {
        XCTAssertNotNil(WorkspaceAddress.parse(" https://example.com/workspace "))
        for url in ["http://example.com", "file:///tmp", "https://name@example.com",
                    "https://example.com/?q=test", "https://example.com/#section"] {
            XCTAssertNil(WorkspaceAddress.parse(url))
        }
    }

    @MainActor
    func testAttachmentLifecycleAndLimits() async throws {
        let store = AttachmentStore.shared
        let file = try await store.prepare(Data("文字輸入".utf8), name: "內容.txt", type: .plainText)
        let text = try await store.parts([file])
        XCTAssertTrue(text.first?.contains("文字輸入") == true)
        try await store.remove([file])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
        for invalid in [Data(), Data([0, 255]), Data(repeating: 65, count: ChatAttachment.characterLimit + 1)] {
            do {
                let unexpected = try await store.prepare(invalid, name: "invalid.txt", type: .plainText)
                try await store.remove([unexpected])
                XCTFail("Invalid attachment was accepted")
            } catch is WorkspaceError {
                continue
            }
        }
    }
}
