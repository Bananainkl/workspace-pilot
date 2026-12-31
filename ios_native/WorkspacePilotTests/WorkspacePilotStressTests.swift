import SwiftUI
import UIKit
import XCTest
@testable import WorkspacePilot

@MainActor
final class WorkspacePilotStressTests: XCTestCase {

    // MARK: - Helpers

    private func pumpRunLoop(seconds: TimeInterval = 0.08) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private func makeHostWindow(size: CGSize = CGSize(width: 1024, height: 1366)) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        return window
    }

    private func findScrollViews(in root: UIView) -> [UIScrollView] {
        var result: [UIScrollView] = []
        if let sv = root as? UIScrollView, !(sv is UITextView) {
            result.append(sv)
        }
        for sub in root.subviews {
            result.append(contentsOf: findScrollViews(in: sub))
        }
        return result
    }

    private func firstLineRect(in textView: UITextView) -> CGRect {
        let start = textView.beginningOfDocument
        guard let end = textView.position(from: start, offset: 1) ?? textView.position(from: start, offset: 0),
              let range = textView.textRange(from: start, to: end) else {
            return .null
        }
        return textView.firstRect(for: range)
    }

    // MARK: - Test 1: Multi-line Return never clips Line 1 or drifts contentOffset

    func testComposerMultiLineReturnNeverClipsLine1OrDriftsContentOffset() {
        let window = makeHostWindow()
        let tv = WorkspacePilotComposerUITextView(frame: CGRect(x: 0, y: 0, width: 640, height: 36))
        var latestHeight: CGFloat = 36
        tv.onHeightChange = { h in
            latestHeight = h
            tv.frame.size.height = h
        }
        let container = UIViewController()
        container.view.addSubview(tv)
        window.rootViewController = container
        window.makeKeyAndVisible()

        tv.frame = CGRect(x: 40, y: 100, width: 640, height: 36)
        tv.layoutIfNeeded()

        var previousHeight: CGFloat = 36
        var sawScrolling = false

        // Lines 1..8: press Return after each line and verify invariants at every step
        for lineIndex in 1...8 {
            if lineIndex > 1 {
                tv.insertText("\n")
            }
            tv.insertText("第 \(lineIndex) 行測試訊息，確認回車後首行不會消失")
            let h = tv.recalculateHeight(forWidth: 640, forceNotify: true)
            tv.frame.size.height = h
            tv.setNeedsLayout()
            tv.layoutIfNeeded()
            pumpRunLoop(seconds: 0.02)

            XCTAssertEqual(latestHeight, h, accuracy: 0.5, "Height callback must match calculated height on line \(lineIndex)")
            XCTAssertGreaterThanOrEqual(h, previousHeight, "Height must grow monotonically on line \(lineIndex)")
            XCTAssertLessThanOrEqual(h, 132.5, "Height must clamp at maxComposerHeight on line \(lineIndex)")
            previousHeight = h

            if !tv.isScrollEnabled {
                XCTAssertEqual(tv.contentOffset.x, 0, accuracy: 0.5, "No horizontal offset drift on line \(lineIndex)")
                XCTAssertEqual(tv.contentOffset.y, 0, accuracy: 0.5, "No vertical offset drift while non-scrollable on line \(lineIndex)")
                let rect = firstLineRect(in: tv)
                if !rect.isNull && !rect.isEmpty {
                    XCTAssertGreaterThanOrEqual(rect.minY, -1.0, "Line 1 must NOT clip above top edge on line \(lineIndex) (rect=\(rect))")
                    XCTAssertLessThanOrEqual(rect.maxY, tv.bounds.height + 2.0, "Line 1 must remain inside bounds on line \(lineIndex) (rect=\(rect), bounds=\(tv.bounds))")
                }
            } else {
                sawScrolling = true
                if let endPos = tv.position(from: tv.endOfDocument, offset: 0) {
                    let caret = tv.caretRect(for: endPos)
                    let visible = CGRect(origin: tv.contentOffset, size: tv.bounds.size)
                    XCTAssertTrue(
                        visible.insetBy(dx: -4, dy: -8).intersects(caret),
                        "Caret must remain visible when scrolling is enabled on line \(lineIndex) (caret=\(caret), visible=\(visible))"
                    )
                }
            }
        }
        XCTAssertTrue(sawScrolling, "8 lines must engage internal scrolling at 132pt cap")
        XCTAssertEqual(tv.intrinsicContentSize.width, UIView.noIntrinsicMetric, "Width must stay unconstrained for rotation/split-view")

        // Reset after send
        tv.text = ""
        tv.refreshPlaceholderVisibility()
        let resetH = tv.recalculateHeight(forWidth: 640, forceNotify: true)
        tv.frame.size.height = resetH
        tv.layoutIfNeeded()
        XCTAssertEqual(resetH, 36, accuracy: 0.5, "Clearing composer must immediately reset height to 36pt")
        XCTAssertFalse(tv.isScrollEnabled, "Clearing composer must disable internal scrolling")
        XCTAssertEqual(tv.contentOffset.y, 0, accuracy: 0.5, "Clearing composer must reset contentOffset.y to 0")

        window.isHidden = true
    }

    // MARK: - Test 2: CJK IME markedTextRange safety and clean commit

    func testComposerCJKMarkedTextDoesNotThrashParentStateAndCommitsCleanlyOnSend() {
        var text = ""
        var focused = false
        var height: CGFloat = 36
        var parentSetCount = 0

        let view = WorkspacePilotComposerTextView(
            text: Binding(get: { text }, set: { text = $0; parentSetCount += 1 }),
            placeholder: "問問 Workspace Pilot",
            palette: WorkspacePilotPalette.resolve(colorScheme: .dark, contrast: .standard),
            isFocused: Binding(get: { focused }, set: { focused = $0 }),
            measuredHeight: Binding(get: { height }, set: { height = $0 }),
            onCommandSubmit: {}
        )
        let host = UIHostingController(rootView: view.frame(width: 480, height: 36))
        let window = makeHostWindow(size: CGSize(width: 600, height: 400))
        window.rootViewController = host
        window.makeKeyAndVisible()
        pumpRunLoop(seconds: 0.05)

        func findComposer(in v: UIView) -> WorkspacePilotComposerUITextView? {
            if let c = v as? WorkspacePilotComposerUITextView { return c }
            for sub in v.subviews { if let f = findComposer(in: sub) { return f } }
            return nil
        }
        guard let tv = findComposer(in: host.view) else {
            XCTFail("Expected WorkspacePilotComposerUITextView to be mounted")
            return
        }

        // Simulate 12 intermediate Pinyin syllables during active IME composition
        let syllables = ["n", "ni", "ni ", "ni h", "ni ha", "ni hao", "ni hao ", "ni hao s", "ni hao sh", "ni hao shi", "ni hao shi j", "ni hao shi jie"]
        for s in syllables {
            tv.setMarkedText(s, selectedRange: NSRange(location: s.utf16.count, length: 0))
            tv.delegate?.textViewDidChange?(tv)
        }
        XCTAssertLessThanOrEqual(parentSetCount, 2, "Active CJK IME composition must NOT thrash parent @Observable on every keystroke (got \(parentSetCount))")

        // Commit marked text on send
        tv.setMarkedText("你好世界", selectedRange: NSRange(location: 4, length: 0))
        let committed = tv.commitMarkedTextIfNeeded()
        XCTAssertEqual(committed, "你好世界")
        XCTAssertNil(tv.markedTextRange)

        // Reset via parent binding clear
        text = ""
        host.rootView = WorkspacePilotComposerTextView(
            text: Binding(get: { text }, set: { text = $0 }),
            placeholder: "問問 Workspace Pilot",
            palette: WorkspacePilotPalette.resolve(colorScheme: .dark, contrast: .standard),
            isFocused: Binding(get: { focused }, set: { focused = $0 }),
            measuredHeight: Binding(get: { height }, set: { height = $0 }),
            onCommandSubmit: {}
        ).frame(width: 480, height: 36)
        pumpRunLoop(seconds: 0.05)
        XCTAssertEqual(tv.text, "")
        XCTAssertEqual(tv.contentOffset.y, 0, accuracy: 0.5)

        window.isHidden = true
    }

    // MARK: - Test 3: Multi-turn send + 50 rapid session switches never yield blank scroll or stuck alpha=0

    func testMultiTurnSendAnd50RapidSessionSwitchesNeverProduceBlankScrollOrInvisibleBubbles() {
        let controller = AppController.shared
        let originalSessions = controller.sessions
        let originalActive = controller.activeSessionID
        let originalDrawer = controller.isDrawerOpen
        defer {
            controller.sessions = originalSessions
            controller.activeSessionID = originalActive
            controller.isDrawerOpen = originalDrawer
        }

        func makeMessages(turns: Int, prefix: String) -> [ChatMessage] {
            var msgs: [ChatMessage] = []
            for t in 1...turns {
                msgs.append(ChatMessage(role: .user, content: "\(prefix) 第 \(t) 輪問題：請詳細比較保障範圍與現金價值變化。"))
                msgs.append(ChatMessage(role: .assistant, content: "\(prefix) 第 \(t) 輪回覆：\n\n1. 核心保障涵蓋主要危疾與身故。\n2. 長期現金價值隨年份遞增。\n3. 建議按個人現金流規劃繳費年期。"))
            }
            return msgs
        }

        let sA = ChatSession(title: "Session A (1 turn)", messages: makeMessages(turns: 1, prefix: "A"))
        var sB = ChatSession(title: "Session B (2 turns)", messages: makeMessages(turns: 1, prefix: "B"))
        let sC = ChatSession(title: "Session C (15 turns)", messages: makeMessages(turns: 15, prefix: "C"))
        let sD = ChatSession(title: "Session D (45 turns)", messages: makeMessages(turns: 45, prefix: "D"))
        let sE = ChatSession(title: "Session E (empty)", messages: [])

        controller.sessions = [sA, sB, sC, sD, sE]
        controller.activeSessionID = sB.id
        controller.isDrawerOpen = false

        let window = makeHostWindow(size: CGSize(width: 1024, height: 1366))
        let host = UIHostingController(rootView: ChatView(controller: controller, onToggleDrawer: nil, showTrailingNewChat: true))
        window.rootViewController = host
        window.makeKeyAndVisible()
        pumpRunLoop(seconds: 0.12)

        // Reproduce Randy's exact Turn 1 -> Turn 2 transition inside Session B
        sB.messages.append(ChatMessage(role: .user, content: "B 第 2 輪問題：追加一個關於紅利實現率的問題"))
        sB.messages.append(ChatMessage(role: .assistant, content: "B 第 2 輪回覆：分紅實現率按過往歷史派發表現計算。"))
        if let idx = controller.sessions.firstIndex(where: { $0.id == sB.id }) {
            controller.sessions[idx] = sB
        }
        pumpRunLoop(seconds: 0.15)

        // Turn 3
        sB.messages.append(ChatMessage(role: .user, content: "B 第 3 輪問題：總結上述兩點"))
        sB.messages.append(ChatMessage(role: .assistant, content: "B 第 3 輪回覆：已整理完成。"))
        if let idx = controller.sessions.firstIndex(where: { $0.id == sB.id }) {
            controller.sessions[idx] = sB
        }
        pumpRunLoop(seconds: 0.12)

        // 50 rapid switches across 1-turn, 3-turn, 15-turn, 45-turn, and empty sessions
        let sequence = [sA, sB, sC, sD, sE, sB, sA, sD, sC, sB]
        for step in 0..<50 {
            let target = sequence[step % sequence.count]
            controller.selectSession(target.id)
            pumpRunLoop(seconds: 0.025)
            host.view.layoutIfNeeded()

            if !target.messages.isEmpty {
                let scrollViews = findScrollViews(in: host.view).filter { $0.bounds.height > 200 }
                XCTAssertFalse(scrollViews.isEmpty, "Non-empty session \(target.title) must have a visible UIScrollView at step \(step)")
                for sv in scrollViews {
                    let topInset = sv.adjustedContentInset.top
                    let bottomInset = sv.adjustedContentInset.bottom
                    let minOffset = -topInset
                    let maxOffset = max(minOffset, sv.contentSize.height + bottomInset - sv.bounds.height)
                    let visibleHeight = max(0, sv.bounds.height - topInset - bottomInset)
                    XCTAssertGreaterThanOrEqual(
                        sv.contentOffset.y, minOffset - 40,
                        "Scroll offset must not jump wildly negative on \(target.title) step \(step) (offset=\(sv.contentOffset.y), min=\(minOffset))"
                    )
                    XCTAssertLessThanOrEqual(
                        sv.contentOffset.y, maxOffset + 40,
                        "Scroll offset must stay within content bounds on \(target.title) step \(step) (offset=\(sv.contentOffset.y), max=\(maxOffset), bottomInset=\(bottomInset))"
                    )
                    if sv.contentSize.height > 0 && sv.contentSize.height < visibleHeight - 40 {
                        XCTAssertLessThanOrEqual(
                            sv.contentOffset.y, minOffset + 4.0,
                            "Short session \(target.title) must NOT scroll messages above top edge (offset=\(sv.contentOffset.y), min=\(minOffset), content=\(sv.contentSize.height), visible=\(visibleHeight))"
                        )
                    }
                }
            }

            // Ensure no primary message container is left stuck at alpha == 0
            XCTAssertEqual(host.view.alpha, 1.0, accuracy: 0.01)
        }

        window.isHidden = true
    }

    // MARK: - Test 4: 10 concurrent sessions with interleaved switch, stop, and delete

    func testTenConcurrentSessionsWithInterleavedSwitchStopAndDelete() {
        let controller = AppController.shared
        let originalSessions = controller.sessions
        let originalActive = controller.activeSessionID
        defer {
            controller.sessions = originalSessions
            controller.activeSessionID = originalActive
        }

        var created: [ChatSession] = []
        for i in 0..<10 {
            let sid = UUID()
            let u = ChatMessage(role: .user, content: "Concurrent user \(i)")
            let a = ChatMessage(role: .assistant, content: "Start[\(i)]: ")
            created.append(ChatSession(id: sid, title: "Thread \(i)", messages: [u, a]))
        }
        controller.sessions = created
        controller.activeSessionID = created[0].id

        for tick in 0..<50 {
            for i in 0..<controller.sessions.count {
                let s = controller.sessions[i]
                guard let mIdx = s.messages.indices.last else { continue }
                controller.sessions[i].messages[mIdx].content += "d\(tick)."
            }
            if tick % 5 == 0 {
                let target = controller.sessions[tick % controller.sessions.count]
                controller.selectSession(target.id)
            }
            if tick == 15, let victim = controller.sessions.last {
                controller.deleteSession(victim.id)
            }
            if tick == 30, let victim = controller.sessions.last {
                controller.stopStreaming(sessionID: victim.id)
                controller.deleteSession(victim.id)
            }
            if tick == 35 {
                controller.createNewSession(focusComposer: false)
            }
        }

        // Verify zero cross-session contamination among surviving original threads
        for i in 0..<8 {
            if let found = controller.sessions.first(where: { $0.title == "Thread \(i)" }) {
                let reply = found.messages.last?.content ?? ""
                XCTAssertTrue(reply.hasPrefix("Start[\(i)]: "), "Thread \(i) reply corrupted: \(reply.prefix(40))")
                for other in 0..<8 where other != i {
                    XCTAssertFalse(reply.contains("Start[\(other)]:"), "Cross-session leak from \(other) into \(i)")
                }
            }
        }
    }

    // MARK: - Test 5: Adversarial streaming markdown (unclosed fences + 6-col 40-row table + CJK/emoji)

    func testAdversarialStreamingMarkdownUnclosedCodeFencesAndWideTables() {
        var rows = ["| 指標 | 项目阶段 1 | 项目阶段 5 | 项目阶段 10 | 项目阶段 20 | 備註 |", "| :--- | ---: | ---: | ---: | ---: | :--- |"]
        for r in 1...40 {
            rows.append("| 項目 \(r) 🚀 | \(r * 100) | \(r * 520) | \(r * 1140) | \(r * 2560) | 港幣 HK$ 測試 `\(r)` |")
        }
        let doc = """
        # 極限壓力測試標題

        > 引用區塊：包含繁體中文、English 與表情符號 📊✨

        \(rows.joined(separator: "\n"))

        ```swift
        struct Demo {
            let value = "未閉合程式碼圍欄測試"
            func compute(_ x: Int) -> Int { x * 42 }
        """

        let scalars = Array(doc.unicodeScalars)
        let step = max(1, scalars.count / 120)
        var idx = step
        while idx <= scalars.count {
            let slice = String(String.UnicodeScalarView(scalars.prefix(idx)))
            let segments = MarkdownMessageView.splitBlocks(slice)
            XCTAssertFalse(segments.isEmpty, "splitBlocks must never return empty for non-empty prefix at \(idx)")
            for seg in segments {
                if case let .prose(p) = seg {
                    _ = MarkdownMessageView.parseProseBlocks(p)
                }
            }
            idx += step
        }

        // Verify final full table parses cleanly with 6 columns and 40 rows
        let finalBlocks = MarkdownMessageView.parseProseBlocks(MarkdownMessageView.splitBlocks(doc).compactMap {
            if case let .prose(p) = $0 { return p }
            return nil
        }.joined(separator: "\n"))
        let tableFound = finalBlocks.contains { block in
            if case let .table(headers, body) = block {
                return headers.count == 6 && body.count == 40
            }
            return false
        }
        XCTAssertTrue(tableFound, "6-column 40-row GFM table must parse cleanly")
    }

    // MARK: - Test 6: Coalesced persistence storm + sanitizeRestoredSessions Office-only preservation

    func testCoalescedPersistenceStormAndSanitizeOfficeOnlyReplies() async {
        let controller = AppController.shared
        let originalSessions = controller.sessions
        let originalActive = controller.activeSessionID
        defer {
            controller.sessions = originalSessions
            controller.activeSessionID = originalActive
        }

        await ConversationStore.shared.resetGeneration()

        let markerID = UUID()
        let officeFile = GeneratedOfficeFile(
            fileName: "stress_deck.pptx",
            relativePath: "outputs/stress_deck.pptx",
            filePath: "/tmp/stress_deck.pptx",
            kind: "pptx",
            summary: "8 頁簡報 · 3 張配圖",
            bytes: 123_456
        )
        let officeReply = ChatMessage(
            role: .assistant,
            content: "",
            generatedFiles: [officeFile]
        )
        var s = ChatSession(id: markerID, title: "Persistence Storm", messages: [ChatMessage(role: .user, content: "Make PPT"), officeReply])
        controller.sessions = [s]
        controller.activeSessionID = s.id

        // Fire 150 rapid persistSoon() calls (simulating multi-thread SSE storm)
        for i in 0..<150 {
            s.title = "Persistence Storm \(i)"
            controller.sessions = [s]
            controller.persistSoon()
        }
        await controller.flushPendingPersistence()

        let reloaded = await ConversationStore.shared.loadSessions()
        let found = reloaded.first(where: { $0.id == markerID })
        XCTAssertEqual(found?.title, "Persistence Storm 149", "Final coalesced snapshot must persist accurately")

        // Verify sanitizeRestoredSessions does NOT falsely mark Office-only replies as interrupted
        let sanitized = AppController.sanitizeRestoredSessions(reloaded)
        let sanitizedMsg = sanitized.first(where: { $0.id == markerID })?.messages.last
        XCTAssertNil(sanitizedMsg?.errorText, "Office-file-only assistant reply must NOT be flagged with an error on relaunch")
        XCTAssertEqual(sanitizedMsg?.generatedFiles?.count, 1)

        // Restore original disk state
        controller.sessions = originalSessions
        controller.activeSessionID = originalActive
        await controller.flushPendingPersistence()
    }

    // MARK: - Test 7: Office builder & extractor adversarial inputs (control chars, malformed JPEG, sheet names, formulas)

    func testOfficeBuilderAndExtractorAdversarialStress() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-pilot-office-stress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Malformed JPEG header with segLen = 1 (previously caused infinite loop!)
        let malformedJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xD9])
        let imgURL = tmpDir.appendingPathComponent("bad.jpg")
        try malformedJPEG.write(to: imgURL)

        let pptxURL = tmpDir.appendingPathComponent("stress.pptx")
        let pptSpec: [String: Any] = [
            "deckTitle": "測試\u{000C}簡報 & <XML>",
            "theme": "illustrated_atlas",
            "accent": "blue",
            "allowTextOnly": true,
            "slides": [
                ["layout": "cover", "title": "封面\u{000C}標題", "subtitle": "副標題"],
                [
                    "layout": "two_column",
                    "title": "雙欄回退鍵名測試",
                    "leftTitle": "左欄",
                    "leftBullets": ["第一項\u{000C}內容", "第二項"],
                    "rightTitle": "右欄",
                    "rightBullets": ["右一", "右二"],
                ],
                [
                    "layout": "content",
                    "title": "畸形圖片尺寸保護",
                    "bullets": ["不應該卡死"],
                    "imagePath": "bad.jpg",
                ],
            ],
        ]
        let pptBuilt = try OfficeDocumentBuilder.buildPPTX(spec: pptSpec, outputURL: pptxURL) { _ in
            (malformedJPEG, "jpg")
        }
        XCTAssertEqual(pptBuilt.slideCount, 3)
        let pptText = try OfficeDocumentExtractor.extractText(from: try Data(contentsOf: pptxURL), fileName: "stress.pptx")
        XCTAssertTrue(pptText.contains("第一項"), "two_column leftBullets alias must render into PPTX")
        XCTAssertTrue(pptText.contains("右二"), "two_column rightBullets alias must render into PPTX")
        XCTAssertFalse(pptText.contains("\u{000C}"), "Illegal XML control char \\f must be stripped")

        let xlsxURL = tmpDir.appendingPathComponent("stress.xlsx")
        let xlsxSpec: [String: Any] = [
            "sheets": [
                [
                    "name": "2026/2027:Q1*Report?[Final]VeryLongNameExceeding31Chars",
                    "rows": [
                        ["項目", "金額", "備註"],
                        ["第一項", 100.5, NSNull()],
                        ["異常值", Double.nan, "正常\u{000C}文字"],
                        ["合計", "=SUM(B2:B3)", "formula"],
                    ],
                ],
                [
                    "name": "2026/2027:Q1*Report?[Final]VeryLongNameExceeding31Chars".lowercased(),
                    "rows": [["名稱", "數值"], ["重名測試", 42]],
                ],
            ],
        ]
        let xlsBuilt = try OfficeDocumentBuilder.buildXLSX(spec: xlsxSpec, outputURL: xlsxURL)
        XCTAssertEqual(xlsBuilt.sheetCount, 2)
        let xlsText = try OfficeDocumentExtractor.extractText(from: try Data(contentsOf: xlsxURL), fileName: "stress.xlsx")
        XCTAssertFalse(xlsText.contains("<null>"), "NSNull must never serialize as '<null>'")
        XCTAssertFalse(xlsText.contains("nan"), "Non-finite Double.nan must never serialize into <v>nan</v>")
        XCTAssertTrue(xlsText.contains("=SUM(B2:B3)"), "WorksheetParser must round-trip <f> formula cells")
        XCTAssertTrue(xlsText.contains("重名測試"), "Deduplicated colliding sheet names must remain readable")

        let docxURL = tmpDir.appendingPathComponent("stress.docx")
        let docxSpec: [String: Any] = [
            "title": "報告\u{000C}標題",
            "blocks": [
                ["type": "heading", "text": "第一章"],
                ["type": "paragraph", "text": "包含控制字元\u{000B}與\u{000C}的正文。"],
                ["type": "table", "headers": ["欄A", "欄B"], "rows": [["1", "2"]]],
            ],
        ]
        let docBuilt = try OfficeDocumentBuilder.buildDOCX(spec: docxSpec, outputURL: docxURL) { _ in
            (malformedJPEG, "jpg")
        }
        XCTAssertGreaterThan(docBuilt.bytes, 0)
        let docText = try OfficeDocumentExtractor.extractText(from: try Data(contentsOf: docxURL), fileName: "stress.docx")
        XCTAssertTrue(docText.contains("第一章"))
        XCTAssertTrue(docText.contains("欄A"))
    }

    // MARK: - Test 8: Browser SSRF hardening (IPv4 private, Tailscale CGNAT, IPv6, trailing dot, local)

    func testBrowserSSRFHardeningBlocksAllPrivateAndReservedHosts() {
        let blocked = [
            "http://127.0.0.1/",
            "http://127.0.0.2:8080/secret",
            "http://127.1/",
            "http://0x7f000001/",
            "http://0.0.0.0/",
            "http://10.0.0.1/",
            "http://100.64.0.5:8793/status",
            "http://100.127.255.254/",
            "http://172.16.0.1/",
            "http://172.31.255.254/",
            "http://192.168.1.1/",
            "http://169.254.169.254/latest/meta-data/",
            "http://localhost/",
            "http://localhost./",
            "http://workstation.local/",
            "http://api.internal/",
            "http://[::1]/",
            "http://[fe80::1]/",
            "http://[fc00::1]/",
            "http://[fd12:3456::1]/",
            "http://[::ffff:127.0.0.1]/",
            "file:///etc/passwd",
            "javascript:alert(1)",
        ]
        for raw in blocked {
            XCTAssertNil(InAppBrowserEngine.isAllowedPublicAgentURL(raw), "SSRF guard must block \(raw)")
        }

        let allowed = [
            "https://example.com/",
            "https://developer.apple.com/documentation/",
            "http://172.32.0.1/",
            "https://100.128.0.1/",
        ]
        for raw in allowed {
            XCTAssertNotNil(InAppBrowserEngine.isAllowedPublicAgentURL(raw), "SSRF guard must allow public URL \(raw)")
        }
    }

    // MARK: - Test 9: Bidirectional S2T/T2S conversion correctness (context-sensitive phrases)

    func testS2TBidirectionalPhraseAccuracy() async {
        // Must NOT corrupt common words with context-blind single-char mappings
        XCTAssertEqual(S2TConverter.toTraditional("升级"), "升級")
        XCTAssertEqual(S2TConverter.toTraditional("提升"), "提升")
        XCTAssertEqual(S2TConverter.toTraditional("复杂"), "複雜")
        XCTAssertEqual(S2TConverter.toTraditional("公里"), "公里")
        XCTAssertEqual(S2TConverter.toTraditional("恢复"), "恢復")
        XCTAssertEqual(S2TConverter.toTraditional("里面"), "裏面")
        // Reverse HK Traditional -> Simplified for matching Simplified corpus/DB paths
        XCTAssertEqual(S2TConverter.toSimplified("同行優惠"), "同行优惠")
        XCTAssertEqual(S2TConverter.toSimplified("项目资料与说明"), "项目资料与说明")

    }

    // MARK: - Test 10: Sandbox JS watchdog breaks infinite loop cleanly without deadlocking queue

    func testSandboxJSWatchdogTimeoutBreaksInfiniteLoopWithoutDeadlock() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-pilot-js-watchdog-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        let store = SandboxWorkspaceStore(rootURL: tmpRoot)

        // Distinct CJK project names must NOT collapse onto DefaultWorkspace
        let slugA = SandboxWorkspaceStore.sanitizeSlug("示例2027計劃")
        let slugB = SandboxWorkspaceStore.sanitizeSlug("對照方案")
        XCTAssertNotEqual(slugA, SandboxWorkspaceStore.defaultProjectSlug)
        XCTAssertNotEqual(slugB, SandboxWorkspaceStore.defaultProjectSlug)
        XCTAssertNotEqual(slugA, slugB)

        let started = Date()
        do {
            _ = try await store.evalJavaScript(projectSlug: slugA, code: "while (true) {}", timeoutSeconds: 0.3)
            XCTFail("Infinite loop must time out")
        } catch {
            let elapsed = Date().timeIntervalSince(started)
            XCTAssertLessThan(elapsed, 2.0, "Watchdog must return quickly without serial-queue deadlock (got \(elapsed)s)")
            XCTAssertTrue(error.localizedDescription.contains("逾時"), "Expected timeout message, got: \(error.localizedDescription)")
        }

        let quickResult = try await store.evalJavaScript(projectSlug: slugB, code: "21 * 2", timeoutSeconds: 1.0)
        XCTAssertTrue(quickResult.contains("42"), "Subsequent JS eval must succeed immediately after watchdog timeout (got: \(quickResult))")
    }

    // MARK: - Test 11: UserMemory preserves top Sections 1-2 under overflow & redacts all token formats

    func testUserMemoryPreservesTopHeaderUnderOverflowAndRedactsAllSecrets() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-pilot-mem-stress-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let mem = UserMemoryStore(globalDirURL: tmpDir)

        let secretInput = "tokens: sk-1234567890abcdefghij ghp_1234567890abcdefghijklmnop AIzaSyD1234567890abcdefghijklmnopqrst AKIAIOSFODNN7EXAMPLE Bearer abcdefghijklmnopqrstuvwx"
        _ = try await mem.appendEntry("用戶偏好：所有財務報告附上現金流表。\(secretInput)")

        for i in 1...10 {
            let longDigest = String(repeating: "復盤記錄第 \(i) 批細節內容。", count: 80) + " sk-secretkey\(i)0000000000000"
            _ = try await mem.markRetrospectionCompleted(appendingDigest: longDigest)
        }

        let snap = try await mem.loadSnapshot()
        XCTAssertTrue(snap.content.hasPrefix("# 用戶長期記憶與工作偏好"), "Top header must NEVER be sliced off by overflow trimming")
        XCTAssertTrue(snap.content.contains("## 1. 輸出與語言偏好"), "Section 1 must stay intact")
        XCTAssertTrue(snap.content.contains("所有財務報告附上現金流表"), "Appended preference must stay inside top Sections")
        XCTAssertLessThanOrEqual(snap.content.count, 6100, "Total memory size must stay bounded")

        let leakedTokens = ["sk-1234567890", "ghp_1234567890", "AIzaSyD1234567890", "AKIAIOSFODNN7EXAMPLE", "abcdefghijklmnopqrstuvwx", "sk-secretkey"]
        for tok in leakedTokens {
            XCTAssertFalse(snap.content.contains(tok), "Secret token leaked into LONG_TERM_MEMORY.md: \(tok)")
        }

        let anchor = try await mem.renderAnchorPrompt() ?? ""
        XCTAssertTrue(anchor.contains("所有財務報告附上現金流表"), "New entries must appear inside renderAnchorPrompt() window")
    }

    // MARK: - Test 12: iPad sidebar toggle isolation & background session safety

    func testIPadSidebarToggleIsolationAndTempBranchRetry() {
        let controller = AppController.shared
        let origDrawer = controller.isDrawerOpen
        let origIPad = controller.isIPadSidebarVisible
        let origTemp = controller.temporaryBranch
        defer {
            controller.isDrawerOpen = origDrawer
            controller.isIPadSidebarVisible = origIPad
            controller.temporaryBranch = origTemp
        }

        controller.isDrawerOpen = true
        controller.isIPadSidebarVisible = true
        controller.toggleSidebar(isRegularWidth: true)
        XCTAssertFalse(controller.isIPadSidebarVisible, "Regular-width toggle must collapse iPad split sidebar")
        XCTAssertFalse(controller.isDrawerOpen, "Regular-width toggle must clear compact isDrawerOpen so keyboard safe area stays intact")

        controller.toggleSidebar(isRegularWidth: false)
        XCTAssertTrue(controller.isDrawerOpen, "Compact-width toggle must open iPhone drawer")

        // Verify temporaryBranch retry cleanly replaces trailing failed turn rather than duplicating
        var branch = TemporaryBranchSession(parentSessionID: nil, parentTitle: "Parent", inheritedContext: [], inheritedLedgerAnchor: nil)
        let u1 = ChatMessage(role: .user, content: "分支問題一")
        let a1 = ChatMessage(role: .assistant, content: "", errorText: "模擬網絡錯誤")
        branch.messages = [u1, a1]
        controller.temporaryBranch = branch
        controller.retryTemporaryBranchLastTurn()
        let userCount = controller.temporaryBranch?.messages.filter { $0.role == .user && $0.content == "分支問題一" }.count ?? 0
        XCTAssertEqual(userCount, 1, "Retry must NOT duplicate user bubble inside TemporaryBranchSession")
        controller.closeTemporaryBranch()
    }

    // MARK: - Test 14 (v3.7.1): JS watchdog terminates loops & recursion without leaking CPU

    func testJavaScriptWatchdogTerminatesLoopsAndRecursion() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("wp-js-v361-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        let store = SandboxWorkspaceStore(rootURL: tmpRoot)
        let slug = SandboxWorkspaceStore.sanitizeSlug("LoopStress")

        let cases = [
            "while (true) {}",
            "for (;;) {}",
            "do {} while (true);",
            "function boom() { return boom(); } boom();",
            "const arrow = () => { return arrow(); }; arrow();",
        ]
        for snippet in cases {
            let started = Date()
            do {
                _ = try await store.evalJavaScript(projectSlug: slug, code: snippet, timeoutSeconds: 0.25)
                XCTFail("Runaway script must fail: \(snippet)")
            } catch {
                let elapsed = Date().timeIntervalSince(started)
                XCTAssertLessThan(elapsed, 1.5, "Script took too long (\(elapsed)s): \(snippet)")
            }
        }
        let ok = try await store.evalJavaScript(projectSlug: slug, code: "const x = 6 * 7; x;", timeoutSeconds: 1.0)
        XCTAssertTrue(ok.contains("42"))
    }

    // MARK: - Test 15 (v3.6.1): Office column overflow, non-finite image width & Emoji sheet title UTF-16 <= 31

    func testOfficeOverflowNonFiniteAndEmojiSheetNames() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("wp-office-v361-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        // 1. Malformed 20-letter XLSX cell reference must not trap on Int overflow
        let giantColXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>ok</t></is></c><c r="ZZZZZZZZZZZZZZZZZZZZ1" t="inlineStr"><is><t>overflow</t></is></c></row></sheetData>
        </worksheet>
        """
        var weirdXlsx = ZIPArchiveWriter()
        weirdXlsx.addText(path: "[Content_Types].xml", text: "<Types/>")
        weirdXlsx.addText(path: "xl/worksheets/sheet1.xml", text: giantColXML)
        let weirdData = try weirdXlsx.finalize()
        let extracted = try OfficeDocumentExtractor.extractText(from: weirdData, fileName: "giant.xlsx", maxChars: 4000)
        XCTAssertTrue(extracted.contains("ok"))

        // 2. Non-finite widthInches in DOCX must not trap
        let onePxPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        let docxOut = tmpDir.appendingPathComponent("nonfinite.docx")
        _ = try OfficeDocumentBuilder.buildDOCX(
            spec: [
                "title": "測試報告",
                "blocks": [
                    ["type": "image", "path": "pixel.png", "widthInches": Double.infinity],
                    ["type": "image", "path": "pixel.png", "widthInches": Double.nan],
                    ["type": "image", "path": "pixel.png", "widthInches": 1e18],
                ],
            ],
            outputURL: docxOut,
            resolveImageData: { _ in (onePxPNG, "png") }
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: docxOut.path))

        // 3. Emoji ZWJ sheet titles must stay <= 31 UTF-16 code units
        let emojiName = String(repeating: "👨‍👩‍👧‍👦表", count: 8)
        let xlsxOut = tmpDir.appendingPathComponent("emoji.xlsx")
        _ = try OfficeDocumentBuilder.buildXLSX(
            spec: [
                "sheets": [
                    ["name": emojiName, "rows": [["A", "B"], [1, 2]]],
                    ["name": emojiName, "rows": [["C", "D"], [3, 4]]],
                ],
            ],
            outputURL: xlsxOut
        )
        let xlsxData = try Data(contentsOf: xlsxOut)
        let reader = try OfficeDocumentExtractor.ZIPArchiveReader(data: xlsxData)
        guard let wbData = try reader.extract(path: "xl/workbook.xml") else {
            return XCTFail("Missing xl/workbook.xml")
        }
        let wbXML = String(decoding: wbData, as: UTF8.self)
        let regex = try NSRegularExpression(pattern: "name=\"([^\"]+)\"")
        let ns = wbXML as NSString
        let matches = regex.matches(in: wbXML, range: NSRange(location: 0, length: ns.length))
        XCTAssertEqual(matches.count, 2)
        for m in matches {
            let name = ns.substring(with: m.range(at: 1))
            XCTAssertLessThanOrEqual(name.utf16.count, 31, "Excel sheet name exceeded 31 UTF-16 units: \(name) (\(name.utf16.count))")
        }
    }

    // MARK: - Test 16 (v3.6.1): In-place compaction bounds base64 image payloads across 20 rounds

    func testInPlaceCompactionBoundsVisualPayloads() {
        var messages: [[String: Any]] = [["role": "system", "content": "sys"]]
        let bigB64 = "data:image/jpeg;base64," + String(repeating: "A", count: 20_000)
        for i in 1...20 {
            messages.append(["role": "tool", "tool_call_id": "t\(i)", "content": String(repeating: "x", count: 5_000)])
            messages.append([
                "role": "user",
                "content": [
                    ["type": "text", "text": "page \(i)"],
                    ["type": "image_url", "image_url": ["url": bigB64]],
                ],
            ])
            messages = AppController.compactHistoricalToolMessages(messages, keepRecentVerbatim: 8, maxOldChars: 3600, keepRecentVisuals: 2)
        }
        let encoded = try? JSONSerialization.data(withJSONObject: messages, options: [.withoutEscapingSlashes])
        XCTAssertNotNil(encoded)
        let raw = String(decoding: encoded ?? Data(), as: UTF8.self)
        let b64Count = raw.components(separatedBy: "data:image/jpeg;base64,").count - 1
        XCTAssertEqual(b64Count, 2, "Only the latest 2 inline base64 images must survive in-place compaction")
    }
}
