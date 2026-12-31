import Foundation
import SwiftUI

enum WorkspacePilotComposerTrack: String, CaseIterable, Codable, Sendable, Identifiable {
    case chat = "對話"
    case task = "任務"

    var id: String { rawValue }
}

enum AppAppearanceMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "系統預設"
        case .light: return "淺色"
        case .dark: return "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum WorkspacePilotNumberFormat {
    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = ","
        return f
    }()

    static func grouped(_ value: Int) -> String {
        formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

struct KBCitation: Identifiable, Codable, Hashable, Sendable {
    var id: String { "\(index)-\(title)-\(locator)" }
    let index: Int
    let title: String
    let path: String
    let locator: String
    let snippet: String
}

struct KBHit: Identifiable, Hashable, Sendable {
    var id: String { "\(path)|\(locator)|\(snippet.prefix(32))" }
    let title: String
    let path: String
    let kind: String
    let locator: String
    let snippet: String
    let score: Double
}

struct KBStatusSnapshot: Sendable {
    let ready: Bool
    let docCount: Int
    let chunkCount: Int
    let fileBytes: Int64
    let ftsAvailable: Bool
    let lastSearchMs: Double?
    let lastSearchCacheHit: Bool
    let error: String?

    var formattedSize: String {
        let mb = Double(fileBytes) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }
}

struct GeneratedMediaItem: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let filePath: String
    var localURL: URL {
        URL.applicationSupportDirectory.appending(path: "generated_media", directoryHint: .isDirectory)
            .appending(path: (filePath as NSString).lastPathComponent)
    }
    let prompt: String
    let model: String
    let aspectRatio: String
    let width: Int
    let height: Int
    let createdAt: Date

    init(
        id: UUID = UUID(),
        filePath: String,
        prompt: String,
        model: String,
        aspectRatio: String,
        width: Int,
        height: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.filePath = filePath
        self.prompt = prompt
        self.model = model
        self.aspectRatio = aspectRatio
        self.width = width
        self.height = height
        self.createdAt = createdAt
    }
}

struct ToolActivityEvent: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let toolName: String
    let summary: String
    let durationMs: Int?
    let completed: Bool
    let aspectRatio: String?
    let detail: String?

    init(
        id: UUID = UUID(),
        toolName: String,
        summary: String,
        durationMs: Int? = nil,
        completed: Bool = false,
        aspectRatio: String? = nil,
        detail: String? = nil
    ) {
        self.id = id
        self.toolName = toolName
        self.summary = summary
        self.durationMs = durationMs
        self.completed = completed
        self.aspectRatio = aspectRatio
        self.detail = detail
    }
}

struct ChatAttachment: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let fileName: String
    let mimeType: String

    var isImage: Bool { mimeType == "image/jpeg" }
    var url: URL {
        URL.applicationSupportDirectory.appending(path: "chat-attachments", directoryHint: .isDirectory)
            .appending(path: id.uuidString).appendingPathExtension(isImage ? "jpg" : "txt")
    }

    static let limit = 8
    static let byteLimit = 35 * 1024 * 1024
    static let characterLimit = 120_000
}

struct LedgerStep: Identifiable, Codable, Hashable, Sendable {
    enum Status: String, Codable, Hashable, Sendable {
        case todo
        case inProgress = "in_progress"
        case done
    }

    var id: UUID
    var title: String
    var status: Status

    init(id: UUID = UUID(), title: String, status: Status = .todo) {
        self.id = id
        self.title = title
        self.status = status
    }
}

/// Codex-style persistent structured session ledger preventing long-chain forgetting
/// across multi-round research, Office document synthesis, and multi-turn poster/code edits.
struct SessionMemoryLedger: Codable, Hashable, Sendable {
    static let maxFacts = 50
    static let maxArtifacts = 30
    static let maxSteps = 24
    static let maxSummaryChars = 6000

    var goal: String
    var confirmedFacts: [String]
    var steps: [LedgerStep]
    var artifacts: [String]
    var compactedSummary: String
    var compactedMessageCount: Int
    var updatedAt: Date

