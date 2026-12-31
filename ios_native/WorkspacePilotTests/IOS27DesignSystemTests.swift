import SwiftUI
import XCTest
@testable import WorkspacePilot

final class IOS27DesignSystemTests: XCTestCase {
    func testSelectedPillContrastPassesWCAGAcrossAllFourStates() {
        let cases: [(ColorScheme, ColorSchemeContrast, Double)] = [
            (.light, .standard, 4.5),
            (.light, .increased, 7.0),
            (.dark, .standard, 7.0),
            (.dark, .increased, 7.0),
        ]
        for (scheme, contrast, minRatio) in cases {
            let palette = WorkspacePilotPalette.resolve(colorScheme: scheme, contrast: contrast)
            let ratio = WorkspacePilotPalette.contrastRatio(fg: palette.kbPillFgRGBA, bg: palette.kbPillBgRGBA)
            XCTAssertGreaterThanOrEqual(
                ratio,
                minRatio,
                "KB pill contrast \(ratio) below \(minRatio) for scheme=\(scheme), contrast=\(contrast)"
            )
        }
    }

    func testAccentContrastPassesWCAGAcrossAllFourStates() {
        for scheme in [ColorScheme.light, .dark] {
            for contrast in [ColorSchemeContrast.standard, .increased] {
                let palette = WorkspacePilotPalette.resolve(colorScheme: scheme, contrast: contrast)
                let ratio = WorkspacePilotPalette.contrastRatio(fg: palette.accentFgRGBA, bg: palette.accentRGBA)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "Accent contrast \(ratio) too low")
            }
        }
    }

    func testUserBubbleContrastPassesWCAGAcrossAllFourStates() {
        for scheme in [ColorScheme.light, .dark] {
            for contrast in [ColorSchemeContrast.standard, .increased] {
                let palette = WorkspacePilotPalette.resolve(colorScheme: scheme, contrast: contrast)
                let ratio = WorkspacePilotPalette.contrastRatio(
                    fg: rgbTuple(palette.userBubbleForeground, scheme: scheme),
                    bg: rgbTuple(palette.userBubbleBackground, scheme: scheme)
                )
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    7.0,
                    "User bubble contrast \(ratio) below 7.0 for \(scheme)/\(contrast)"
                )
            }
        }
    }

    func testSelectedSidebarRowAndDisabledSendContrastPassWCAG() {
        for scheme in [ColorScheme.light, .dark] {
            for contrast in [ColorSchemeContrast.standard, .increased] {
                let palette = WorkspacePilotPalette.resolve(colorScheme: scheme, contrast: contrast)
                let pillBg = rgbTuple(palette.kbPillBackground, scheme: scheme)
                let rowTitleRatio = WorkspacePilotPalette.contrastRatio(
                    fg: rgbTuple(palette.primaryText, scheme: scheme),
                    bg: pillBg
                )
                XCTAssertGreaterThanOrEqual(
                    rowTitleRatio,
                    scheme == .dark ? 7.0 : 4.5,
                    "Selected sidebar primaryText contrast \(rowTitleRatio) too low in \(scheme)/\(contrast)"
                )

                let subtitleRatio = WorkspacePilotPalette.contrastRatio(
                    fg: rgbTuple(palette.kbPillForeground, scheme: scheme),
                    bg: pillBg
                )
                XCTAssertGreaterThanOrEqual(
                    subtitleRatio,
                    7.0,
                    "Selected sidebar kbPillForeground contrast \(subtitleRatio) too low in \(scheme)/\(contrast)"
                )

                let disabledSendRatio = WorkspacePilotPalette.contrastRatio(
                    fg: rgbTuple(palette.secondaryText, scheme: scheme),
                    bg: rgbTuple(palette.secondarySurface, scheme: scheme)
                )
                let minSendRatio = scheme == .dark ? 7.0 : 4.5
                XCTAssertGreaterThanOrEqual(
                    disabledSendRatio,
                    minSendRatio,
                    "Disabled Send button contrast \(disabledSendRatio) too low in \(scheme)/\(contrast)"
                )
            }
        }
    }

    func testGeminiDesignSystemAndAntiRegressionSourceGuards() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let motionSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/Theme/WorkspacePilotMotion.swift"), encoding: .utf8)
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotCatSketchMark"))
        XCTAssertFalse(motionSource.contains("struct WorkspacePilotGeminiSparkleMark"))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotGeminiAmbientCanvas"))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotGeminiComposerSurface"))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotTwoLineMenuIcon"))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotDashedComposeIcon"))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotGeminiVoiceWaveIcon"))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotPinOutlineIcon"))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotFunnelOutlineIcon"))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotGeminiGlassCircle"))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotDestructiveConfirmSheet"))
        XCTAssertTrue(motionSource.contains("presentationDetents"))

        let shellSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/RootShellView.swift"), encoding: .utf8)
        XCTAssertTrue(shellSource.contains("iPhoneMenuShell"), "iPhone must use pixel-exact full-screen Gemini menu")
        XCTAssertTrue(shellSource.contains("iPadSplitShell"), "iPad must use balanced NavigationSplitView")
        XCTAssertTrue(shellSource.contains("GeminiMenuContent"), "Both iPhone and iPad must share GeminiMenuContent")
        XCTAssertTrue(shellSource.contains("left_side_drawer"))
        XCTAssertTrue(shellSource.contains("drawer_search_toggle"))
        XCTAssertTrue(shellSource.contains("drawer_close_button"))
        XCTAssertTrue(shellSource.contains("drawer_filter_button"))
        XCTAssertTrue(shellSource.contains("WorkspacePilotPinOutlineIcon"))
        XCTAssertTrue(shellSource.contains("WorkspacePilotFunnelOutlineIcon"))
        XCTAssertFalse(shellSource.contains("TabView(selection:"), "Legacy 3-tab bar must be replaced by Gemini shell")
        XCTAssertFalse(shellSource.contains("enum WorkspacePilotTabIcon"), "Legacy WorkspacePilotTabIcon must be removed")
        XCTAssertFalse(shellSource.contains(".confirmationDialog("), "Menu rows must never use overflowing confirmationDialog popovers")
        XCTAssertTrue(shellSource.contains(".tint(.red)"))
        XCTAssertTrue(shellSource.contains(".sheet(item: $deleting)"))
        XCTAssertTrue(shellSource.contains("WorkspacePilotDestructiveConfirmSheet("))
        XCTAssertTrue(shellSource.contains("刪除對話及附件"))
        XCTAssertFalse(shellSource.contains(".alert(\"刪除對話及其附件？\""))

        let settingsSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/SettingsView.swift"), encoding: .utf8)
        XCTAssertFalse(settingsSource.contains(".confirmationDialog("))
        XCTAssertTrue(settingsSource.contains("WorkspacePilotDestructiveConfirmSheet("))
        XCTAssertTrue(settingsSource.contains("settings_close_button"))
        XCTAssertTrue(settingsSource.contains(".tint(.green)"))
        XCTAssertTrue(settingsSource.contains("menuPickerRow("), "Settings menu pickers must use explicit dark-mode-safe labels")
        XCTAssertFalse(settingsSource.contains(".tint(palette.accent)"))

        let schedulesSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/SchedulesView.swift"), encoding: .utf8)
        XCTAssertTrue(schedulesSource.contains(".tint(.green)"))
        XCTAssertFalse(schedulesSource.contains(".tint(palette.accent)"), "Dark-mode toggles must not render white knob on white track")

        let chatSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/ChatView.swift"), encoding: .utf8)
        XCTAssertTrue(chatSource.contains("open_drawer_button"), "iPhone ChatView must expose two-line Gemini menu button")
        XCTAssertTrue(chatSource.contains("header_profile_button"), "ChatView top bar must expose circular avatar settings button")
        XCTAssertTrue(chatSource.contains("model_picker_pill"), "ChatView top bar must expose left-aligned model picker")
        XCTAssertTrue(chatSource.contains("composer_plus_button"), "Composer must expose Gemini '+' button")
        XCTAssertTrue(chatSource.contains("composer_track_switcher"), "ChatView must expose 對話 | 任務 segmented pill")
        XCTAssertTrue(chatSource.contains("GeminiPlusToolsSheet"), "ChatView must present GeminiTools bottom sheet")
        XCTAssertTrue(chatSource.contains("想討論甚麼新點子呢？"), "Home screen must match Reference 1 headline in HK Traditional Chinese")
        XCTAssertTrue(chatSource.contains("問問 Workspace Pilot"), "Composer must match Reference 1 placeholder in HK Traditional Chinese")
        XCTAssertTrue(chatSource.contains("WorkspacePilotCatSketchMark"), "Home hero must use minimalist line-art cat mark")
        XCTAssertFalse(chatSource.contains("WorkspacePilotGeminiSparkleMark"), "Home hero must not use Gemini 4-color star mark")
        XCTAssertTrue(chatSource.contains("composerFocusRequestToken"), "ChatView must auto-focus composer on launch/new chat token")
        XCTAssertTrue(chatSource.contains("RelayModelCatalog.metadata"), "Model picker must use categorized metadata")
        XCTAssertTrue(chatSource.contains("思考程度"), "Model picker must expose 思考程度 submenu")
        XCTAssertTrue(chatSource.contains("WorkspacePilotReasoningEffort"), "Model picker must use WorkspacePilotReasoningEffort levels")
        XCTAssertTrue(shellSource.contains("defaultMinListRowHeight, 52"), "Sidebar must use relaxed 52pt minimum row height")
        let controllerSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/Services/AppController.swift"), encoding: .utf8)
        XCTAssertTrue(controllerSource.contains("model: GeneratedRelayConfig.defaultChatModel"), "web_search must always route through OpenAI Responses default model")
        XCTAssertTrue(chatSource.contains(".ignoresSafeArea(isCompactDrawerOpen ? .keyboard : [], edges: .bottom)"), "Menu search keyboard must not lift composerBar")
        XCTAssertFalse(chatSource.contains("@preconcurrency import Speech"), "ChatView must not use @preconcurrency Speech on @MainActor (Swift 6 SIGABRT)")
        XCTAssertTrue(chatSource.contains("VoiceDictationService()"), "ChatView must use isolated VoiceDictationService")

        let composerRange = try XCTUnwrap(chatSource.range(of: "private var composerBar"))
        let composerSlice = String(chatSource[composerRange.lowerBound...])
        let draftEnd = try XCTUnwrap(composerSlice.range(of: "@ViewBuilder private var draftHeader")).lowerBound
        XCTAssertFalse(composerSlice[..<draftEnd].contains(".workspacePilotGlassCapsule("), "Controls inside composerBar must not nest glass-on-glass")
        XCTAssertFalse(composerSlice[..<draftEnd].contains(".workspacePilotGlassButtonStyle("), "Controls inside composerBar must not nest glass-on-glass")

        let markdownSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/MarkdownMessageView.swift"), encoding: .utf8)
        XCTAssertTrue(markdownSource.contains("UnevenRoundedRectangle"), "User bubble must use asymmetric Gemini corner radii")
        XCTAssertTrue(markdownSource.contains("WorkspacePilotCatSketchMark"), "Assistant replies must display minimalist line-art cat mark")
        XCTAssertFalse(markdownSource.contains("WorkspacePilotGeminiSparkleMark"), "Assistant replies must not display Gemini 4-color star mark")

        let voiceSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/SiriVoiceOverlay.swift"), encoding: .utf8)
        let metalSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/SiriGlass.metal"), encoding: .utf8)
        XCTAssertTrue(voiceSource.contains("struct DynamicIslandSiriVoiceOverlay"))
        XCTAssertTrue(voiceSource.contains("class WorkspacePilotSiriDropEngine"))
        XCTAssertTrue(voiceSource.contains("siriGlassDrop"))
        XCTAssertTrue(metalSource.contains("[[ stitchable ]] half4 siriGlassDrop"))
        XCTAssertTrue(voiceSource.contains("struct GeminiVoiceComposerContent"))
        XCTAssertTrue(voiceSource.contains("struct GeminiLiveWaveformBars"))
        XCTAssertTrue(voiceSource.contains("#available(iOS 26.0, *)"))
        XCTAssertTrue(voiceSource.contains("accessibilityReduceMotion"))
        XCTAssertTrue(voiceSource.contains("glassEffect"))
        XCTAssertTrue(chatSource.contains("DynamicIslandSiriVoiceOverlay"))
        XCTAssertTrue(chatSource.contains("GeminiVoiceComposerContent"))
        XCTAssertTrue(voiceSource.contains("voice_cancel_button"))
        XCTAssertTrue(voiceSource.contains("voice_finish_button"))

        let widgetPath = root.deletingLastPathComponent().appendingPathComponent("app/ios/CompanionWidget/LiveActivityWidget.swift")
        let widgetSource = try String(contentsOf: widgetPath, encoding: .utf8)
        XCTAssertTrue(widgetSource.contains("case \"listening\":"))

        let imageShaderSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/ImageGenShader.metal"), encoding: .utf8)
        XCTAssertTrue(imageShaderSource.contains("[[ stitchable ]] half4 imageGenAurora"))
        let imageCardSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/ImageGenerationProgressCardView.swift"), encoding: .utf8)
        XCTAssertTrue(imageCardSource.contains("struct ImageGenerationProgressCardView"))
        XCTAssertTrue(imageCardSource.contains("imageGenAurora"))
        XCTAssertTrue(markdownSource.contains("ImageGenerationProgressCardView"))
        XCTAssertTrue(markdownSource.contains(".symbolEffect("))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotSpringPressButtonStyle"))
        XCTAssertTrue(motionSource.contains("struct WorkspacePilotRowPressButtonStyle"))
    }

    func testRelayModelShortDisplayName() {
        XCTAssertEqual(RelayModelCatalog.shortDisplayName(for: "gpt-6.3-astra"), "6.3 Astra")
        XCTAssertEqual(RelayModelCatalog.shortDisplayName(for: "gpt-6.2-sol"), "6.2 Sol")
        XCTAssertEqual(RelayModelCatalog.shortDisplayName(for: "gpt-5.3-codex-spark"), "5.3 Spark")
        XCTAssertEqual(RelayModelCatalog.shortDisplayName(for: "custom-model"), "Custom Model")
    }

    @MainActor
    func testDrawerClosesOnCreateAndSelectSession() {
        let controller = AppController.shared
        let originalSessions = controller.sessions
        let originalActive = controller.activeSessionID
        let originalDrawer = controller.isDrawerOpen
        let originalWorkspace = controller.workspacePresented
        let originalSkills = controller.skillsPresented
        defer {
            controller.sessions = originalSessions
            controller.activeSessionID = originalActive
            controller.isDrawerOpen = originalDrawer
            controller.workspacePresented = originalWorkspace
            controller.skillsPresented = originalSkills
        }

        controller.isDrawerOpen = true
        controller.workspacePresented = true
        controller.createNewSession()
        XCTAssertFalse(controller.isDrawerOpen)
        XCTAssertFalse(controller.workspacePresented)

        if let createdID = controller.activeSessionID {
            controller.isDrawerOpen = true
            controller.skillsPresented = true
            controller.selectSession(createdID)
            XCTAssertFalse(controller.isDrawerOpen)
            XCTAssertFalse(controller.skillsPresented)
        }
    }

    @MainActor
    func testCreateNewSessionReusesEmptySessionAndRequestsFocus() {
        let controller = AppController.shared
        let originalSessions = controller.sessions
        let originalActive = controller.activeSessionID
        let originalToken = controller.composerFocusRequestToken
        let originalFilter = controller.searchFilter
        defer {
            controller.sessions = originalSessions
            controller.activeSessionID = originalActive
            controller.composerFocusRequestToken = originalToken
            controller.searchFilter = originalFilter
        }

        let empty = ChatSession(title: "新對話")
        let nonEmpty = ChatSession(title: "歷史對話", messages: [ChatMessage(role: .user, content: "你好")])
        controller.sessions = [empty, nonEmpty]
        controller.activeSessionID = empty.id
        controller.searchFilter = ""

        XCTAssertEqual(controller.filteredSessions.map(\.id), [nonEmpty.id], "Empty unpinned sessions must stay hidden in history menu")

        let beforeFocus = controller.composerFocusRequestToken
        controller.createNewSession(focusComposer: true)
        XCTAssertEqual(controller.sessions.count, 2, "Should reuse existing empty session instead of duplicating")
        XCTAssertEqual(controller.activeSessionID, empty.id)
        XCTAssertEqual(controller.composerFocusRequestToken, beforeFocus &+ 1)

        controller.createNewSession(focusComposer: false)
        XCTAssertEqual(controller.composerFocusRequestToken, beforeFocus &+ 1, "Non-interactive createNewSession must not request focus")
    }

    func testMarkdownProseBlockParserHandlesHeadingsListsQuotesAndDividers() {
        let sample = """
        ## 核心結論
        - 第一點
        1. 步驟一
        > 條款備註
        ---
        一般段落文字
        """
        let blocks = MarkdownMessageView.parseProseBlocks(sample)
        XCTAssertEqual(blocks, [
            .heading(level: 2, text: "核心結論"),
            .bullet(marker: "•", text: "第一點"),
            .bullet(marker: "1.", text: "步驟一"),
            .quote("條款備註"),
            .divider,
            .paragraph("一般段落文字"),
        ])
    }

    func testMarkdownProseBlockParserHandlesGFMPipeTables() {
        let sample = """
        ## 等候期比較

        | 項目 | 等候期 | 備註 |
        | --- | :---: | ---: |
        | 首次確診 | 90 日 | 適用多數危疾 |
        | 原位癌 | 90 日 | — |

        以上僅作參考。
        """
        let blocks = MarkdownMessageView.parseProseBlocks(sample)
        XCTAssertEqual(blocks, [
            .heading(level: 2, text: "等候期比較"),
            .table(
                headers: ["項目", "等候期", "備註"],
                rows: [
                    ["首次確診", "90 日", "適用多數危疾"],
                    ["原位癌", "90 日", "—"],
                ]
            ),
            .paragraph("以上僅作參考。"),
        ])
    }

    private func rgbTuple(_ color: Color, scheme: ColorScheme) -> (Double, Double, Double) {
        let style: UIUserInterfaceStyle = scheme == .dark ? .dark : .light
        let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return (Double(r), Double(g), Double(b))
        }
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = resolved.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
              let comps = converted.components, comps.count >= 3 else {
            return (0, 0, 0)
        }
        return (Double(comps[0]), Double(comps[1]), Double(comps[2]))
    }

    @MainActor
    func testTemporaryBranchLifecycleDoesNotMutateMainSession() {
        let controller = AppController.shared
        let initialCount = controller.sessions.count
        let initialActiveID = controller.activeSessionID
        let initialMsgCount = controller.activeSession?.messages.count ?? 0

        controller.openTemporaryBranch()
        XCTAssertNotNil(controller.temporaryBranch)
        XCTAssertEqual(controller.sessions.count, initialCount)
        XCTAssertEqual(controller.activeSessionID, initialActiveID)
        XCTAssertEqual(controller.activeSession?.messages.count ?? 0, initialMsgCount)

        controller.clearTemporaryBranchMessages()
        XCTAssertEqual(controller.temporaryBranch?.messages.count, 0)

        controller.closeTemporaryBranch()
        XCTAssertNil(controller.temporaryBranch)
        XCTAssertEqual(controller.sessions.count, initialCount)
        XCTAssertEqual(controller.activeSession?.messages.count ?? 0, initialMsgCount)
    }

    func testLiquidGlassTrackSwitcherIPadCollapseAndFullCorpusGuards() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let chatSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/ChatView.swift"), encoding: .utf8)
        XCTAssertTrue(chatSource.contains(".pickerStyle(.segmented)"), "Mode switcher must use native iOS 27 SDK segmented Picker")
        XCTAssertFalse(chatSource.contains("struct WorkspacePilotLiquidGlassTrackSwitcher"), "Custom-imitated switcher must be removed")
        XCTAssertTrue(chatSource.contains("struct TemporaryBranchChatSheet"))
        XCTAssertTrue(chatSource.contains("temp_branch_chat_button"))

        let shellSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/RootShellView.swift"), encoding: .utf8)
        XCTAssertTrue(shellSource.contains("controller.toggleSidebar(isRegularWidth: true)"))
        XCTAssertTrue(shellSource.contains("controller.isIPadSidebarVisible = false"))
        XCTAssertTrue(shellSource.contains("sidebar.left"))


        let controllerSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/Services/AppController.swift"), encoding: .utf8)
        XCTAssertTrue(controllerSource.contains("openTemporaryBranch()"))
        XCTAssertTrue(controllerSource.contains("web_search_options"))
    }

    func testFilteredToolsSchemaSplitsChatAndTaskTracks() {
        func names(_ schema: [[String: Any]]) -> Set<String> {
            Set(schema.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
        }

        let gptChat = names(OpenAIRelayClient.filteredToolsSchema(track: .chat, isDeepSeek: false))
        XCTAssertTrue(gptChat.contains("generate_image"))
        XCTAssertTrue(gptChat.contains("office_create_pptx"))
        XCTAssertTrue(gptChat.contains("office_create_docx"))
        XCTAssertTrue(gptChat.contains("office_create_xlsx"))
        XCTAssertFalse(gptChat.contains("web_search"))
        XCTAssertFalse(gptChat.contains("browser_open"))

        let deepSeekChat = names(OpenAIRelayClient.filteredToolsSchema(track: .chat, isDeepSeek: true))
        XCTAssertTrue(deepSeekChat.contains("web_search"))
        XCTAssertTrue(deepSeekChat.contains("generate_image"))

        let task = names(OpenAIRelayClient.filteredToolsSchema(track: .task, isDeepSeek: false))
        XCTAssertGreaterThanOrEqual(task.count, 20)
        XCTAssertTrue(task.contains("web_search"))
        XCTAssertTrue(task.contains("browser_open"))
        XCTAssertTrue(task.contains("office_create_pptx"))
    }

    @MainActor
    func testComposerUITextViewSupportsCommandReturnWithoutPlainReturnSubmit() {
        let tv = WorkspacePilotComposerUITextView(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        var submitted = 0
        tv.onCommandSubmit = { submitted += 1 }

        let cmds = tv.keyCommands ?? []
        let cmdReturn = cmds.first { $0.input == "\r" && $0.modifierFlags == .command }
        XCTAssertNotNil(cmdReturn, "External keyboard must expose Cmd+Return send shortcut")

        tv.text = "第一行\n第二行"
        tv.handleCommandReturn()
        XCTAssertEqual(submitted, 1)
        XCTAssertEqual(tv.returnKeyType, .default, "Plain Return must insert newline, not submit")
    }

    func testGeneratedOfficeFileBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {"id":"00000000-0000-0000-0000-000000000001","role":"assistant","content":"hi","createdAt":0,"citations":[],"mediaItems":[],"toolEvents":[]}
        """
        let decodedLegacy = try JSONDecoder().decode(ChatMessage.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decodedLegacy.generatedFiles)

        let msg = ChatMessage(
            role: .assistant,
            content: "完成",
            generatedFiles: [
                GeneratedOfficeFile(
                    fileName: "deck.pptx",
                    relativePath: "outputs/deck.pptx",
                    filePath: "/tmp/deck.pptx",
                    kind: "pptx",
                    summary: "5 頁簡報 · 3 張配圖",
                    bytes: 4096
                )
            ]
        )
        let roundTrip = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(msg))
        XCTAssertEqual(roundTrip.generatedFiles?.first?.fileName, "deck.pptx")
        XCTAssertEqual(roundTrip.generatedFiles?.first?.kind, "pptx")
    }

    func testV358IPadStabilityAndOfficeCardGuards() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let chatSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/ChatView.swift"), encoding: .utf8)
        XCTAssertTrue(chatSource.contains("WorkspacePilotComposerTextView("))
        XCTAssertFalse(chatSource.contains(".defaultScrollAnchor(.bottom, for: .sizeChanges)"))
        XCTAssertTrue(chatSource.contains("onScrollGeometryChange"))

        let mdSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/MarkdownMessageView.swift"), encoding: .utf8)
        XCTAssertTrue(mdSource.contains("struct GeneratedOfficeFileCardView"))

        let ctrlSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/Services/AppController.swift"), encoding: .utf8)
        XCTAssertTrue(ctrlSource.contains("activeTurns: [UUID: ActiveTurnState]"))
        XCTAssertTrue(ctrlSource.contains("func isStreaming(sessionID: UUID?) -> Bool"))

        let shellSource = try String(contentsOf: root.appendingPathComponent("WorkspacePilot/UI/RootShellView.swift"), encoding: .utf8)
        XCTAssertTrue(shellSource.contains("controller.isStreaming(sessionID: session.id)"))
    }

    func testEffectiveReasoningEffortAndApplyNoneOption() {
        XCTAssertEqual(
            OpenAIRelayClient.effectiveReasoningEffort(userEffort: "", model: "gpt-6.3-astra", track: .chat, isDeepSeek: false),
            "low"
        )
        XCTAssertEqual(
            OpenAIRelayClient.effectiveReasoningEffort(userEffort: "", model: "gpt-6.2-sol", track: .chat, isDeepSeek: false),
            "none"
        )
        XCTAssertEqual(
            OpenAIRelayClient.effectiveReasoningEffort(userEffort: "", model: "deepseek-flash", track: .chat, isDeepSeek: true),
            "off"
        )
        XCTAssertEqual(
            OpenAIRelayClient.effectiveReasoningEffort(userEffort: "", model: "gpt-6.3-astra", track: .task, isDeepSeek: false),
            ""
        )
        XCTAssertEqual(
            OpenAIRelayClient.effectiveReasoningEffort(userEffort: "high", model: "gpt-6.2-sol", track: .chat, isDeepSeek: false),
            "high"
        )

        var payload: [String: Any] = [:]
        OpenAIRelayClient.applyReasoningOptions(to: &payload, effort: "none", isDeepSeek: false)
        XCTAssertEqual(payload["reasoning_effort"] as? String, "none")

        var dsPayload: [String: Any] = [:]
        OpenAIRelayClient.applyReasoningOptions(to: &dsPayload, effort: "off", isDeepSeek: true)
        XCTAssertEqual((dsPayload["thinking"] as? [String: String])?["type"], "disabled")
    }
}
