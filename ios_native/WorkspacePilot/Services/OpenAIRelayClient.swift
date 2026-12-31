import Foundation

/// High-performance native URLSession HTTP/2 & HTTP/3 OpenAI-compatible Relay client.
/// Supports TLS pre-connect warmup, zero-buffered SSE streaming, OpenAI function tool calling,
/// native image generation (`/v1/images/generations`), and dynamic model discovery (`/v1/models`).
actor OpenAIRelayClient {
    static let shared = OpenAIRelayClient()

    struct StreamToolCall: Sendable {
        var id: String
        var name: String
        var arguments: String
    }

    struct ChatCompletionResult: Sendable {
        let text: String
        let toolCalls: [StreamToolCall]
        let ttftMs: Int?
        let totalMs: Int
        let completedCleanly: Bool
        let reasoningContent: String

        init(
            text: String,
            toolCalls: [StreamToolCall],
            ttftMs: Int?,
            totalMs: Int,
            completedCleanly: Bool,
            reasoningContent: String = ""
        ) {
            self.text = text
            self.toolCalls = toolCalls
            self.ttftMs = ttftMs
            self.totalMs = totalMs
            self.completedCleanly = completedCleanly
            self.reasoningContent = reasoningContent
        }
    }

    struct StreamInterruptedError: LocalizedError, Sendable {
        let underlyingDescription: String
        let partialText: String
        var errorDescription: String? { "連線中斷：\(underlyingDescription)" }
    }

    private let session: URLSession
    private var prewarmedHosts: Set<String> = []
    private static let imageGenLimiter = AsyncConcurrencyLimiter(maxConcurrent: 2)
    private static let maxStreamBytes = 4 * 1024 * 1024
    private static let maxToolCallSlots = 64

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 3600
        cfg.httpMaximumConnectionsPerHost = 24
        cfg.waitsForConnectivity = true
        cfg.multipathServiceType = .handover
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    static func normalizedBaseURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme != nil, url.host != nil else {
            return "https://api.openai.com/v1"
        }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.isEmpty ? "\(trimmed)/v1" : trimmed
    }

    /// Pre-warms DNS + TCP + TLS 1.3 handshake to the relay host at app startup
    /// so the user's first prompt avoids 150-400 ms cold handshake latency.
    func prewarm(baseURL: String = GeneratedRelayConfig.baseURL) async {
        let normalized = Self.normalizedBaseURL(baseURL)
        guard let url = URL(string: normalized), let host = url.host, let scheme = url.scheme,
              prewarmedHosts.insert(host.lowercased()).inserted,
              let root = URL(string: "\(scheme)://\(host)/") else { return }
        var req = URLRequest(url: root)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 4
        req.assumesHTTP3Capable = true
        _ = try? await session.data(for: req)
    }

    nonisolated static func applyReasoningOptions(
        to payload: inout [String: Any],
        effort: String,
        isDeepSeek: Bool
    ) {
        let normalized = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isDeepSeek {
            switch normalized {
            case "off":
                payload["thinking"] = ["type": "disabled"]
            case "low", "medium", "high":
                payload["reasoning_effort"] = normalized
            default:
                break
            }
        } else {
            switch normalized {
            case "off":
                payload["reasoning_effort"] = "none"
            case "none", "low", "medium", "high":
                payload["reasoning_effort"] = normalized
            default:
                break
            }
        }
    }

    /// Resolves effective reasoning effort per track when user leaves thinking on Auto (`""`).
    /// Explicit user selections always win.
    nonisolated static func effectiveReasoningEffort(
        userEffort: String,
        model: String,
        track: WorkspacePilotComposerTrack,
        isDeepSeek: Bool
    ) -> String {
        let normalized = userEffort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalized.isEmpty {
            return normalized
        }
        guard track == .chat else {
            return ""
        }
        if isDeepSeek {
            return "off"
        }
        let lowerModel = model.lowercased()
        if lowerModel.contains("sol") {
            return "none"
        }
        if lowerModel.contains("astra") {
            return "low"
        }
        return "low"
    }

    /// Filters tool declarations by composer track.
    /// `.chat` keeps lightweight tools and `.task` exposes the full workbench.
    nonisolated static func filteredToolsSchema(
        track: WorkspacePilotComposerTrack,
        isDeepSeek: Bool
    ) -> [[String: Any]] {
        let all = nativeToolsSchema
        return all.filter { entry in
            guard let name = (entry["function"] as? [String: Any])?["name"] as? String else { return false }
            if track == .task {
                return true
            }
            if name == "generate_image" || name == "office_create_pptx" || name == "office_create_docx" || name == "office_create_xlsx" || name == "workspace_list" {
                return true
            }
            if isDeepSeek && name == "web_search" {
                return true
            }
            return false
        }
    }

    func fetchModels(baseURL: String, apiKey: String) async -> [String] {
        let allowed = RelayModelCatalog.availableCuratedModels(
            deepSeekEnabled: !GeneratedRelayConfig.deepSeekAPIKey.isEmpty
        )
        guard !apiKey.isEmpty,
              let url = URL(string: "\(Self.normalizedBaseURL(baseURL))/models") else {
            return allowed
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("Workspace Pilot/3.7.1", forHTTPHeaderField: "User-Agent")
        req.assumesHTTP3Capable = true
        req.timeoutInterval = 10

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            return allowed
        }
        let ids = Set(list.compactMap { $0["id"] as? String }.filter { !RelayModelCatalog.isImageModel($0) })
        let ordered = allowed.filter { id in
            RelayModelCatalog.isDeepSeekModel(id) || ids.contains(id)
        }
        return ordered.isEmpty ? allowed : ordered
    }

    /// Streams a chat completion over SSE from a pre-serialized Sendable JSON request body,
    /// emitting text deltas immediately and returning accumulated text, reasoning trace, + any tool calls.
    func streamChatCompletion(
        baseURL: String,
        apiKey: String,
        requestBody: Data,
        onReasoning: (@Sendable () async -> Void)? = nil,
        onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatCompletionResult {
        guard !apiKey.isEmpty else {
            throw NSError(domain: "WorkspacePilotRelay", code: 401, userInfo: [NSLocalizedDescriptionKey: "未設定模型服務 API Key。"])
        }
        guard let url = URL(string: "\(Self.normalizedBaseURL(baseURL))/chat/completions") else {
            throw NSError(domain: "WorkspacePilotRelay", code: 400, userInfo: [NSLocalizedDescriptionKey: "模型服務地址格式無效。"])
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Workspace Pilot/3.7.1", forHTTPHeaderField: "User-Agent")
        // Use HTTP/2 over TCP instead of QUIC/UDP to eliminate NAT idle drops (-1005) on long research streams.
        req.assumesHTTP3Capable = false
        req.timeoutInterval = 300
        req.httpBody = requestBody

        let started = CFAbsoluteTimeGetCurrent()
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "WorkspacePilotRelay", code: -1, userInfo: [NSLocalizedDescriptionKey: "伺服器未傳回有效 HTTP 回應。"])
        }
        guard (200..<300).contains(http.statusCode) else {
            var errBody = ""
            for try await line in bytes.lines {
                errBody += line
                if errBody.count > 400 { break }
            }
            throw NSError(
                domain: "WorkspacePilotRelay",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "模型服務傳回 HTTP \(http.statusCode)：\(errBody.prefix(220))"]
            )
        }

        var fullText = ""
        var fullReasoning = ""
        var didNotifyReasoning = false
        var ttftMs: Int?
        var toolCallsByIndex: [Int: StreamToolCall] = [:]
        var receivedDone = false
        var receivedFinishReason = false

        do {
            for try await rawLine in bytes.lines {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" {
                    receivedDone = true
                    break
                }
                guard let data = payload.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choices = obj["choices"] as? [[String: Any]],
                      let first = choices.first else { continue }

                if let reason = first["finish_reason"] as? String, !reason.isEmpty {
                    receivedFinishReason = true
                }
                guard let delta = first["delta"] as? [String: Any] else { continue }

                if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty {
                    if fullReasoning.utf8.count < Self.maxStreamBytes {
                        fullReasoning += reasoning
                    }
                    if !didNotifyReasoning && fullText.isEmpty {
                        didNotifyReasoning = true
                        await onReasoning?()
                    }
                }

                if let content = delta["content"] as? String, !content.isEmpty {
                    if ttftMs == nil {
                        ttftMs = Int((CFAbsoluteTimeGetCurrent() - started) * 1000.0)
                    }
                    if fullText.utf8.count >= Self.maxStreamBytes {
                        throw StreamInterruptedError(underlyingDescription: "單輪回覆超出 4 MB 保護上限", partialText: fullText)
                    }
                    fullText += content
                    await onDelta(content)
                }

                if let tcList = delta["tool_calls"] as? [[String: Any]] {
                    for tc in tcList {
                        let index = tc["index"] as? Int ?? 0
                        guard index >= 0, index < Self.maxToolCallSlots else { continue }
                        var entry = toolCallsByIndex[index] ?? StreamToolCall(id: "", name: "", arguments: "")
                        if let id = tc["id"] as? String, !id.isEmpty { entry.id = id }
                        if let fn = tc["function"] as? [String: Any] {
                            if let name = fn["name"] as? String, !name.isEmpty { entry.name += name }
                            if let args = fn["arguments"] as? String, !args.isEmpty,
                               entry.arguments.utf8.count < 512 * 1024 {
                                entry.arguments += args
                            }
                        }
                        toolCallsByIndex[index] = entry
                    }
                }
            }
        } catch {
            if error is CancellationError || (error as NSError).code == NSURLErrorCancelled || Task.isCancelled {
                throw CancellationError()
            }
            throw StreamInterruptedError(underlyingDescription: error.localizedDescription, partialText: fullText)
        }

        let orderedCalls = toolCallsByIndex.keys.sorted().compactMap { toolCallsByIndex[$0] }
        let completedCleanly = receivedDone || receivedFinishReason
        if !completedCleanly && !Task.isCancelled {
            throw StreamInterruptedError(underlyingDescription: "串流回應在完成前提前中斷", partialText: fullText)
        }
        // Reject truncated/malformed JSON tool arguments so invalid calls never poison apiMessages.
        for tc in orderedCalls {
            let trimmedArgs = tc.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedArgs.isEmpty {
                guard let argData = trimmedArgs.data(using: .utf8),
                      (try? JSONSerialization.jsonObject(with: argData) as? [String: Any]) != nil else {
                    throw StreamInterruptedError(
                        underlyingDescription: "工具參數串流未完整接收（\(tc.name)），正在自動重試",
                        partialText: fullText
                    )
                }
            }
        }
        let totalMs = Int((CFAbsoluteTimeGetCurrent() - started) * 1000.0)
        return ChatCompletionResult(
            text: fullText,
            toolCalls: orderedCalls,
            ttftMs: ttftMs,
            totalMs: totalMs,
            completedCleanly: completedCleanly,
            reasoningContent: fullReasoning
        )
    }

    /// Calls OpenAI Responses API native `web_search` (parity with Android Workspace Pilot engine).
    /// Returns formatted summary + markdown source links, or nil if relay doesn't support it.
    func performNativeWebSearch(
        baseURL: String,
        apiKey: String,
        model: String,
        query: String,
        maxResults: Int = 8
    ) async -> String? {
        guard !apiKey.isEmpty,
              let url = URL(string: "\(Self.normalizedBaseURL(baseURL))/responses") else { return nil }
        let payload: [String: Any] = [
            "model": model,
            "reasoning": ["effort": "low"],
            "tools": [["type": "web_search"]],
            "include": ["web_search_call.action.sources"],
            "input": "Search the live web for: \(query)\nReturn a concise, accurate, up-to-date summary with up to \(maxResults) cited markdown source links.",
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Workspace Pilot/3.7.1", forHTTPHeaderField: "User-Agent")
        req.assumesHTTP3Capable = false
        req.timeoutInterval = 45
        req.httpBody = body

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = json["output"] as? [[String: Any]] else { return nil }

        var texts: [String] = []
        var sources: [String] = []
        var seen = Set<String>()
        for item in output {
            let type = item["type"] as? String ?? ""
            if type == "message", let blocks = item["content"] as? [[String: Any]] {
                for b in blocks {
                    if let t = b["text"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        texts.append(t.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    if let anns = b["annotations"] as? [[String: Any]] {
                        for ann in anns where (ann["type"] as? String) == "url_citation" {
                            if let u = ann["url"] as? String, seen.insert(u).inserted {
                                let title = (ann["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? u
                                sources.append("- [\(title)](\(u))")
                            }
                        }
                    }
                }
            } else if type == "web_search_call",
                      let action = item["action"] as? [String: Any],
                      let list = action["sources"] as? [[String: Any]] {
                for src in list {
                    if let u = src["url"] as? String, seen.insert(u).inserted {
                        let title = (src["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? u
                        sources.append("- [\(title)](\(u))")
                    }
                }
            }
        }
        guard !texts.isEmpty || !sources.isEmpty else { return nil }
        var out = texts.joined(separator: "\n\n")
        if !sources.isEmpty {
            out += "\n\n來源連結：\n" + sources.prefix(maxResults).joined(separator: "\n")
        }
        return out
    }

    nonisolated static func isRetryableError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return false }
        if error is StreamInterruptedError { return true }
        if ns.domain == NSURLErrorDomain {
            let retryCodes: Set<Int> = [
                NSURLErrorTimedOut,
                NSURLErrorNetworkConnectionLost,
                NSURLErrorNotConnectedToInternet,
                NSURLErrorCannotConnectToHost,
                NSURLErrorCannotFindHost,
                NSURLErrorDNSLookupFailed,
                NSURLErrorResourceUnavailable,
            ]
            return retryCodes.contains(ns.code)
        }
        if ns.domain == "WorkspacePilotRelay" {
            return ns.code == 408 || ns.code == 429 || (500...599).contains(ns.code)
        }
        return false
    }

    /// Generates an image via `/v1/images/generations` and writes the PNG to local storage.
    func generateImage(
        baseURL: String,
        apiKey: String,
        prompt: String,
        model: String = GeneratedRelayConfig.defaultImageModel,
        size: String = "1024x1536"
    ) async throws -> GeneratedMediaItem {
        guard !apiKey.isEmpty else { throw WorkspaceError("尚未設定圖片生成服務。") }
        await Self.imageGenLimiter.acquire()
        defer { Task { await Self.imageGenLimiter.release() } }
        let allowed = ["gpt-image-2.6-sunburst", "gpt-image-2.6-flare"]
        let candidates = (allowed.contains(model) ? [model] + allowed.filter { $0 != model } : allowed)

        var lastErr: Error?
        for activeModel in candidates {
            do {
                guard let url = URL(string: "\(Self.normalizedBaseURL(baseURL))/images/generations") else {
                    throw NSError(domain: "WorkspacePilotRelay", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid image endpoint"])
                }
                let payload: [String: Any] = [
                    "model": activeModel,
                    "prompt": prompt,
                    "size": size,
                    "quality": "medium",
                    "n": 1,
                ]
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("Workspace Pilot/3.7.1", forHTTPHeaderField: "User-Agent")
                req.assumesHTTP3Capable = false
                req.timeoutInterval = 120
                req.httpBody = try JSONSerialization.data(withJSONObject: payload)

                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                    let snippet = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .prefix(200) ?? ""
                    let msg = snippet.isEmpty ? "圖片服務傳回 HTTP \(code)" : "圖片服務傳回 HTTP \(code)：\(snippet)"
                    throw NSError(domain: "WorkspacePilotRelay", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
                }
                let extracted: (b64: Data?, remoteURL: URL?) = try autoreleasepool {
                    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let items = json["data"] as? [[String: Any]],
                          let first = items.first else {
                        throw NSError(domain: "WorkspacePilotRelay", code: -2, userInfo: [NSLocalizedDescriptionKey: "Empty image payload"])
                    }
                    if let b64 = first["b64_json"] as? String, !b64.isEmpty,
                       let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
                        return (decoded, nil)
                    }
                    if let remoteStr = first["url"] as? String, let remoteURL = URL(string: remoteStr) {
                        return (nil, remoteURL)
                    }
                    throw NSError(domain: "WorkspacePilotRelay", code: -3, userInfo: [NSLocalizedDescriptionKey: "Missing image bytes"])
                }

                let pngData: Data
                if let decoded = extracted.b64 {
                    pngData = decoded
                } else if let remoteURL = extracted.remoteURL {
                    guard InAppBrowserEngine.isAllowedPublicAgentURL(remoteURL.absoluteString) != nil else {
                        throw NSError(domain: "WorkspacePilotRelay", code: 403, userInfo: [NSLocalizedDescriptionKey: "圖片服務傳回非公網位址，已拒絕下載。"])
                    }
                    let (downloaded, dlResp) = try await session.data(from: remoteURL)
                    guard let dlHTTP = dlResp as? HTTPURLResponse, (200..<300).contains(dlHTTP.statusCode),
                          !downloaded.isEmpty, downloaded.count <= 32 * 1024 * 1024 else {
                        let code = (dlResp as? HTTPURLResponse)?.statusCode ?? -1
                        throw NSError(domain: "WorkspacePilotRelay", code: code, userInfo: [NSLocalizedDescriptionKey: "下載生成圖片失敗（HTTP \(code)）"])
                    }
                    pngData = downloaded
                } else {
                    throw NSError(domain: "WorkspacePilotRelay", code: -3, userInfo: [NSLocalizedDescriptionKey: "Missing image bytes"])
                }

                let docs = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let mediaDir = docs.appendingPathComponent("generated_media", isDirectory: true)
                try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
                let outURL = mediaDir.appendingPathComponent("workspace-pilot-\(UUID().uuidString.prefix(8)).png")
                try pngData.write(to: outURL, options: .atomic)

                let dims = size.split(separator: "x").compactMap { Int($0) }
                let w = dims.first ?? 1024
                let h = dims.count > 1 ? dims[1] : 1536
                let ratio = w == h ? "1:1" : (w > h ? "3:2" : "2:3")
                return GeneratedMediaItem(
                    filePath: outURL.path,
                    prompt: prompt,
                    model: activeModel,
                    aspectRatio: ratio,
                    width: w,
                    height: h
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch {
                lastErr = error
            }
        }
        throw lastErr ?? NSError(domain: "WorkspacePilotRelay", code: -1, userInfo: [NSLocalizedDescriptionKey: "生成圖片失敗"])
    }

    /// Structured loss-minimizing conversation compaction preserving exact numbers,
    /// dates, product codes, clauses, filenames, and user constraints verbatim.
    func compactConversationHistory(
        baseURL: String,
        apiKey: String,
        model: String,
        existingLedger: SessionMemoryLedger,
        messagesToCompact: [ChatMessage]
    ) async throws -> (summary: String, extractedFacts: [String]) {
        guard !messagesToCompact.isEmpty,
              let root = URL(string: Self.normalizedBaseURL(baseURL)),
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkspaceError("無法執行歷史記憶壓縮：未配置中轉站連線。")
        }
        let transcriptLines = messagesToCompact.map { msg -> String in
            let speaker = msg.role == .user ? "用戶" : (msg.role == .assistant ? "助手" : "系統")
            let clipped = msg.content.count > 1800 ? String(msg.content.prefix(1400)) + "…（後略）" : msg.content
            let fileNote = (msg.attachments ?? []).isEmpty ? "" : " [附件: \((msg.attachments ?? []).map(\.fileName).joined(separator: ", "))]"
            return "\(speaker)\(fileNote): \(clipped)"
        }.joined(separator: "\n\n")

        let existingText = existingLedger.renderAnchorPrompt() ?? "(暫無既有帳本)"
        let prompt = """
        你負責把較早的長對話壓縮為「無損事實摘要」供後續多輪繼續推理，嚴禁遺漏或改寫任何關鍵數字、百分比、金額、日期、產品代號、條款頁碼、檔案名稱與用戶硬約束。
        請只輸出合法 JSON（不要 Markdown 代碼圍欄），格式如下：
        {"summary":"簡潔結構化摘要（≤600字，保留關鍵脈絡與結論）","facts":["每條一條確鑿數字／決定／約束／來源"]}

        【既有記憶帳本】
        \(existingText)

        【待壓縮的較早對話】
        \(transcriptLines)
        """

        var payload: [String: Any] = [
            "model": model,
            "stream": false,
            "messages": [
                ["role": "system", "content": "Output valid JSON only with keys summary (string) and facts (array of strings). Never invent numbers."],
                ["role": "user", "content": prompt],
            ],
        ]
        Self.applyReasoningOptions(
            to: &payload,
            effort: "low",
            isDeepSeek: RelayModelCatalog.isDeepSeekModel(model)
        )
        var req = URLRequest(url: root.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.assumesHTTP3Capable = false
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let rootObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = rootObj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw WorkspaceError("壓縮請求未返回有效回應。")
        }
        let cleaned = content
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^```(?:json)?\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
        if let jsonData = cleaned.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            let summary = (parsed["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let facts = (parsed["facts"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !summary.isEmpty || !facts.isEmpty {
                return (String(summary.prefix(SessionMemoryLedger.maxSummaryChars)), facts)
            }
        }
        return (String(cleaned.prefix(SessionMemoryLedger.maxSummaryChars)), [])
    }

    /// Standard OpenAI function-calling tool schema exposed to Workspace Pilot on iOS/iPadOS 27.
    static var nativeToolsSchema: [[String: Any]] {
        [
            [
                "type": "function",
                "function": [
                    "name": "session_memory_read",
                    "description": "Read the active session's persistent structured memory ledger (goal, confirmed facts/numbers, step checklist, key files/artifacts, and compacted earlier-turn summary).",
                    "parameters": [
                        "type": "object",
                        "properties": [:],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "session_memory_update",
                    "description": "Persist confirmed numbers, product specs, clause citations, constraints, step statuses, and key files/artifacts into the session's structured memory ledger so ultra-long tasks never forget or contradict earlier facts.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "goal": ["type": "string", "description": "Optional updated core goal for this session."],
                            "add_facts": [
                                "type": "array",
                                "items": ["type": "string"],
                                "description": "Confirmed facts, exact figures, percentages, dates, citations, or user rules to lock in.",
                            ],
                            "steps": [
                                "type": "array",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "title": ["type": "string"],
                                        "status": ["type": "string", "enum": ["todo", "in_progress", "done"]],
                                    ],
                                    "required": ["title", "status"],
                                ],
                                "description": "Ordered task checklist replacing current steps.",
                            ],
                            "add_artifacts": [
                                "type": "array",
                                "items": ["type": "string"],
                                "description": "Key attached files, generated posters, or referenced policy brochures.",
                            ],
                        ],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "web_search",
                    "description": "Search public webpages by keyword. Open relevant results and cite their URLs. Never include private file contents in searches.",
                    "parameters": [
                        "type": "object", "properties": ["query": ["type": "string"]], "required": ["query"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "browser_open",
                    "description": "Open a public http/https webpage inside Workspace Pilot built-in WKWebView browser (full JS rendering) and return readable text and links. Never launch external Safari.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "url": ["type": "string", "description": "Public http:// or https:// URL."],
                            "maxChars": ["type": "integer", "description": "Maximum text characters (default 7500)."],
                        ],
                        "required": ["url"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "browser_read",
                    "description": "Read the currently loaded webpage inside Workspace Pilot built-in browser.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "maxChars": ["type": "integer", "description": "Maximum text characters (default 7500)."],
                        ],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "browser_click",
                    "description": "Click a button or link in Workspace Pilot built-in browser by CSS selector or visible text.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "selector": ["type": "string", "description": "Optional CSS selector."],
                            "text": ["type": "string", "description": "Optional visible text."],
                        ],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "browser_type",
                    "description": "Type text into an input box inside Workspace Pilot built-in browser by CSS selector or visible label/placeholder. Refuses password or OTP fields (call browser_request_user instead).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "selector": ["type": "string", "description": "Optional CSS selector of the input element."],
                            "label": ["type": "string", "description": "Optional placeholder, aria-label, or field label text."],
                            "text": ["type": "string", "description": "Text to enter."],
                            "submit": ["type": "boolean", "description": "Whether to submit after typing (default false)."],
                        ],
                        "required": ["text"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "browser_scroll",
                    "description": "Scroll Workspace Pilot built-in browser vertically and return updated text.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "pixels": ["type": "integer", "description": "Positive scrolls down, negative scrolls up (default 700)."],
                        ],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "browser_back",
                    "description": "Navigate back to the previous page inside Workspace Pilot built-in browser.",
                    "parameters": [
                        "type": "object",
                        "properties": [:],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "browser_request_user",
                    "description": "Pause and present Workspace Pilot built-in browser takeover sheet to the user when a site requires login, 2FA, or human verification. Suspends until the user taps '完成並交回 AI' and then returns the updated webpage.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "reason": ["type": "string", "description": "Short Chinese instruction telling the user what to complete (e.g. '請登入賬號後點完成並交回 AI')."],
                        ],
                        "required": ["reason"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "generate_image",
                    "description": "Generate a high-resolution PNG image/poster/PPT illustration using GPT Image 2.6, display it inline as a MediaCard, and save a copy into the active sandbox project folder (`assets/*.png` by default).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "prompt": ["type": "string", "description": "Detailed English director-grade image generation prompt (NO text inside PPT illustrations)."],
                            "size": ["type": "string", "description": "Image size: 1536x1024 (landscape/PPT default), 1024x1536 (portrait), or 1024x1024."],
                            "filename": ["type": "string", "description": "Optional relative workspace path inside the active project, e.g. `assets/slide_cover.png`."],
                        ],
                        "required": ["prompt"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "project_create_or_switch",
                    "description": "Create or switch to a standardized sandbox project folder with `MEMORY.md`, `.workspace-pilot/HANDOFF.md`, `.workspace-pilot/TASK_LEDGER.md`, `.workspace-pilot/project.json`, `inputs/`, `assets/`, and `outputs/`.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string", "description": "Project display name."],
                            "goal": ["type": "string", "description": "Optional project goal written to MEMORY.md."],
                        ],
                        "required": ["name"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "project_handoff_update",
                    "description": "Write a concise cross-conversation handoff digest to `.workspace-pilot/HANDOFF.md` and mirror status into `MEMORY.md`.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "summary": ["type": "string", "description": "Concise summary of completed work."],
                            "touched_files": ["type": "array", "items": ["type": "string"], "description": "Relative paths created or modified."],
                            "verified_facts": ["type": "array", "items": ["type": "string"], "description": "Confirmed key figures or decisions."],
                            "next_steps": ["type": "array", "items": ["type": "string"], "description": "Pending next steps."],
                        ],
                        "required": ["summary"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "long_term_memory_update",
                    "description": "Persist a durable user preference, formatting rule, or workflow lesson to global `LONG_TERM_MEMORY.md` (secrets are automatically redacted).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "add_entry": ["type": "string", "description": "One concise preference or lesson to remember across all chats."],
                            "replace_md": ["type": "string", "description": "Optional full markdown replacement."],
                        ],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "office_create_pptx",
                    "description": "Build a standards-compliant 16:9 PowerPoint (.pptx) deliverable in `outputs/` using PingFang HK and flagship `illustrated_atlas` (default) or `executive_editorial` theme. MANDATORY: for decks >= 3 slides, generate 2-4 illustrations via `generate_image` (`size: 1536x1024`, `filename: assets/...`) FIRST and reference them via `imagePath`!",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "output_path": ["type": "string", "description": "Relative output path ending in .pptx, e.g. `outputs/presentation.pptx`."],
                            "theme": ["type": "string", "description": "Theme id: `illustrated_atlas` (default), `executive_editorial`, `midnight_executive`, or `teal_trust`."],
                            "deck_title": ["type": "string", "description": "Deck title shown in footer."],
                            "allow_text_only": ["type": "boolean", "description": "Only set true if the user explicitly requested a text-only deck with no images."],
                            "slides": [
                                "type": "array",
                                "description": "Array of slide objects. Each has `layout` (`cover`, `section`, `kpi_grid`, `two_column`, `table`, `image_split`, `dual_image_compare`, `content`, `closing`), `title`, `subtitle`, `kicker`, `imagePath` (relative path in assets/), `bullets`, `metrics`, `headers`, `rows`, `leftImagePath`, `rightImagePath`, `leftTitle`, `rightTitle`, `leftBullets`, `rightBullets`.",
                                "items": ["type": "object"],
                            ],
                        ],
                        "required": ["output_path", "slides"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "office_create_docx",
                    "description": "Build a standards-compliant A4 Word (.docx) document in `outputs/` using Hong Kong Traditional Chinese and PingFang HK with headings, callouts, zebra tables, and optional embedded images.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "output_path": ["type": "string", "description": "Relative output path ending in .docx, e.g. `outputs/report.docx`."],
                            "title": ["type": "string", "description": "Document title."],
                            "subtitle": ["type": "string", "description": "Optional subtitle."],
                            "accent": ["type": "string", "description": "Optional 6-char hex accent color (default 173C3C)."],
                            "blocks": [
                                "type": "array",
                                "description": "Ordered blocks: `{type: 'h1'|'h2'|'paragraph'|'bullet'|'callout', text}` or `{type: 'table', headers, rows}` or `{type: 'image', path, widthInches}`.",
                                "items": ["type": "object"],
                            ],
                        ],
                        "required": ["output_path", "title", "blocks"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "office_create_xlsx",
                    "description": "Build a multi-sheet Excel (.xlsx) workbook in `outputs/` with live dynamic formulas (strings starting with `=`, e.g. `=SUM(B2:B10)`), styled dark-teal headers, blue numeric inputs, black formulas, and frozen header row.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "output_path": ["type": "string", "description": "Relative output path ending in .xlsx, e.g. `outputs/model.xlsx`."],
                            "sheets": [
                                "type": "array",
                                "description": "Array of sheets: `{name: string, rows: [[cell, ...], ...]}`.",
                                "items": ["type": "object"],
                            ],
                        ],
                        "required": ["output_path", "sheets"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "workspace_list",
                    "description": "List files inside the active iOS/iPadOS sandbox project folder (`Documents/WorkspacePilot_Projects/<project>/`) to inspect code, scripts, inputs, and outputs.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "project_slug": ["type": "string", "description": "Optional sandbox project slug (defaults to active workspace)."],
                        ],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "workspace_read",
                    "description": "Read a UTF-8 code or text file inside the active sandbox project folder with line numbers for safe inspection before editing.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "relative_path": ["type": "string", "description": "Relative path inside the project folder (e.g. `src/main.py` or `.workspace-pilot/PROJECT_MEMORY.md`)."],
                            "start_line": ["type": "integer", "description": "Optional 1-indexed start line (default 1)."],
                            "max_lines": ["type": "integer", "description": "Optional max lines to read (default 220, max 400)."],
                            "project_slug": ["type": "string", "description": "Optional sandbox project slug."],
                        ],
                        "required": ["relative_path"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "workspace_write",
                    "description": "Create or replace a UTF-8 code, script, config, or markdown file inside the active sandbox project folder.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "relative_path": ["type": "string", "description": "Relative path inside the project folder."],
                            "content": ["type": "string", "description": "Full UTF-8 text content to write."],
                            "project_slug": ["type": "string", "description": "Optional sandbox project slug."],
                        ],
                        "required": ["relative_path", "content"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "apply_patch",
                    "description": "Apply Codex-style unified context patches (`*** Begin Patch` ... `*** Update File:` / `*** Add File:` / `*** Delete File:` / `*** Move to:` ... `*** End Patch`) inside the active sandbox project folder.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "input": ["type": "string", "description": "Full patch text starting with `*** Begin Patch` and ending with `*** End Patch`."],
                            "project_slug": ["type": "string", "description": "Optional sandbox project slug."],
                        ],
                        "required": ["input"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "workspace_eval_js",
                    "description": "Execute sandboxed JavaScript in the active project folder via JavaScriptCore for financial calculations, CSV/JSON transforms, algorithm checks, and data validation. Provides read-only `readFile(relPath)`, `listFiles()`, and captured `console.log/warn/error` (5s timeout).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "code": ["type": "string", "description": "JavaScript code to execute."],
                            "project_slug": ["type": "string", "description": "Optional sandbox project slug."],
                        ],
                        "required": ["code"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "schedule_list",
                    "description": "List all on-device scheduled tasks with their repeat rule, time, enabled state, and last run summary.",
                    "parameters": ["type": "object", "properties": [:]],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "schedule_create",
                    "description": "Create a pure on-device scheduled task reminder (no server required). Notifications fire at the chosen time and execute automatically when tapped or opened.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "title": ["type": "string", "description": "Short task title."],
                            "prompt": ["type": "string", "description": "Instruction sent to Workspace Pilot when the task runs."],
                            "repeat_rule": ["type": "string", "enum": ["once", "daily", "weekdays", "weekly"], "description": "Repeat frequency."],
                            "hour": ["type": "integer", "description": "Hour in 24h local time (0-23)."],
                            "minute": ["type": "integer", "description": "Minute (0-59)."],
                            "weekday": ["type": "integer", "description": "1=Sun..7=Sat (used only when repeat_rule=weekly)."],
                        ],
                        "required": ["title", "prompt", "repeat_rule", "hour", "minute"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "schedule_toggle",
                    "description": "Enable or disable an existing scheduled task by ID.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "id": ["type": "string", "description": "UUID of the scheduled task."],
                            "enabled": ["type": "boolean", "description": "Target enabled state."],
                        ],
                        "required": ["id"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "schedule_delete",
                    "description": "Delete an existing scheduled task by ID.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "id": ["type": "string", "description": "UUID of the scheduled task."],
                        ],
                        "required": ["id"],
                    ],
                ],
            ],
        ]
    }

    /// Transcribes a 16 kHz mono PCM16 WAV recording via the OpenAI-compatible relay.
    /// Primary route uses multimodal `input_audio` on `gpt-6.3-astra` (`/v1/chat/completions`),
    /// falling back once to standard multipart `/v1/audio/transcriptions` (`whisper-1`) on HTTP 400/404.
    func transcribeAudioWAV(
        _ wavData: Data,
        baseURL: String,
        apiKey: String,
        preferredModel: String = "gpt-6.3-astra"
    ) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw NSError(domain: "WorkspacePilotRelay", code: 401, userInfo: [NSLocalizedDescriptionKey: "未設定語音轉寫金鑰。"])
        }
        guard wavData.count > 44 else {
            return ""
        }

        let normalized = Self.normalizedBaseURL(baseURL)
        guard let chatURL = URL(string: "\(normalized)/chat/completions") else {
            throw NSError(domain: "WorkspacePilotRelay", code: 400, userInfo: [NSLocalizedDescriptionKey: "中轉地址格式無效。"])
        }

        let systemPrompt = "You are a verbatim speech-to-text transcription engine. Output ONLY the exact spoken words from the audio in their spoken language (use Hong Kong Traditional Chinese characters for Chinese/Cantonese speech, English for English speech), with natural punctuation. If the audio is silent or contains no intelligible speech, output an empty string. Never answer questions, translate, or add commentary."

        let payload: [String: Any] = [
            "model": preferredModel,
            "temperature": 0,
            "reasoning_effort": "none",
            "messages": [
                ["role": "system", "content": systemPrompt],
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": "Transcribe this speech recording verbatim:"],
                        [
                            "type": "input_audio",
                            "input_audio": [
                                "data": wavData.base64EncodedString(),
                                "format": "wav",
                            ],
                        ],
                    ],
                ],
            ],
        ]

        var req = URLRequest(url: chatURL)
        req.httpMethod = "POST"
        req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Workspace Pilot/3.7.1", forHTTPHeaderField: "User-Agent")
        req.assumesHTTP3Capable = false
        req.timeoutInterval = 45
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw NSError(domain: "WorkspacePilotRelay", code: -1, userInfo: [NSLocalizedDescriptionKey: "語音轉寫伺服器未傳回有效回應。"])
        }

        if (200..<300).contains(http.statusCode) {
            let text = Self.extractTranscriptText(fromChatCompletionData: data)
            let lower = text.lowercased()
            if lower.hasPrefix("i'm sorry") || lower.hasPrefix("i cannot") || lower.contains("抱歉，我無法") || lower.contains("無法識別") || lower.contains("無法辨識") || lower.contains("无法识别") {
                return ""
            }
            return text
        }

        if [400, 404, 415, 422, 500, 501, 502, 503].contains(http.statusCode) {
            return try await transcribeViaMultipartWhisper(wavData, normalizedBaseURL: normalized, apiKey: trimmedKey)
        }

        let detail = Self.extractErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
        throw NSError(domain: "WorkspacePilotRelay", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "語音轉寫失敗：\(detail)"])
    }

    private func transcribeViaMultipartWhisper(
        _ wavData: Data,
        normalizedBaseURL: String,
        apiKey: String
    ) async throws -> String {
        guard let url = URL(string: "\(normalizedBaseURL)/audio/transcriptions") else {
            throw NSError(domain: "WorkspacePilotRelay", code: 400, userInfo: [NSLocalizedDescriptionKey: "語音轉寫地址無效。"])
        }
        let boundary = "----WorkspacePilotAudioBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        func appendText(_ s: String) {
            if let d = s.data(using: .utf8) { body.append(d) }
        }
        appendText("--\(boundary)\r\n")
        appendText("Content-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-1\r\n")
        appendText("--\(boundary)\r\n")
        appendText("Content-Disposition: form-data; name=\"response_format\"\r\n\r\njson\r\n")
        appendText("--\(boundary)\r\n")
        appendText("Content-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n")
        appendText("Content-Type: audio/wav\r\n\r\n")
        body.append(wavData)
        appendText("\r\n--\(boundary)--\r\n")

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("Workspace Pilot/3.7.1", forHTTPHeaderField: "User-Agent")
        req.assumesHTTP3Capable = false
        req.timeoutInterval = 45
        req.httpBody = body

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw NSError(domain: "WorkspacePilotRelay", code: -1, userInfo: [NSLocalizedDescriptionKey: "語音轉寫伺服器未傳回有效回應。"])
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = Self.extractErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
            throw NSError(domain: "WorkspacePilotRelay", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "語音轉寫失敗：\(detail)"])
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractTranscriptText(fromChatCompletionData data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            return ""
        }
        if let text = message["content"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let parts = message["content"] as? [[String: Any]] {
            let joined = parts.compactMap { part -> String? in
                if let t = part["text"] as? String { return t }
                return nil
            }.joined()
            return joined.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = json["error"] as? [String: Any], let msg = err["message"] as? String, !msg.isEmpty {
                return msg
            }
            if let msg = json["message"] as? String, !msg.isEmpty {
                return msg
            }
        }
        return nil
    }
}