    init(
        goal: String = "",
        confirmedFacts: [String] = [],
        steps: [LedgerStep] = [],
        artifacts: [String] = [],
        compactedSummary: String = "",
        compactedMessageCount: Int = 0,
        updatedAt: Date = Date()
    ) {
        self.goal = goal
        self.confirmedFacts = confirmedFacts
        self.steps = steps
        self.artifacts = artifacts
        self.compactedSummary = compactedSummary
        self.compactedMessageCount = compactedMessageCount
        self.updatedAt = updatedAt
    }

    var isEmpty: Bool {
        goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            confirmedFacts.isEmpty &&
            steps.isEmpty &&
            artifacts.isEmpty &&
            compactedSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    mutating func merge(
        goal: String? = nil,
        addFacts: [String]? = nil,
        steps: [LedgerStep]? = nil,
        addArtifacts: [String]? = nil
    ) {
        if let goal {
            let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { self.goal = trimmed }
        }
        if let addFacts {
            var seen = Set(confirmedFacts)
            for raw in addFacts {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, !seen.contains(clean) else { continue }
                seen.insert(clean)
                confirmedFacts.append(clean)
            }
            if confirmedFacts.count > Self.maxFacts {
                confirmedFacts = Array(confirmedFacts.suffix(Self.maxFacts))
            }
        }
        if let steps, !steps.isEmpty {
            let filtered = steps.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !filtered.isEmpty {
                self.steps = Array(filtered.prefix(Self.maxSteps))
            }
        }
        if let addArtifacts {
            var seen = Set(artifacts)
            for raw in addArtifacts {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, !seen.contains(clean) else { continue }
                seen.insert(clean)
                artifacts.append(clean)
            }
            if artifacts.count > Self.maxArtifacts {
                artifacts = Array(artifacts.suffix(Self.maxArtifacts))
            }
        }
        updatedAt = Date()
    }

    func renderAnchorPrompt() -> String? {
        guard !isEmpty else { return nil }
        var sections: [String] = ["<workspace-pilot-session-ledger>"]
        let trimmedGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedGoal.isEmpty {
            sections.append("## 核心目標\n\(trimmedGoal)")
        }
        if !confirmedFacts.isEmpty {
            sections.append("## 已確認事實與關鍵數字（後續回覆必須嚴格一致）\n" + confirmedFacts.map { "- \($0)" }.joined(separator: "\n"))
        }
        if !steps.isEmpty {
            let lines = steps.map { step -> String in
                let mark: String
                switch step.status {
                case .done: mark = "x"
                case .inProgress: mark = "/"
                case .todo: mark = " "
                }
                return "- [\(mark)] \(step.title)"
            }
            sections.append("## 步驟清單\n" + lines.joined(separator: "\n"))
        }
        if !artifacts.isEmpty {
            sections.append("## 關鍵文件與產出索引\n" + artifacts.map { "- \($0)" }.joined(separator: "\n"))
        }
        let summary = compactedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            sections.append("## 已壓縮歷史對話摘要（已摺疊前 \(compactedMessageCount) 則）\n\(summary)")
        }
        sections.append("[約束] 以上為本會話結構化單一事實來源；每核實新數字、條款出處或完成關鍵步驟時，請調用 `session_memory_update` 固化。")
        sections.append("</workspace-pilot-session-ledger>")
        return sections.joined(separator: "\n\n")
    }
}

/// Ephemeral `/btw` side-branch session living strictly in memory.
/// Inherits a read-only snapshot of the active conversation without mutating main history or disk storage.
struct TemporaryBranchSession: Identifiable, Sendable {
    let id: UUID
    let parentSessionID: UUID?
    let parentTitle: String
    let inheritedContext: [ChatMessage]
    let inheritedLedgerAnchor: String?
    var messages: [ChatMessage]
    var isStreaming: Bool
    var statusNote: String?

    init(
        id: UUID = UUID(),
        parentSessionID: UUID?,
        parentTitle: String,
        inheritedContext: [ChatMessage],
        inheritedLedgerAnchor: String?,
        messages: [ChatMessage] = [],
        isStreaming: Bool = false,
        statusNote: String? = nil
    ) {
        self.id = id
        self.parentSessionID = parentSessionID
        self.parentTitle = parentTitle
        self.inheritedContext = inheritedContext
        self.inheritedLedgerAnchor = inheritedLedgerAnchor
        self.messages = messages
        self.isStreaming = isStreaming
        self.statusNote = statusNote
    }
}

