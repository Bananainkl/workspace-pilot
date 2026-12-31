import Foundation
import JavaScriptCore

struct SandboxProjectInfo: Identifiable, Hashable, Sendable {
    var id: String { slug }
    let slug: String
    let name: String
    let fileCount: Int
    let updatedAt: Date
    let hasMemory: Bool
}

struct SandboxFileEntry: Identifiable, Hashable, Sendable {
    var id: String { relativePath }
    let relativePath: String
    let bytes: Int64
    let updatedAt: Date
}

enum SandboxWorkspaceError: LocalizedError, Sendable {
    case invalidPath(String)
    case missingFile(String)
    case fileTooLarge(String)
    case invalidPatch(String)
    case encodingError(String)
    case scriptError(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath(let msg),
             .missingFile(let msg),
             .fileTooLarge(let msg),
             .invalidPatch(let msg),
             .encodingError(let msg),
             .scriptError(let msg):
            return msg
        }
    }
}

/// Manages Codex-style sandbox project folders on iOS & iPadOS 27 under
/// `Documents/WorkspacePilot_Projects/<slug>/` with canonical path-escape guards,
/// `.workspace-pilot/PROJECT_MEMORY.md` persistence, and native `workspace_*` / `apply_patch` execution.
actor SandboxWorkspaceStore {
    static let shared = SandboxWorkspaceStore()
    static let defaultProjectSlug = "DefaultWorkspace"
    static let maxEditableFileBytes = 1_048_576
    static let maxImportFileBytes = 35_000_000
    static let rootMemoryRelativePath = "MEMORY.md"
    static let memoryRelativePath = ".workspace-pilot/PROJECT_MEMORY.md"
    static let handoffRelativePath = ".workspace-pilot/HANDOFF.md"
    static let ledgerRelativePath = ".workspace-pilot/TASK_LEDGER.md"
    static let projectMetaRelativePath = ".workspace-pilot/project.json"

    private struct ProjectMeta: Codable {
        var slug: String
        var displayName: String
        var goal: String
        var createdAt: Date
        var updatedAt: Date
    }

    private let customRootURL: URL?

    init(rootURL: URL? = nil) {
        self.customRootURL = rootURL
    }

    private func projectsRootURL() throws -> URL {
        let base: URL
        if let customRootURL {
            base = customRootURL
        } else {
            let docs = try FileManager.default.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            base = docs.appending(path: "WorkspacePilot_Projects", directoryHint: .isDirectory)
        }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.resolvingSymlinksInPath().standardizedFileURL
    }

    nonisolated static func sanitizeSlug(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultProjectSlug }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        var out = ""
        for scalar in trimmed.unicodeScalars {
            if scalar.isASCII && allowed.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else if !out.hasSuffix("-") {
                out.append("-")
            }
        }
        let clean = out.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        let hasNonASCII = trimmed.unicodeScalars.contains { !$0.isASCII }
        if clean.isEmpty || clean == "." || clean == ".." {
            return String(format: "Project-%08x", fnv1a(trimmed))
        }
        if hasNonASCII {
            let suffix = String(format: "-%06x", fnv1a(trimmed) & 0xFFFFFF)
            return String(clean.prefix(48 - suffix.count)) + suffix
        }
        return String(clean.prefix(48))
    }

    private nonisolated static func fnv1a(_ s: String) -> UInt32 {
        var hash: UInt64 = 14695981039346656037
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return UInt32(truncatingIfNeeded: hash)
    }

    func ensureProject(slug rawSlug: String, displayName: String? = nil, goal: String? = nil) throws -> URL {
        let root = try projectsRootURL()
        let slug = Self.sanitizeSlug(rawSlug)
        let dir = root.appending(path: slug, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let resolvedDir = dir.resolvingSymlinksInPath().standardizedFileURL
        guard isContained(resolvedDir, within: root) else {
            throw SandboxWorkspaceError.invalidPath("項目目錄路徑無效。")
        }

        let metaDir = resolvedDir.appending(path: ".workspace-pilot", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: metaDir, withIntermediateDirectories: true)
        for sub in ["inputs", "assets", "outputs"] {
            try FileManager.default.createDirectory(at: resolvedDir.appending(path: sub, directoryHint: .isDirectory), withIntermediateDirectories: true)
        }

        let label = (displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? displayName!.trimmingCharacters(in: .whitespacesAndNewlines)
            : (readProjectMeta(in: resolvedDir)?.displayName ?? (slug == Self.defaultProjectSlug ? "預設工作區" : slug))
        let goalText = (goal?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? goal!.trimmingCharacters(in: .whitespacesAndNewlines)
            : (readProjectMeta(in: resolvedDir)?.goal ?? "（請填寫本項目的核心目標、架構或驗收標準）")

        let metaURL = resolvedDir.appending(path: Self.projectMetaRelativePath)
        let existingMeta = readProjectMeta(in: resolvedDir)
        let hasExplicitName = (displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        let hasExplicitGoal = (goal?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        if existingMeta == nil || hasExplicitName || hasExplicitGoal {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let now = Date()
            let updated = ProjectMeta(
                slug: slug,
                displayName: label,
                goal: goalText,
                createdAt: existingMeta?.createdAt ?? now,
                updatedAt: now
            )
            if let data = try? enc.encode(updated) {
                try? data.write(to: metaURL, options: .atomic)
            }
        }

        let iso = ISO8601DateFormatter().string(from: Date())
        let rootMemURL = resolvedDir.appending(path: Self.rootMemoryRelativePath)
        let legacyMemURL = resolvedDir.appending(path: Self.memoryRelativePath)
        let defaultTemplate = """
        # 項目記憶：\(label)

        ## 1. 核心目標
        \(goalText)

        ## 2. 目前狀態（自動交接）
        - 項目已初始化（\(iso)），已預設啟用跨對話記憶共享與收尾自動交接機制。

        ## 3. 已確認事實與關鍵規範
        - （關鍵數據、檔案路徑與約束請隨進度補充）

        ## 4. 輸出規範
        - 正式交付文件統一採用香港繁體正字（PingFang HK）
        - 製作 PPT 必須先調用 `generate_image`（`1536x1024`）生成配圖至 `assets/`，預設採用 `illustrated_atlas` 主題
        """
        if !FileManager.default.fileExists(atPath: rootMemURL.path) {
            let seed = (try? String(contentsOf: legacyMemURL, encoding: .utf8)) ?? defaultTemplate
            try Data(UserMemoryStore.redactSecrets(seed).utf8).write(to: rootMemURL, options: .atomic)
        }
        if !FileManager.default.fileExists(atPath: legacyMemURL.path) {
            let seed = (try? String(contentsOf: rootMemURL, encoding: .utf8)) ?? defaultTemplate
            try Data(UserMemoryStore.redactSecrets(seed).utf8).write(to: legacyMemURL, options: .atomic)
        }

        let handoffURL = resolvedDir.appending(path: Self.handoffRelativePath)
        if !FileManager.default.fileExists(atPath: handoffURL.path) {
            let handoffTemplate = """
            # 跨對話自動交接：\(label)

            - 最近更新時間：\(iso)
            - 目前階段：已初始化

            ## 最新完成工作
            - 已自動建立標準項目結構（inputs/、assets/、outputs/、MEMORY.md、.workspace-pilot/HANDOFF.md、.workspace-pilot/TASK_LEDGER.md）。

            ## 產出與變動檔案
            - （暫無）

            ## 下一步待辦
            - 每輪包含檔案改動、生圖或文檔生成的對話結束後，系統會自動更新本交接文件。
            """
            try Data(handoffTemplate.utf8).write(to: handoffURL, options: .atomic)
        }

        let ledgerURL = resolvedDir.appending(path: Self.ledgerRelativePath)
        if !FileManager.default.fileExists(atPath: ledgerURL.path) {
            let ledgerTemplate = """
            # 任務進度與檔案帳本：\(label)

            ## 步驟清單
            - [ ] 明確目標並檢查 inputs/ 檔案

            ## 關鍵檔案索引
            - MEMORY.md（跨對話項目總記憶）
            - .workspace-pilot/HANDOFF.md（自動交接摘要）
            - inputs/（輸入檔案）
            - assets/（AI 生成的配圖資產）
            - outputs/（最終交付檔案）
            """
            try Data(ledgerTemplate.utf8).write(to: ledgerURL, options: .atomic)
        }
        return resolvedDir
    }

    private func readProjectMeta(in projectDir: URL) -> ProjectMeta? {
        let metaURL = projectDir.appending(path: Self.projectMetaRelativePath)
        guard let data = try? Data(contentsOf: metaURL) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ProjectMeta.self, from: data)
    }

    func readMetadataText(projectSlug: String, relativePath: String) throws -> String {
        let projectDir = try ensureProject(slug: projectSlug)
        let url = projectDir.appending(path: relativePath)
        guard isContained(url.resolvingSymlinksInPath().standardizedFileURL, within: projectDir) else {
            throw SandboxWorkspaceError.invalidPath("無效的項目記憶路徑。")
        }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func saveMetadataText(projectSlug: String, relativePath: String, content: String) throws {
        let projectDir = try ensureProject(slug: projectSlug)
        let url = projectDir.appending(path: relativePath)
        let safe = UserMemoryStore.redactSecrets(content)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(safe.utf8).write(to: url, options: .atomic)
        if relativePath == Self.rootMemoryRelativePath {
            try Data(safe.utf8).write(to: projectDir.appending(path: Self.memoryRelativePath), options: .atomic)
        } else if relativePath == Self.memoryRelativePath {
            try Data(safe.utf8).write(to: projectDir.appending(path: Self.rootMemoryRelativePath), options: .atomic)
        }
    }

    func autoRecordTurnHandoff(
        projectSlug: String,
        summary: String,
        touchedFiles: [String],
        facts: [String] = [],
        nextSteps: [String] = []
    ) throws -> String {
        let projectDir = try ensureProject(slug: projectSlug)
        let label = readProjectMeta(in: projectDir)?.displayName ?? projectSlug
        let iso = ISO8601DateFormatter().string(from: Date())
        let cleanSummary = UserMemoryStore.redactSecrets(summary.trimmingCharacters(in: .whitespacesAndNewlines))
        let clippedSummary = String((cleanSummary.isEmpty ? "已完成本輪工具操作並同步狀態。" : cleanSummary).prefix(500))

        var lines = [
            "# 跨對話自動交接：\(label)",
            "",
            "- 最近更新時間：\(iso)",
            "- 最新狀態摘要：\(clippedSummary)",
            "",
            "## 產出與變動檔案",
        ]
        if touchedFiles.isEmpty {
            lines.append("- （暫無新檔案）")
        } else {
            for f in Array(Set(touchedFiles)).sorted().prefix(20) {
                lines.append("- \(f)")
            }
        }
        if !facts.isEmpty {
            lines.append("")
            lines.append("## 已確認關鍵事實")
            for fact in facts.prefix(12) {
                lines.append("- \(UserMemoryStore.redactSecrets(fact))")
            }
        }
        if !nextSteps.isEmpty {
            lines.append("")
            lines.append("## 下一步待辦")
            for st in nextSteps.prefix(8) {
                lines.append("- \(st)")
            }
        }
        let handoffText = lines.joined(separator: "\n") + "\n"
        try saveMetadataText(projectSlug: projectSlug, relativePath: Self.handoffRelativePath, content: handoffText)

        var curMem = try readMetadataText(projectSlug: projectSlug, relativePath: Self.rootMemoryRelativePath)
        let statusLine = "- 最近自動交接（\(String(iso.prefix(16)).replacingOccurrences(of: "T", with: " "))）：\(clippedSummary)"
        if let range = curMem.range(of: #"## 2\. 目前狀態（自動交接）\n[\s\S]*?(?=\n## |$)"#, options: .regularExpression) {
            curMem.replaceSubrange(range, with: "## 2. 目前狀態（自動交接）\n\(statusLine)\n")
        } else {
            curMem = curMem.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n## 2. 目前狀態（自動交接）\n\(statusLine)\n"
        }
        try saveMetadataText(projectSlug: projectSlug, relativePath: Self.rootMemoryRelativePath, content: curMem)
        return handoffText
    }

    func listProjects() throws -> [SandboxProjectInfo] {
        _ = try ensureProject(slug: Self.defaultProjectSlug, displayName: "預設工作區")
        let root = try projectsRootURL()
        let items = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        var projects: [SandboxProjectInfo] = []
        for url in items {
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard vals?.isDirectory == true else { continue }
            let slug = url.lastPathComponent
            let files = (try? listFiles(projectSlug: slug)) ?? []
            let memExists = FileManager.default.fileExists(atPath: url.appending(path: Self.rootMemoryRelativePath).path) ||
                FileManager.default.fileExists(atPath: url.appending(path: Self.memoryRelativePath).path)
            let metaName = readProjectMeta(in: url)?.displayName
            let name = (metaName?.isEmpty == false) ? metaName! : (slug == Self.defaultProjectSlug ? "預設工作區" : slug)
            projects.append(SandboxProjectInfo(
                slug: slug,
                name: name,
                fileCount: files.count,
                updatedAt: vals?.contentModificationDate ?? Date(),
                hasMemory: memExists
            ))
        }
        return projects.sorted { lhs, rhs in
            if lhs.slug == Self.defaultProjectSlug && rhs.slug != Self.defaultProjectSlug { return true }
            if rhs.slug == Self.defaultProjectSlug && lhs.slug != Self.defaultProjectSlug { return false }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    func listFiles(projectSlug: String, includeHiddenMetadata: Bool = false) throws -> [SandboxFileEntry] {
        let projectDir = try ensureProject(slug: projectSlug)
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: projectDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        ) else {
            return []
        }
        var results: [SandboxFileEntry] = []
        let basePath = projectDir.path.hasSuffix("/") ? projectDir.path : projectDir.path + "/"
        while let obj = enumerator.nextObject() as? URL {
            let resolvedObj = obj.resolvingSymlinksInPath().standardizedFileURL
            let vals = try? obj.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            if vals?.isSymbolicLink == true { continue }
            let name = obj.lastPathComponent
            if name == ".DS_Store" { continue }
            if !includeHiddenMetadata && (name == ".workspace-pilot" || obj.path.contains("/.workspace-pilot/")) {
                if obj.hasDirectoryPath { enumerator.skipDescendants() }
                continue
            }
            guard vals?.isRegularFile == true else { continue }
            let rawPath = resolvedObj.path
            guard rawPath.hasPrefix(basePath) else { continue }
            let rel = String(rawPath.dropFirst(basePath.count))
            results.append(SandboxFileEntry(
                relativePath: rel,
                bytes: Int64(vals?.fileSize ?? 0),
                updatedAt: vals?.contentModificationDate ?? Date()
            ))
        }
        return results.sorted { $0.relativePath < $1.relativePath }
    }

    func resolveFileURL(projectSlug: String, relativePath rawPath: String, mustExist: Bool) throws -> URL {
        let cleaned = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !cleaned.isEmpty,
              !cleaned.hasPrefix("/"),
              !cleaned.contains("\0") else {
            throw SandboxWorkspaceError.invalidPath("請使用工作區內的相對路徑，不可使用絕對路徑或空白路徑：\(rawPath)")
        }
        let segments = cleaned.split(separator: "/").map(String.init)
        guard !segments.isEmpty, !segments.contains(".."), !segments.contains(".") else {
            throw SandboxWorkspaceError.invalidPath("路徑不可越過項目邊界：\(rawPath)")
        }

        let projectDir = try ensureProject(slug: projectSlug)
        let target = projectDir.appending(path: segments.joined(separator: "/"))
        if FileManager.default.fileExists(atPath: target.path) {
            let resolved = target.resolvingSymlinksInPath().standardizedFileURL
            guard isContained(resolved, within: projectDir) else {
                throw SandboxWorkspaceError.invalidPath("拒絕訪問項目目錄以外的符號連結：\(rawPath)")
            }
            return resolved
        }
        if mustExist {
            throw SandboxWorkspaceError.missingFile("找不到工作區檔案：\(rawPath)")
        }

        var parent = target.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: parent.path) && parent.path != projectDir.path {
            parent = parent.deletingLastPathComponent()
        }
        let resolvedParent = parent.resolvingSymlinksInPath().standardizedFileURL
        guard isContained(resolvedParent, within: projectDir) || resolvedParent == projectDir else {
            throw SandboxWorkspaceError.invalidPath("目標路徑超出工作區目錄範圍：\(rawPath)")
        }
        return target
    }

    func readFileWithLineNumbers(
        projectSlug: String,
        relativePath: String,
        startLine: Int = 1,
        maxLines: Int = 220
    ) throws -> String {
        let url = try resolveFileURL(projectSlug: projectSlug, relativePath: relativePath, mustExist: true)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard fileSize <= Self.maxEditableFileBytes else {
            throw SandboxWorkspaceError.fileTooLarge("檔案過大（\(fileSize) 位元組），超出 1 MB 編輯上限。")
        }
        let data = try Data(contentsOf: url)
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw SandboxWorkspaceError.encodingError("無法將檔案解讀為純文字／程式碼（可能為二進位檔案）：\(relativePath)")
        }

        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let sLine = max(1, startLine)
        let cap = min(400, max(1, maxLines))
        guard sLine <= max(1, lines.count) else {
            return "File: \(relativePath) (總行數 \(lines.count)，起始行 \(sLine) 超出範圍)"
        }
        let endIdx = min(lines.count, (sLine - 1) + cap)
        var numbered: [String] = []
        for idx in (sLine - 1)..<endIdx {
            numbered.append("\(idx + 1): \(lines[idx])")
        }
        let hasMore = endIdx < lines.count
        return "File: \(relativePath) | Lines \(sLine)-\(endIdx) of \(lines.count) | HasMore: \(hasMore)\n\n" + numbered.joined(separator: "\n")
    }

    func writeTextFile(projectSlug: String, relativePath: String, content: String) throws -> String {
        let data = Data(content.utf8)
        guard data.count <= Self.maxEditableFileBytes else {
            throw SandboxWorkspaceError.fileTooLarge("寫入內容過大（超出 1 MB 上限）。")
        }
        let url = try resolveFileURL(projectSlug: projectSlug, relativePath: relativePath, mustExist: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        let lineCount = content.isEmpty ? 0 : content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").count
        return "已寫入 `\(relativePath)`（\(data.count) 位元組，\(lineCount) 行）。"
    }

    func deleteFile(projectSlug: String, relativePath: String) throws {
        let url = try resolveFileURL(projectSlug: projectSlug, relativePath: relativePath, mustExist: true)
        try FileManager.default.removeItem(at: url)
    }

    func importExternalFiles(urls: [URL], into projectSlug: String) throws -> [String] {
        _ = try ensureProject(slug: projectSlug)
        var imported: [String] = []
        for source in urls {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let info = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard source.isFileURL, info.isRegularFile == true,
                  let size = info.fileSize else {
                continue
            }
            guard size <= Self.maxImportFileBytes else {
                throw SandboxWorkspaceError.fileTooLarge("匯入檔案超過 35 MB 上限：\(source.lastPathComponent)")
            }
            let safeName = source.lastPathComponent.replacingOccurrences(of: "/", with: "_")
            let rel = "inputs/\(safeName)"
            let dest = try resolveFileURL(projectSlug: projectSlug, relativePath: rel, mustExist: false)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Data(contentsOf: source, options: .mappedIfSafe)
            try data.write(to: dest, options: .atomic)
            imported.append(rel)
        }
        return imported
    }

    // MARK: - Codex `apply_patch` Executor

    func applyPatch(projectSlug: String, patchText: String) throws -> String {
        let ops = try parsePatch(patchText)
        enum StagedAction {
            case write(URL, String, String)
            case delete(URL, String)
            case move(URL, URL, String, String)
        }
        var virtualFiles: [String: (url: URL, text: String?)] = [:]
        var staged: [StagedAction] = []

        for op in ops {
            switch op {
            case .add(let path, let content):
                let dest = try resolveFileURL(projectSlug: projectSlug, relativePath: path, mustExist: false)
                let normalized = (content.isEmpty || content.hasSuffix("\n")) ? content : content + "\n"
                guard normalized.utf8.count <= Self.maxEditableFileBytes else {
                    throw SandboxWorkspaceError.fileTooLarge("新增檔案過大：\(path)")
                }
                let linesCount = max(0, normalized.components(separatedBy: "\n").count - 1)
                virtualFiles[dest.path] = (dest, normalized)
                staged.append(.write(dest, normalized, "A \(path) (+\(linesCount))"))

            case .delete(let path):
                let target = try resolveFileURL(projectSlug: projectSlug, relativePath: path, mustExist: true)
                virtualFiles[target.path] = (target, nil)
                staged.append(.delete(target, "D \(path)"))

            case .update(let path, let moveTo, let hunks):
                let src = try resolveFileURL(projectSlug: projectSlug, relativePath: path, mustExist: true)
                let original: String
                if let cached = virtualFiles[src.path] {
                    guard let cachedText = cached.text else {
                        throw SandboxWorkspaceError.missingFile("檔案已被同一補丁刪除：\(path)")
                    }
                    original = cachedText
                } else {
                    let data = try Data(contentsOf: src)
                    guard data.count <= Self.maxEditableFileBytes else {
                        throw SandboxWorkspaceError.fileTooLarge("檔案過大，無法補丁：\(path)")
                    }
                    guard !data.contains(0), let decoded = String(data: data, encoding: .utf8) else {
                        throw SandboxWorkspaceError.encodingError("無法將檔案解讀為 UTF-8 文字：\(path)")
                    }
                    original = decoded
                }
                let applied = hunks.isEmpty
                    ? (content: original, added: 0, removed: 0)
                    : try applyHunks(original: original, hunks: hunks)
                if let moveTo {
                    let dest = try resolveFileURL(projectSlug: projectSlug, relativePath: moveTo, mustExist: false)
                    virtualFiles[src.path] = (src, nil)
                    virtualFiles[dest.path] = (dest, applied.content)
                    staged.append(.move(src, dest, applied.content, "M \(path) -> \(moveTo) (+\(applied.added)/-\(applied.removed))"))
                } else {
                    virtualFiles[src.path] = (src, applied.content)
                    staged.append(.write(src, applied.content, "U \(path) (+\(applied.added)/-\(applied.removed))"))
                }
            }
        }

        var summary: [String] = []
        for action in staged {
            switch action {
            case .write(let dest, let text, let label):
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: dest, options: .atomic)
                summary.append(label)
            case .delete(let target, let label):
                try FileManager.default.removeItem(at: target)
                summary.append(label)
            case .move(let src, let dest, let text, let label):
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: dest, options: .atomic)
                if src != dest {
                    try? FileManager.default.removeItem(at: src)
                }
                summary.append(label)
            }
        }
        return "成功套用 \(summary.count) 項檔案改動：\n" + summary.joined(separator: "\n")
    }

    func renderWorkspaceAnchor(projectSlug: String) -> String? {
        guard let projectDir = try? ensureProject(slug: projectSlug),
              let files = try? listFiles(projectSlug: projectSlug) else {
            return nil
        }
        let rootMemURL = projectDir.appending(path: Self.rootMemoryRelativePath)
        let legacyMemURL = projectDir.appending(path: Self.memoryRelativePath)
        let handoffURL = projectDir.appending(path: Self.handoffRelativePath)
        let memoryText = ((try? String(contentsOf: rootMemURL, encoding: .utf8))
            ?? (try? String(contentsOf: legacyMemURL, encoding: .utf8))
            ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let handoffText = ((try? String(contentsOf: handoffURL, encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if files.isEmpty && projectSlug == Self.defaultProjectSlug && memoryText.contains("（請填寫本項目的核心目標") {
            return nil
        }
        var parts = ["<workspace-pilot-workspace-anchor project=\"\(projectSlug)\">"]
        if !memoryText.isEmpty {
            parts.append("## 項目總記憶 (MEMORY.md)\n" + String(memoryText.prefix(1800)))
        }
        if !handoffText.isEmpty {
            parts.append("## 最新跨對話交接 (.workspace-pilot/HANDOFF.md)\n" + String(handoffText.prefix(1400)))
        }
        if !files.isEmpty {
            let listing = files.prefix(40).map { entry in
                let sz = entry.bytes >= 1024
                    ? String(format: "%.1f KB", Double(entry.bytes) / 1024.0)
                    : "\(entry.bytes) B"
                return "- \(entry.relativePath) (\(sz))"
            }.joined(separator: "\n")
            parts.append("## 沙盒項目檔案清單（\(files.count) 份）\n\(listing)")
        }
        parts.append("可用 `workspace_list`、`workspace_read`、`workspace_write`、`apply_patch`、`workspace_eval_js`、`project_create_or_switch`、`project_handoff_update`、`office_create_pptx`、`office_create_docx` 及 `office_create_xlsx` 處理本項目。")
        parts.append("</workspace-pilot-workspace-anchor>")
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Sandboxed JavaScriptCore Execution

    private static let maxScriptOutputChars = 24_000
    private static let jsExecutionGate = AsyncConcurrencyLimiter(maxConcurrent: 2)

    /// Inserts `__wpTick()` checkpoints into loop headers and function bodies while skipping
    /// comments, strings, template literals, and regex literals so runaway scripts stop promptly
    /// on the worker thread instead of leaking 100% CPU or growing memory after timeout.
    nonisolated static func instrumentJavaScriptForWatchdog(_ source: String) -> String {
        let chars = Array(source)
        let n = chars.count
        var i = 0
        var out = String()
        out.reserveCapacity(n + 256)
        var lastSig: Character? = nil
        var lastWord = ""
        var braceStack: [Int] = [] // 0 = generic block, 1 = function/do/loop body pending tick, 2 = template expr

        func isIdentStart(_ c: Character) -> Bool {
            c.isLetter || c == "_" || c == "$"
        }
        func isIdentPart(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "_" || c == "$"
        }
        func regexCanFollow() -> Bool {
            guard let prev = lastSig else { return true }
            if "([,{;:?=!&|+-*%^~<>".contains(prev) { return true }
            return ["return", "case", "throw", "typeof", "void", "delete", "in", "of", "new", "yield", "await"].contains(lastWord)
        }
        func skipBalancedParens(from start: Int) -> Int? {
            guard start < n, chars[start] == "(" else { return nil }
            var depth = 0
            var j = start
            while j < n {
                let c = chars[j]
                if c == "/" && j + 1 < n && chars[j + 1] == "/" {
                    j += 2
                    while j < n && chars[j] != "\n" { j += 1 }
                    continue
                }
                if c == "/" && j + 1 < n && chars[j + 1] == "*" {
                    j += 2
                    while j + 1 < n && !(chars[j] == "*" && chars[j + 1] == "/") { j += 1 }
                    j = min(n, j + 2)
                    continue
                }
                if c == "'" || c == "\"" || c == "`" {
                    let quote = c
                    j += 1
                    while j < n {
                        if chars[j] == "\\" { j += 2; continue }
                        if chars[j] == quote { j += 1; break }
                        j += 1
                    }
                    continue
                }
                if c == "(" { depth += 1 }
                else if c == ")" {
                    depth -= 1
                    if depth == 0 { return j }
                }
                j += 1
            }
            return nil
        }
        func splitForClauses(_ inner: String) -> (String, String, String)? {
            let ic = Array(inner)
            var paren = 0, brace = 0, bracket = 0
            var semis: [Int] = []
            var j = 0
            while j < ic.count {
                let c = ic[j]
                if c == "'" || c == "\"" || c == "`" {
                    let q = c; j += 1
                    while j < ic.count {
                        if ic[j] == "\\" { j += 2; continue }
                        if ic[j] == q { j += 1; break }
                        j += 1
                    }
                    continue
                }
                if c == "/" && j + 1 < ic.count && ic[j + 1] == "/" {
                    j += 2; while j < ic.count && ic[j] != "\n" { j += 1 }; continue
                }
                if c == "/" && j + 1 < ic.count && ic[j + 1] == "*" {
                    j += 2; while j + 1 < ic.count && !(ic[j] == "*" && ic[j + 1] == "/") { j += 1 }; j = min(ic.count, j + 2); continue
                }
                if c == "(" { paren += 1 }
                else if c == ")" { paren = max(0, paren - 1) }
                else if c == "[" { bracket += 1 }
                else if c == "]" { bracket = max(0, bracket - 1) }
                else if c == "{" { brace += 1 }
                else if c == "}" { brace = max(0, brace - 1) }
                else if c == ";" && paren == 0 && brace == 0 && bracket == 0 {
                    semis.append(j)
                    if semis.count == 2 {
                        let a = String(ic[0..<semis[0]])
                        let b = String(ic[(semis[0] + 1)..<semis[1]])
                        let cPart = String(ic[(semis[1] + 1)..<ic.count])
                        return (a, b, cPart)
                    }
                }
                j += 1
            }
            return nil
        }

        while i < n {
            let c = chars[i]
            // Line comment
            if c == "/" && i + 1 < n && chars[i + 1] == "/" {
                while i < n && chars[i] != "\n" { out.append(chars[i]); i += 1 }
                continue
            }
            // Block comment
            if c == "/" && i + 1 < n && chars[i + 1] == "*" {
                out.append("/*"); i += 2
                while i < n {
                    if chars[i] == "*" && i + 1 < n && chars[i + 1] == "/" {
                        out.append("*/"); i += 2; break
                    }
                    out.append(chars[i]); i += 1
                }
                continue
            }
            // Strings
            if c == "'" || c == "\"" {
                let q = c
                out.append(c); i += 1
                while i < n {
                    if chars[i] == "\\" && i + 1 < n {
                        out.append(chars[i]); out.append(chars[i + 1]); i += 2; continue
                    }
                    out.append(chars[i])
                    if chars[i] == q { i += 1; break }
                    i += 1
                }
                lastSig = q; lastWord = ""
                continue
            }
            // Template literal
            if c == "`" {
                out.append(c); i += 1
                while i < n {
                    if chars[i] == "\\" && i + 1 < n {
                        out.append(chars[i]); out.append(chars[i + 1]); i += 2; continue
                    }
                    if chars[i] == "$" && i + 1 < n && chars[i + 1] == "{" {
                        out.append("${"); i += 2
                        braceStack.append(2)
                        lastSig = "{"; lastWord = ""
                        break
                    }
                    out.append(chars[i])
                    if chars[i] == "`" { i += 1; lastSig = "`"; lastWord = ""; break }
                    i += 1
                }
                continue
            }
            // Resume template literal after closing `}` of `${...}`
            if c == "}" && braceStack.last == 2 {
                braceStack.removeLast()
                out.append("}"); i += 1
                while i < n {
                    if chars[i] == "\\" && i + 1 < n {
                        out.append(chars[i]); out.append(chars[i + 1]); i += 2; continue
                    }
                    if chars[i] == "$" && i + 1 < n && chars[i + 1] == "{" {
                        out.append("${"); i += 2
                        braceStack.append(2)
                        lastSig = "{"; lastWord = ""
                        break
                    }
                    out.append(chars[i])
                    if chars[i] == "`" { i += 1; lastSig = "`"; lastWord = ""; break }
                    i += 1
                }
                continue
            }
            // Regex literal
            if c == "/" && regexCanFollow() {
                out.append(c); i += 1
                var inClass = false
                while i < n {
                    if chars[i] == "\\" && i + 1 < n {
                        out.append(chars[i]); out.append(chars[i + 1]); i += 2; continue
                    }
                    if chars[i] == "[" { inClass = true }
                    else if chars[i] == "]" { inClass = false }
                    out.append(chars[i])
                    if chars[i] == "/" && !inClass { i += 1; break }
                    if chars[i] == "\n" { i += 1; break }
                    i += 1
                }
                while i < n && chars[i].isLetter { out.append(chars[i]); i += 1 }
                lastSig = "/"; lastWord = ""
                continue
            }
            // Identifiers & keywords
            if isIdentStart(c) {
                let start = i
                while i < n && isIdentPart(chars[i]) { i += 1 }
                let word = String(chars[start..<i])
                if word == "while" {
                    var k = i
                    while k < n && chars[k].isWhitespace { k += 1 }
                    if k < n && chars[k] == "(", let closeIdx = skipBalancedParens(from: k) {
                        let cond = String(chars[(k + 1)..<closeIdx])
                        out.append("while ((__wpTick(), (\(cond))))")
                        i = closeIdx + 1
                        lastSig = ")"; lastWord = ""
                        continue
                    }
                } else if word == "for" {
                    var k = i
                    while k < n && chars[k].isWhitespace { k += 1 }
                    if k < n && chars[k] == "(", let closeIdx = skipBalancedParens(from: k) {
                        let inner = String(chars[(k + 1)..<closeIdx])
                        if let (initPart, condPart, stepPart) = splitForClauses(inner) {
                            let safeCond = condPart.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "__wpTick()"
                                : "(__wpTick(), (\(condPart)))"
                            out.append("for (\(initPart); \(safeCond); \(stepPart))")
                            i = closeIdx + 1
                            lastSig = ")"; lastWord = ""
                            continue
                        }
                    }
                } else if word == "do" {
                    var k = i
                    while k < n && chars[k].isWhitespace { k += 1 }
                    if k < n && chars[k] == "{" {
                        out.append("do { __wpTick();")
                        braceStack.append(0)
                        i = k + 1
                        lastSig = "{"; lastWord = ""
                        continue
                    }
                } else if word == "function" {
                    out.append(word)
                    var k = i
                    while k < n && chars[k].isWhitespace { k += 1 }
                    if k < n && chars[k] == "*" { k += 1; while k < n && chars[k].isWhitespace { k += 1 } }
                    if k < n && isIdentStart(chars[k]) {
                        while k < n && isIdentPart(chars[k]) { k += 1 }
                        while k < n && chars[k].isWhitespace { k += 1 }
                    }
                    if k < n && chars[k] == "(", let closeIdx = skipBalancedParens(from: k) {
                        var b = closeIdx + 1
                        while b < n && chars[b].isWhitespace { b += 1 }
                        if b < n && chars[b] == "{" {
                            out.append(contentsOf: chars[i...b])
                            out.append(" __wpTick();")
                            braceStack.append(0)
                            i = b + 1
                            lastSig = "{"; lastWord = ""
                            continue
                        }
                    }
                    lastSig = word.last; lastWord = word
                    continue
                }
                out.append(word)
                lastSig = word.last; lastWord = word
                continue
            }
            if c == "=" && i + 1 < n && chars[i + 1] == ">" {
                out.append("=>"); i += 2
                var k = i
                while k < n && chars[k].isWhitespace { k += 1 }
                if k < n && chars[k] == "{" {
                    out.append(contentsOf: chars[i...k])
                    out.append(" __wpTick();")
                    braceStack.append(0)
                    i = k + 1
                    lastSig = "{"; lastWord = ""
                } else {
                    lastSig = ">"; lastWord = ""
                }
                continue
            }
            if c == "{" {
                braceStack.append(0)
            } else if c == "}" && !braceStack.isEmpty {
                braceStack.removeLast()
            }
            out.append(c)
            if !c.isWhitespace { lastSig = c; lastWord = "" }
            i += 1
        }
        return out
    }

    /// Evaluates JavaScript in an isolated `JavaScriptCore` context with read-only access
    /// to files inside the active sandbox project folder (`readFile(relPath)`, `listFiles()`),
    /// captured `console.log/warn/error`, cooperative loop/recursion watchdog ticks, and a hard deadline.
    func evalJavaScript(projectSlug: String, code: String, timeoutSeconds: Double = 5.0) async throws -> String {
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            throw SandboxWorkspaceError.scriptError("腳本內容不可為空。")
        }
        let projectDir = try ensureProject(slug: projectSlug).resolvingSymlinksInPath().standardizedFileURL
        let fileSnapshot = (try? listFiles(projectSlug: projectSlug))?.map(\.relativePath) ?? []
        let clampedTimeout = max(0.2, min(15.0, timeoutSeconds))
        let rootPath = projectDir.path
        let instrumentedCode = Self.instrumentJavaScriptForWatchdog(trimmedCode)

        await Self.jsExecutionGate.acquire()
        let control = JSCancelFlag()
        return try await withTaskCancellationHandler {
            do {
                let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                    final class ResumeLatch: @unchecked Sendable {
                        private let lock = NSLock()
                        private var resumed = false
                        private let cont: CheckedContinuation<String, Error>
                        init(_ cont: CheckedContinuation<String, Error>) { self.cont = cont }
                        func resume(with result: Result<String, Error>) {
                            lock.lock()
                            let shouldResume = !resumed
                            resumed = true
                            lock.unlock()
                            if shouldResume { cont.resume(with: result) }
                        }
                    }
                    let latch = ResumeLatch(continuation)
                    let deadline = CFAbsoluteTimeGetCurrent() + clampedTimeout
                    let queue = DispatchQueue(label: "com.workspacepilot.js-sandbox", qos: .userInitiated)
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + clampedTimeout + 0.05) {
                        control.cancel()
                        latch.resume(with: .failure(SandboxWorkspaceError.scriptError(
                            "JavaScript 沙盒執行逾時（超過 \(String(format: "%.1f", clampedTimeout)) 秒）。"
                        )))
                    }
                    queue.async {
                        if control.isCancelled {
                            latch.resume(with: .failure(SandboxWorkspaceError.scriptError("JavaScript 沙盒執行已取消。")))
                            return
                        }
                        guard let ctx = JSContext() else {
                            latch.resume(with: .failure(SandboxWorkspaceError.scriptError("無法建立 JavaScript 執行環境。")))
                            return
                        }
                        weak let weakCtx = ctx
                        var logs: [String] = []
                        var totalLogChars = 0
                        var jsError: String?
                        var tickCount = 0

                        func appendLog(_ prefix: String, args: [JSValue]) {
                            guard totalLogChars < Self.maxScriptOutputChars else { return }
                            let joined = args.map { $0.toString() ?? "undefined" }.joined(separator: " ")
                            let line = prefix.isEmpty ? joined : "\(prefix): \(joined)"
                            logs.append(line)
                            totalLogChars += line.count + 1
                        }

                        ctx.exceptionHandler = { _, exc in
                            jsError = exc?.toString() ?? "Unknown JavaScript error"
                        }

                        let tickBlock: @convention(block) () -> Bool = {
                            tickCount &+= 1
                            if control.isCancelled || (tickCount & 0xFF) == 0 || tickCount <= 4 {
                                if control.isCancelled || CFAbsoluteTimeGetCurrent() > deadline {
                                    if let activeCtx = JSContext.current() ?? weakCtx {
                                        activeCtx.exception = JSValue(newErrorFromMessage: "__BLA_JS_TIMEOUT__", in: activeCtx)
                                    }
                                    return false
                                }
                            }
                            return true
                        }
                        ctx.setObject(tickBlock, forKeyedSubscript: "__wpTick" as NSString)

                        let consoleLog: @convention(block) () -> Void = {
                            let args = (JSContext.currentArguments() as? [JSValue]) ?? []
                            appendLog("", args: args)
                        }
                        let consoleWarn: @convention(block) () -> Void = {
                            let args = (JSContext.currentArguments() as? [JSValue]) ?? []
                            appendLog("[WARN]", args: args)
                        }
                        let consoleError: @convention(block) () -> Void = {
                            let args = (JSContext.currentArguments() as? [JSValue]) ?? []
                            appendLog("[ERROR]", args: args)
                        }
                        if let console = JSValue(newObjectIn: ctx) {
                            console.setObject(consoleLog, forKeyedSubscript: "log" as NSString)
                            console.setObject(consoleWarn, forKeyedSubscript: "warn" as NSString)
                            console.setObject(consoleError, forKeyedSubscript: "error" as NSString)
                            ctx.setObject(console, forKeyedSubscript: "console" as NSString)
                        }

                        let listFilesBlock: @convention(block) () -> [String] = {
                            fileSnapshot
                        }
                        let readFileBlock: @convention(block) (String) -> String? = { rawRel in
                            let activeCtx = JSContext.current() ?? weakCtx
                            let cleaned = rawRel.trimmingCharacters(in: .whitespacesAndNewlines)
                                .replacingOccurrences(of: "\\", with: "/")
                            guard !cleaned.isEmpty, !cleaned.hasPrefix("/"), !cleaned.contains("\0") else {
                                if let activeCtx { activeCtx.exception = JSValue(newErrorFromMessage: "拒絕存取工作區以外的絕對或空白路徑：\(rawRel)", in: activeCtx) }
                                return nil
                            }
                            let segments = cleaned.split(separator: "/").map(String.init)
                            guard !segments.isEmpty, !segments.contains(".."), !segments.contains(".") else {
                                if let activeCtx { activeCtx.exception = JSValue(newErrorFromMessage: "拒絕路徑穿越：\(rawRel)", in: activeCtx) }
                                return nil
                            }
                            let baseURL = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL
                            let candidate = baseURL.appending(path: segments.joined(separator: "/"))
                            guard FileManager.default.fileExists(atPath: candidate.path) else {
                                if let activeCtx { activeCtx.exception = JSValue(newErrorFromMessage: "找不到沙盒檔案：\(rawRel)", in: activeCtx) }
                                return nil
                            }
                            let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
                            let prefix = baseURL.path.hasSuffix("/") ? baseURL.path : baseURL.path + "/"
                            guard resolved.path.hasPrefix(prefix) else {
                                if let activeCtx { activeCtx.exception = JSValue(newErrorFromMessage: "拒絕存取指向項目外的符號連結：\(rawRel)", in: activeCtx) }
                                return nil
                            }
                            guard let data = try? Data(contentsOf: resolved),
                                  data.count <= Self.maxEditableFileBytes,
                                  let text = String(data: data, encoding: .utf8) else {
                                if let activeCtx { activeCtx.exception = JSValue(newErrorFromMessage: "無法以 UTF-8 讀取檔案（可能過大或非文字檔）：\(rawRel)", in: activeCtx) }
                                return nil
                            }
                            return text
                        }
                        ctx.setObject(listFilesBlock, forKeyedSubscript: "listFiles" as NSString)
                        ctx.setObject(readFileBlock, forKeyedSubscript: "readFile" as NSString)

                        let value = ctx.evaluateScript(instrumentedCode)
                        if let jsError {
                            if jsError.contains("__BLA_JS_TIMEOUT__") {
                                latch.resume(with: .failure(SandboxWorkspaceError.scriptError(
                                    "JavaScript 沙盒執行逾時（超過 \(String(format: "%.1f", clampedTimeout)) 秒）。"
                                )))
                            } else {
                                let prefix = logs.isEmpty ? "" : logs.joined(separator: "\n") + "\n"
                                latch.resume(with: .failure(SandboxWorkspaceError.scriptError("\(prefix)JavaScript 執行錯誤：\(jsError)")))
                            }
                        } else {
                            var parts: [String] = []
                            if !logs.isEmpty { parts.append(logs.joined(separator: "\n")) }
                            if let value, !value.isUndefined { parts.append("Result: \(value.toString() ?? "null")") }
                            var combined = parts.isEmpty ? "(已執行完成，無輸出)" : parts.joined(separator: "\n")
                            if combined.count > Self.maxScriptOutputChars {
                                combined = String(combined.prefix(Self.maxScriptOutputChars)) + "\n…（輸出已截斷至 \(Self.maxScriptOutputChars) 字）"
                            }
                            latch.resume(with: .success(combined))
                        }
                    }
                }
                await Self.jsExecutionGate.release()
                return result
            } catch {
                await Self.jsExecutionGate.release()
                throw error
            }
        } onCancel: {
            control.cancel()
        }
    }

    // MARK: - Private Helpers

    private enum PatchOp {
        case update(path: String, moveTo: String?, hunks: [PatchHunk])
        case add(path: String, content: String)
        case delete(path: String)
    }

    private struct PatchHunk {
        let header: String
        let lines: [String]
    }

    private func parsePatch(_ rawText: String) throws -> [PatchOp] {
        let lines = rawText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let beginIdx = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "*** Begin Patch" }),
              let endIdx = lines.dropFirst(beginIdx + 1).firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "*** End Patch" }) else {
            throw SandboxWorkspaceError.invalidPatch("補丁必須以 `*** Begin Patch` 開頭並以 `*** End Patch` 結束。")
        }

        var ops: [PatchOp] = []
        var i = beginIdx + 1
        while i < endIdx {
            let line = lines[i]
            if line.hasPrefix("*** Update File: ") {
                let path = String(line.dropFirst("*** Update File: ".count)).trimmingCharacters(in: .whitespaces)
                i += 1
                var moveTo: String?
                if i < endIdx && lines[i].hasPrefix("*** Move to: ") {
                    moveTo = String(lines[i].dropFirst("*** Move to: ".count)).trimmingCharacters(in: .whitespaces)
                    i += 1
                }
                var hunks: [PatchHunk] = []
                var currentHeader = "@@"
                var currentLines: [String] = []
                while i < endIdx && !lines[i].hasPrefix("*** ") {
                    let cur = lines[i]
                    if cur.hasPrefix("@@") {
                        if !currentLines.isEmpty {
                            hunks.append(PatchHunk(header: currentHeader, lines: currentLines))
                            currentLines = []
                        }
                        currentHeader = cur
                    } else if cur.hasPrefix(" ") || cur.hasPrefix("+") || cur.hasPrefix("-") {
                        currentLines.append(cur)
                    } else if cur == "*** End of File" {
                        // Optional EOF marker.
                    } else if cur.isEmpty && !currentLines.isEmpty {
                        currentLines.append(" ")
                    }
                    i += 1
                }
                if !currentLines.isEmpty {
                    hunks.append(PatchHunk(header: currentHeader, lines: currentLines))
                }
                ops.append(.update(path: path, moveTo: moveTo, hunks: hunks))
                continue
            }
            if line.hasPrefix("*** Add File: ") {
                let path = String(line.dropFirst("*** Add File: ".count)).trimmingCharacters(in: .whitespaces)
                i += 1
                var body: [String] = []
                while i < endIdx && !lines[i].hasPrefix("*** ") {
                    let cur = lines[i]
                    body.append(cur.hasPrefix("+") ? String(cur.dropFirst()) : cur)
                    i += 1
                }
                ops.append(.add(path: path, content: body.joined(separator: "\n")))
                continue
            }
            if line.hasPrefix("*** Delete File: ") {
                let path = String(line.dropFirst("*** Delete File: ".count)).trimmingCharacters(in: .whitespaces)
                ops.append(.delete(path: path))
                i += 1
                continue
            }
            i += 1
        }
        guard !ops.isEmpty else {
            throw SandboxWorkspaceError.invalidPatch("補丁未包含任何檔案操作。")
        }
        return ops
    }

    private func applyHunks(original: String, hunks: [PatchHunk]) throws -> (content: String, added: Int, removed: Int) {
        let usesCRLF = original.contains("\r\n")
        let normalizedOriginal = original.replacingOccurrences(of: "\r\n", with: "\n")
        let hadTrailingNewline = normalizedOriginal.hasSuffix("\n")
        var lines = normalizedOriginal.components(separatedBy: "\n")
        if hadTrailingNewline, lines.last == "" { lines.removeLast() }

        var cursor = 0
        var added = 0
        var removed = 0

        for hunk in hunks {
            var oldSeq: [String] = []
            var newSeq: [String] = []
            for rawLine in hunk.lines {
                guard let first = rawLine.first else { continue }
                let body = String(rawLine.dropFirst())
                switch first {
                case " ":
                    oldSeq.append(body)
                    newSeq.append(body)
                case "-":
                    oldSeq.append(body)
                    removed += 1
                case "+":
                    newSeq.append(body)
                    added += 1
                default:
                    break
                }
            }

            var hint = cursor
            let anchor = hunk.header.replacingOccurrences(of: "^@@\\s*", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if !anchor.isEmpty, !oldSeq.isEmpty,
               let anchorIdx = lines.indices.first(where: { $0 >= cursor && lines[$0].contains(anchor) }) {
                hint = anchorIdx
            }

            let pos = try findMatch(haystack: lines, needle: oldSeq, startHint: hint)
            lines.replaceSubrange(pos..<(pos + oldSeq.count), with: newSeq)
            cursor = pos + newSeq.count
        }

        let eol = usesCRLF ? "\r\n" : "\n"
        let joined = lines.joined(separator: eol)
        let out = (hadTrailingNewline || !lines.isEmpty) ? (joined + eol) : joined
        return (out, added, removed)
    }

    private func findMatch(haystack: [String], needle: [String], startHint: Int) throws -> Int {
        if needle.isEmpty { return min(startHint, haystack.count) }
        func exactAt(_ idx: Int) -> Bool {
            guard idx >= 0 && idx + needle.count <= haystack.count else { return false }
            for k in 0..<needle.count where haystack[idx + k] != needle[k] { return false }
            return true
        }
        let maxStart = haystack.count - needle.count
        if maxStart >= 0 {
            for idx in min(max(0, startHint), maxStart)...maxStart where exactAt(idx) { return idx }
            if startHint > 0 {
                for idx in 0..<min(startHint, maxStart + 1) where exactAt(idx) { return idx }
            }
            var trimMatches: [Int] = []
            for idx in 0...maxStart {
                var ok = true
                for k in 0..<needle.count {
                    if haystack[idx + k].trimmingCharacters(in: .whitespaces) != needle[k].trimmingCharacters(in: .whitespaces) {
                        ok = false
                        break
                    }
                }
                if ok { trimMatches.append(idx) }
            }
            if trimMatches.count == 1 { return trimMatches[0] }
        }
        throw SandboxWorkspaceError.invalidPatch("未能準確匹配補丁上下文（共 \(needle.count) 行）。")
    }

    private func isContained(_ url: URL, within root: URL) -> Bool {
        let a = url.standardizedFileURL.path
        let b = root.standardizedFileURL.path
        if a == b { return true }
        let prefix = b.hasSuffix("/") ? b : b + "/"
        return a.hasPrefix(prefix)
    }
}

actor AsyncConcurrencyLimiter {
    private let maxConcurrent: Int
    private var current = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func acquire() async {
        if current < maxConcurrent {
            current += 1
            return
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else if current > 0 {
            current -= 1
        }
    }
}

final class JSCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        let v = cancelled
        lock.unlock()
        return v
    }
}
