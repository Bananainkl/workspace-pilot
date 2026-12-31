import Foundation

struct LongTermMemorySnapshot: Sendable, Equatable {
    var content: String
    var autoRetrospectEnabled: Bool
    var substantiveTurnCount: Int
    var lastRetrospectionAt: Date?
    var filePath: String
}

/// Manages global on-device long-term user memory (`Documents/WorkspacePilot_Projects/.global/LONG_TERM_MEMORY.md`)
/// with automatic secret redaction, substantive-turn counting (every 8 turns triggers retrospection),
/// and manual editing/synthesis parity across iPhone & iPadOS 27.
actor UserMemoryStore {
    static let shared = UserMemoryStore()
    static let retrospectionInterval = 8

    static let defaultTemplate = """
    # 用戶長期記憶與工作偏好

    ## 1. 輸出與語言偏好
    - 正式對外交付文件（Word / Excel / PPT / 報告）預設採用香港繁體正字與 `PingFang HK`。
    - 製作 PPT 預設圖文並茂：先調用 `generate_image`（`1536x1024`）生成配圖至 `assets/`，預設選用 `illustrated_atlas` 主題。

    ## 2. 常用工作流程與領域重點
    - （系統會每 8 次深度對話及每週定期自動復盤沉澱至此）

    ## 3. 近期項目總結與經驗教訓
    - （暫無自動復盤條目）
    """

    private let customGlobalDir: URL?

    init(globalDirURL: URL? = nil) {
        self.customGlobalDir = globalDirURL
    }

    private func globalDir() throws -> URL {
        let base: URL
        if let customGlobalDir {
            base = customGlobalDir
        } else {
            let docs = try FileManager.default.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            base = docs.appending(path: "WorkspacePilot_Projects/.global", directoryHint: .isDirectory)
        }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    nonisolated static func redactSecrets(_ raw: String) -> String {
        let patterns = [
            #"sk-[A-Za-z0-9_-]{16,}"#,
            #"ghp_[A-Za-z0-9]{20,}"#,
            #"github_pat_[A-Za-z0-9_]{20,}"#,
            #"AIza[0-9A-Za-z_-]{30,}"#,
            #"AKIA[0-9A-Z]{16}"#,
            #"xoxb-[0-9A-Za-z-]{20,}"#,
            #"(?i)Bearer\s+[A-Za-z0-9._-]{16,}"#,
            #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|$)"#,
            #"(?i)(api[_-]?key|password|secret|access[_-]?token)\s*[:=]\s*["']?[^\s"',;]{8,}"#,
        ]
        var out = raw
        for pattern in patterns {
            if let re = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(out.startIndex..<out.endIndex, in: out)
                out = re.stringByReplacingMatches(in: out, range: range, withTemplate: "[REDACTED]")
            }
        }
        return out
    }

    private struct Meta: Codable {
        var autoRetrospectEnabled: Bool = true
        var substantiveTurnCount: Int = 0
        var lastRetrospectionAt: Date?
    }

    private func readMeta(in dir: URL) -> Meta {
        let url = dir.appending(path: "retrospection-meta.json")
        guard let data = try? Data(contentsOf: url) else { return Meta() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(Meta.self, from: data)) ?? Meta()
    }

    private func writeMeta(_ meta: Meta, in dir: URL) {
        let url = dir.appending(path: "retrospection-meta.json")
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(meta) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func loadSnapshot() throws -> LongTermMemorySnapshot {
        let dir = try globalDir()
        let memURL = dir.appending(path: "LONG_TERM_MEMORY.md")
        if !FileManager.default.fileExists(atPath: memURL.path) {
            try Data(Self.defaultTemplate.utf8).write(to: memURL, options: .atomic)
        }
        let text = (try? String(contentsOf: memURL, encoding: .utf8)) ?? Self.defaultTemplate
        let meta = readMeta(in: dir)
        return LongTermMemorySnapshot(
            content: text,
            autoRetrospectEnabled: meta.autoRetrospectEnabled,
            substantiveTurnCount: meta.substantiveTurnCount,
            lastRetrospectionAt: meta.lastRetrospectionAt,
            filePath: memURL.path
        )
    }

    func saveContent(_ content: String) throws -> LongTermMemorySnapshot {
        let dir = try globalDir()
        let memURL = dir.appending(path: "LONG_TERM_MEMORY.md")
        let safe = Self.redactSecrets(content).trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        try Data(safe.utf8).write(to: memURL, options: .atomic)
        return try loadSnapshot()
    }

    func appendEntry(_ entry: String) throws -> LongTermMemorySnapshot {
        let current = try loadSnapshot()
        let clean = Self.redactSecrets(entry)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        guard !clean.isEmpty else { return current }
        if current.content.contains(clean) { return current }
        let bullet = "- " + String(clean.prefix(400))
        let section3Marker = "## 3. 近期項目總結與經驗教訓"
        let updated: String
        if let range = current.content.range(of: section3Marker) {
            let head = current.content[..<range.lowerBound]
                .replacingOccurrences(of: "- （系統會每 8 次深度對話及每週定期自動復盤沉澱至此）\n", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = current.content[range.lowerBound...]
            updated = "\(head)\n\(bullet)\n\n\(tail)"
        } else {
            updated = current.content.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\(bullet)\n"
        }
        return try saveContent(updated)
    }

    func setAutoRetrospectEnabled(_ enabled: Bool) throws -> LongTermMemorySnapshot {
        let dir = try globalDir()
        var meta = readMeta(in: dir)
        meta.autoRetrospectEnabled = enabled
        writeMeta(meta, in: dir)
        return try loadSnapshot()
    }

    /// Records a completed substantive turn and returns `true` when automatic
    /// retrospection should run (every 8 substantive turns or >7 days stale).
    func recordSubstantiveTurn() throws -> Bool {
        let dir = try globalDir()
        var meta = readMeta(in: dir)
        meta.substantiveTurnCount += 1
        let overdue = meta.lastRetrospectionAt.map { Date().timeIntervalSince($0) > 7 * 86_400 } ?? false
        let shouldRun = meta.autoRetrospectEnabled && (meta.substantiveTurnCount >= Self.retrospectionInterval || overdue)
        writeMeta(meta, in: dir)
        return shouldRun
    }

    func markRetrospectionCompleted(appendingDigest digest: String?) throws -> LongTermMemorySnapshot {
        let dir = try globalDir()
        let current = try loadSnapshot()
        let now = Date()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let stamp = fmt.string(from: now)

        if let digest, !digest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let safeDigest = Self.redactSecrets(digest).trimmingCharacters(in: .whitespacesAndNewlines)
            var base = current.content.replacingOccurrences(of: "- （暫無自動復盤條目）\n", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            base += "\n\n### 復盤快照 (\(stamp))\n\(safeDigest)\n"
            // Preserve header + Sections 1 & 2 intact; trim only oldest retrospection blocks when overflowing.
            let maxChars = 6000
            if base.count > maxChars {
                let marker = "### 復盤快照 ("
                if let firstRange = base.range(of: marker) {
                    let prefix = String(base[..<firstRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let rawBlocks = String(base[firstRange.lowerBound...])
                        .components(separatedBy: marker)
                        .filter { !$0.isEmpty }
                        .map { marker + $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    var kept = rawBlocks
                    while kept.count > 1 && (prefix.count + kept.joined(separator: "\n\n").count + 2) > maxChars {
                        kept.removeFirst()
                    }
                    let joined = kept.joined(separator: "\n\n")
                    let rebuilt = "\(prefix)\n\n\(joined)\n"
                    if rebuilt.count > maxChars {
                        let avail = max(200, maxChars - prefix.count - 12)
                        base = "\(prefix)\n\n\(String(joined.suffix(avail)))\n"
                    } else {
                        base = rebuilt
                    }
                } else {
                    base = String(base.prefix(maxChars)) + "\n"
                }
            }
            let memURL = dir.appending(path: "LONG_TERM_MEMORY.md")
            try Data(base.utf8).write(to: memURL, options: .atomic)
        }

        var meta = readMeta(in: dir)
        meta.lastRetrospectionAt = now
        meta.substantiveTurnCount = 0
        writeMeta(meta, in: dir)
        return try loadSnapshot()
    }

    func renderAnchorPrompt(maxChars: Int = 2400) throws -> String? {
        let snap = try loadSnapshot()
        let trimmed = snap.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let body = trimmed.count > maxChars ? String(trimmed.prefix(maxChars)) + "\n…（已截斷）" : trimmed
        return "<workspace-pilot-long-term-memory>\n\(body)\n</workspace-pilot-long-term-memory>"
    }
}