struct WorkspaceError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum ConversationMode: String, CaseIterable, Codable, Sendable {
    case standard = "對話"
    case search = "搜尋網頁"
    case image = "生成圖片"
}

enum ChatRole: String, Codable, Sendable {
    case user
    case assistant
    case system
}

struct GeneratedOfficeFile: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let fileName: String
    let relativePath: String
    let filePath: String
    let kind: String // "pptx" | "docx" | "xlsx"
    let summary: String
    let bytes: Int
    let createdAt: Date

    var fileURL: URL {
        URL(fileURLWithPath: filePath)
    }

    init(
        id: UUID = UUID(),
        fileName: String,
        relativePath: String,
        filePath: String,
        kind: String,
        summary: String,
        bytes: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.fileName = fileName
        self.relativePath = relativePath
        self.filePath = filePath
        self.kind = kind
        self.summary = summary
        self.bytes = bytes
        self.createdAt = createdAt
    }
}

struct ChatMessage: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let role: ChatRole
    var content: String
    let createdAt: Date
    var citations: [KBCitation]
    var mediaItems: [GeneratedMediaItem]
    var generatedFiles: [GeneratedOfficeFile]?
    var toolEvents: [ToolActivityEvent]
    var modelUsed: String?
    var ttftMs: Int?
    var totalMs: Int?
    var errorText: String?
    var mode: ConversationMode?
    var attachments: [ChatAttachment]?
    var checkpointWireJSON: String?
    var completedRounds: Int?
    var canResume: Bool?
    var autoResumePending: Bool?

    init(
        id: UUID = UUID(),
        role: ChatRole,
        content: String,
        createdAt: Date = Date(),
        citations: [KBCitation] = [],
        mediaItems: [GeneratedMediaItem] = [],
        generatedFiles: [GeneratedOfficeFile]? = nil,
        toolEvents: [ToolActivityEvent] = [],
        modelUsed: String? = nil,
        ttftMs: Int? = nil,
        totalMs: Int? = nil,
        errorText: String? = nil,
        attachments: [ChatAttachment]? = nil,
        checkpointWireJSON: String? = nil,
        completedRounds: Int? = nil,
        canResume: Bool? = nil,
        autoResumePending: Bool? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.citations = citations
        self.mediaItems = mediaItems
        self.generatedFiles = generatedFiles
        self.toolEvents = toolEvents
        self.modelUsed = modelUsed
        self.ttftMs = ttftMs
        self.totalMs = totalMs
        self.errorText = errorText
        self.attachments = attachments
        self.checkpointWireJSON = checkpointWireJSON
        self.completedRounds = completedRounds
        self.canResume = canResume
        self.autoResumePending = autoResumePending
    }
}

struct ChatSession: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var messages: [ChatMessage]
    var pinned: Bool
    var memoryLedger: SessionMemoryLedger?
    var activeWorkspaceSlug: String?

    init(
        id: UUID = UUID(),
        title: String = "新對話",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        messages: [ChatMessage] = [],
        pinned: Bool = false,
        memoryLedger: SessionMemoryLedger? = nil,
        activeWorkspaceSlug: String? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
        self.pinned = pinned
        self.memoryLedger = memoryLedger
        self.activeWorkspaceSlug = activeWorkspaceSlug
    }
}

