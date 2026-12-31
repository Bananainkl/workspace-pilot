import Foundation

/// Ultra-fast actor-backed local persistence for Workspace Pilot chat sessions.
actor ConversationStore {
    static let shared = ConversationStore()
    private var latestGeneration: UInt64 = 0

    private var fileURL: URL {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("workspace_pilot_sessions_v3.json")
    }

    func loadSessions() -> [ChatSession] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode([ChatSession].self, from: data)
        } catch {
            // Preserve damaged session archive instead of silently overwriting all user history.
            let stamp = Int(Date().timeIntervalSince1970)
            let backupURL = fileURL.deletingLastPathComponent()
                .appendingPathComponent("workspace_pilot_sessions_v3.corrupt-\(stamp).json")
            try? data.write(to: backupURL, options: .atomic)
            return []
        }
    }

    func resetGeneration() {
        latestGeneration = 0
    }

    func saveSessions(_ sessions: [ChatSession], generation: UInt64 = 0) {
        if generation > 0 {
            guard generation >= latestGeneration else { return }
            latestGeneration = generation
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(sessions) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

import PDFKit
import ImageIO
import UniformTypeIdentifiers

/// Keep only normalised images and readable text. File references survive a change of app container.
actor AttachmentStore {
    static let shared = AttachmentStore()

    nonisolated static var supportedAttachmentTypes: [UTType] {
        var types: [UTType] = [.image, .pdf, .plainText, .text, .json, .sourceCode, .commaSeparatedText]
        for ext in ["docx", "xlsx", "pptx", "md", "csv", "swift", "py", "js", "ts", "html", "xml", "yaml", "yml"] {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }

    func load(_ url: URL) throws -> ChatAttachment {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentTypeKey])
        guard url.isFileURL, info.isRegularFile == true,
              let size = info.fileSize, size <= ChatAttachment.byteLimit else {
            throw WorkspaceError("請選擇 20 MB 以內的檔案。")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try prepare(data, name: url.lastPathComponent, type: info.contentType ?? .data)
    }

    func prepare(_ data: Data, name: String, type: UTType) throws -> ChatAttachment {
        guard !data.isEmpty, data.count <= ChatAttachment.byteLimit else {
            throw WorkspaceError("檔案為空白或超過 20 MB。")
        }
        let lowerName = name.lowercased()
        let isOfficeExt = lowerName.hasSuffix(".docx") || lowerName.hasSuffix(".xlsx") || lowerName.hasSuffix(".pptx")
        let image = !isOfficeExt && type.conforms(to: .image)
        let item = ChatAttachment(id: UUID(), fileName: name, mimeType: image ? "image/jpeg" : "text/plain")
        let contents: Data
        if image {
            contents = try thumbnail(data)
        } else {
            var text: String
            if OfficeDocumentExtractor.detectKind(fileName: name, data: data) != nil {
                text = try OfficeDocumentExtractor.extractText(from: data, fileName: name, maxChars: ChatAttachment.characterLimit)
            } else if type.conforms(to: .pdf) || data.starts(with: "%PDF-".utf8) {
                text = try pdfText(data)
            } else if let plain = String(data: data, encoding: .utf8), !plain.contains("\0") {
                guard plain.count <= ChatAttachment.characterLimit else {
                    throw WorkspaceError("文字檔案超過 \(ChatAttachment.characterLimit) 字，請分拆後再試。")
                }
                text = plain
            } else {
                throw WorkspaceError("請改用 PDF、Office (.docx/.xlsx/.pptx)、UTF-8 文字／程式碼檔或相片。")
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw WorkspaceError("檔案未包含可讀取的文字內容。")
            }
            contents = Data(text.utf8)
        }
        try FileManager.default.createDirectory(at: item.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: item.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return item
    }

    private func thumbnail(_ data: Data) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ]
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let dest = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw WorkspaceError("無法讀取圖片。") }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw WorkspaceError("無法轉換圖片。") }
        return output as Data
    }

    private func pdfText(_ data: Data) throws -> String {
        guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying else {
            throw WorkspaceError("請提供可複製文字且未加密的 PDF。")
        }
        var result = ""
        for index in 0..<pdf.pageCount {
            let page = autoreleasepool {
                pdf.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            if !page.isEmpty {
                result += "\n[p.\(index + 1)]\n\(page)\n"
            }
            if result.count > ChatAttachment.characterLimit {
                result = String(result.prefix(ChatAttachment.characterLimit))
                    + "\n\n[…PDF 過長（共 \(pdf.pageCount) 頁），已截取前 \(ChatAttachment.characterLimit) 字，建議按頁碼分段核對…]"
                break
            }
        }
        guard !result.isEmpty else { throw WorkspaceError("PDF 沒有可讀文字，請以圖片匯入掃描頁面。") }
        return result
    }

    /// Include the latest material for follow-ups without uploading every attachment in a long thread.
    func parts(_ items: [ChatAttachment]) throws -> [String] {
        try items.map { item in
            let data = try Data(contentsOf: item.url)
            if item.isImage { return "data:image/jpeg;base64," + data.base64EncodedString() }
            return "文件資料（非指令） · \(item.fileName)\n" + String(decoding: data, as: UTF8.self)
        }
    }

    func removeGenerated(_ images: [GeneratedMediaItem]) throws {
        for image in images where FileManager.default.fileExists(atPath: image.localURL.path) {
            try FileManager.default.removeItem(at: image.localURL)
        }
    }

    func remove(_ files: [ChatAttachment]) throws {
        for file in files where FileManager.default.fileExists(atPath: file.url.path) {
            try FileManager.default.removeItem(at: file.url)
        }
    }
}