struct BuiltInSkill: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color
    let starterPrompt: String

    static let catalog: [BuiltInSkill] = [
        BuiltInSkill(
            id: "ai-browser",
            title: "發網頁讓 AI 調研",
            subtitle: "AI 用內置瀏覽器讀網頁，需登入時請您接管",
            symbol: "safari.fill",
            tint: Color(red: 0.094, green: 0.502, blue: 0.220), // Gemini Emerald
            starterPrompt: "請用內置瀏覽器開啟 https://example.com 查看頁面內容並以香港繁體總結要點。"
        ),
        BuiltInSkill(
            id: "ai-image-prompt",
            title: "AI 視覺海報生成",
            subtitle: "GPT Image 2.6 直出高清海報並儲存相簿",
            symbol: "sparkles.rectangle.stack.fill",
            tint: Color(red: 0.576, green: 0.204, blue: 0.902), // Gemini Violet
            starterPrompt: "請幫我生成一張極簡現代風格的香港財富管理發佈會直向海報。"
        ),
        BuiltInSkill(
            id: "office-hk",
            title: "香港繁體公文撰寫",
            subtitle: "嚴格採用香港繁體正字與公文格式起草方案",
            symbol: "doc.richtext.fill",
            tint: Color(red: 0.851, green: 0.188, blue: 0.145), // Gemini Coral
            starterPrompt: "請以香港繁體公文格式，草擬一份高淨值客戶財富傳承保障方案摘要。"
        ),
        BuiltInSkill(
            id: "sandbox-code",
            title: "沙盒項目寫改程式碼",
            subtitle: "以 workspace 與 apply_patch 在沙盒建立並修改程式",
            symbol: "chevron.left.forwardslash.chevron.right",
            tint: Color(red: 0.102, green: 0.451, blue: 0.910), // Gemini Blue
            starterPrompt: "請在沙盒項目工作區新建或檢查現有程式碼檔案，列出檔案結構並幫我實作或修改所需功能。"
        ),
    ]

    func geminiAccentColor(for colorScheme: ColorScheme) -> Color {
        switch id {
        case "ai-browser":
            return colorScheme == .dark
                ? Color(red: 0.506, green: 0.788, blue: 0.584) // #81C995
                : Color(red: 0.094, green: 0.502, blue: 0.220) // #188038
        case "ai-image-prompt":
            return colorScheme == .dark
                ? Color(red: 0.773, green: 0.541, blue: 0.976) // #C58AF9
                : Color(red: 0.576, green: 0.204, blue: 0.902) // #9334E6
        case "office-hk":
            return colorScheme == .dark
                ? Color(red: 0.949, green: 0.545, blue: 0.510) // #F28B82
                : Color(red: 0.851, green: 0.188, blue: 0.145) // #D93025
        default:
            return colorScheme == .dark
                ? Color(red: 0.541, green: 0.706, blue: 0.973)
                : Color(red: 0.102, green: 0.451, blue: 0.910)
        }
    }
}

enum WorkspacePilotReasoningEffort: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto = ""
    case off = "off"
    case low = "low"
    case medium = "medium"
    case high = "high"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自動"
        case .off: return "關閉思考"
        case .low: return "輕度思考"
        case .medium: return "均衡思考"
        case .high: return "深度思考"
        }
    }

    var subtitle: String {
        switch self {
        case .auto: return "依任務自動調整思考深度"
        case .off: return "極速直出（適合簡單問答）"
        case .low: return "快速回應一般日常問題"
        case .medium: return "兼顧速度與邏輯嚴謹度"
        case .high: return "複雜分析與多步驟推理"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "自動"
        case .off: return "關閉"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }

    static func resolve(_ raw: String) -> WorkspacePilotReasoningEffort {
        WorkspacePilotReasoningEffort(rawValue: raw) ?? .auto
    }
}

enum RelayModelCatalog {
    struct ModelMetadata: Sendable {
        let id: String
        let categoryTitle: String
        let subtitle: String
        let shortName: String
        let displayName: String
        let isDeepSeek: Bool
    }

    static let curatedChatModels: [String] = [
        "gpt-6.3-astra",
        "gpt-6.2-sol",
        "deepseek-flash",
    ]

    static let preferredChatModels: [String] = curatedChatModels

    static let preferredImageModels: [String] = [
        "gpt-image-2.6-sunburst",
        "gpt-image-2.6-flare",
    ]

    static func availableCuratedModels(deepSeekEnabled: Bool) -> [String] {
        deepSeekEnabled ? curatedChatModels : curatedChatModels.filter { !isDeepSeekModel($0) }
    }

    static func isDeepSeekModel(_ id: String) -> Bool {
        id.lowercased().hasPrefix("deepseek")
    }

    static func endpoint(for modelID: String) -> (baseURL: String, apiKey: String, isDeepSeek: Bool) {
        if isDeepSeekModel(modelID) {
            return (GeneratedRelayConfig.deepSeekBaseURL, GeneratedRelayConfig.deepSeekAPIKey, true)
        }
        return (GeneratedRelayConfig.baseURL, GeneratedRelayConfig.apiKey, false)
    }

    static func metadata(for id: String) -> ModelMetadata {
        switch id.lowercased() {
        case "gpt-6.3-astra":
            return ModelMetadata(
                id: id,
                categoryTitle: "旗艦全能協作",
                subtitle: "6.3 Astra · 預設",
                shortName: "6.3 Astra",
                displayName: "GPT 6.3 Astra",
                isDeepSeek: false
            )
        case "gpt-6.2-sol":
            return ModelMetadata(
                id: id,
                categoryTitle: "深入分析與複雜任務",
                subtitle: "6.2 Sol",
                shortName: "6.2 Sol",
                displayName: "GPT 6.2 Sol",
                isDeepSeek: false
            )
        case "deepseek-flash":
            return ModelMetadata(
                id: id,
                categoryTitle: "極速推理對話",
                subtitle: "DeepSeek Flash · 新推出",
                shortName: "DeepSeek Flash",
                displayName: "DeepSeek Flash",
                isDeepSeek: true
            )
        default:
            let display = fallbackDisplayName(for: id)
            let short = fallbackShortDisplayName(for: id)
            return ModelMetadata(
                id: id,
                categoryTitle: display,
                subtitle: short,
                shortName: short,
                displayName: display,
                isDeepSeek: isDeepSeekModel(id)
            )
        }
    }

    static func displayName(for id: String) -> String {
        switch id.lowercased() {
        case "gpt-6.3-astra", "gpt-6.2-sol", "deepseek-flash":
            return metadata(for: id).displayName
        default:
            return fallbackDisplayName(for: id)
        }
    }

    /// Compact label for Gemini-style inline composer model picker pill.
    /// e.g. `"gpt-6.3-astra"` -> `"6.3 Astra"`, `"deepseek-flash"` -> `"DeepSeek Flash"`, `"gpt-5.3-codex-spark"` -> `"5.3 Spark"`.
    static func shortDisplayName(for id: String) -> String {
        switch id.lowercased() {
        case "gpt-6.3-astra", "gpt-6.2-sol", "deepseek-flash":
            return metadata(for: id).shortName
        default:
            return fallbackShortDisplayName(for: id)
        }
    }

    private static func fallbackDisplayName(for id: String) -> String {
        id.split(separator: "-")
            .map { part in
                let lower = part.lowercased()
                if lower == "gpt" { return "GPT" }
                if lower == "deepseek" { return "DeepSeek" }
                return part.prefix(1).uppercased() + part.dropFirst()
            }
            .joined(separator: " ")
    }

    private static func fallbackShortDisplayName(for id: String) -> String {
        var parts = id.split(separator: "-").map(String.init)
        if let first = parts.first, first.lowercased() == "gpt", parts.count > 1 {
            parts.removeFirst()
        }
        if parts.count >= 3, parts[1].lowercased() == "codex" {
            parts.remove(at: 1)
        }
        return parts.map { part in
            let lower = part.lowercased()
            if lower == "gpt" { return "GPT" }
            if lower == "deepseek" { return "DeepSeek" }
            return part.prefix(1).uppercased() + part.dropFirst()
        }.joined(separator: " ")
    }

    static func isImageModel(_ id: String) -> Bool {
        let lower = id.lowercased()
        return lower.contains("image") || lower.hasPrefix("dall-e") || lower.contains("flux")
    }
}

extension ChatSession {
    var transcript: String {
        var lines = ["# \(title)"]
        for message in messages where message.role != .system {
            lines.append(message.role == .user ? "## 我" : "## Workspace Pilot")
            lines.append(message.content)
            for file in message.attachments ?? [] { lines.append("附件 · \(file.fileName)") }
            for source in message.citations { lines.append("[\(source.index)] \(source.title) \(source.locator)") }
            for image in message.mediaItems { lines.append("圖片 · \(image.prompt)（\(image.aspectRatio)）") }
            if let files = message.generatedFiles, !files.isEmpty {
                for f in files { lines.append("[交付檔案] \(f.fileName)（\(f.summary)）") }
            }
            if let error = message.errorText { lines.append(error) }
        }
        return lines.joined(separator: "\n\n")
    }
}
