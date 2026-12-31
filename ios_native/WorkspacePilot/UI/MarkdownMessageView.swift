import SwiftUI
import UIKit
import Photos
import QuickLook
import ImageIO

/// Main-actor downsampled image cache preventing repeated full-res PNG decoding on the main thread
/// during SwiftUI streaming updates and rapid session switching.
@MainActor
enum WorkspacePilotThumbnailCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 80
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()

    static func image(atPath path: String, maxPixelSize: CGFloat = 720) -> UIImage? {
        let key = "\(path)#\(Int(maxPixelSize))" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let url = URL(fileURLWithPath: path)
        let sourceOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOpts) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        let img = UIImage(cgImage: cg)
        let cost = cg.bytesPerRow * cg.height
        cache.setObject(img, forKey: key, cost: cost)
        return img
    }
}

/// Bounded cache for parsed inline Markdown `AttributedString` values so 20 Hz SSE streaming
/// only re-parses the actively growing trailing span instead of re-parsing entire tables/documents.
@MainActor
private enum BLAInlineMarkdownCache {
    private static let cache: NSCache<NSString, NSAttributedString> = {
        let c = NSCache<NSString, NSAttributedString>()
        c.countLimit = 400
        return c
    }()

    static func attributed(for text: String) -> AttributedString? {
        guard text.count <= 4000 else {
            return try? AttributedString(
                markdown: text,
                options: AttributedString.MarkdownParsingOptions(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace
                )
            )
        }
        let key = text as NSString
        if let hit = cache.object(forKey: key) {
            return AttributedString(hit)
        }
        guard let parsed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) else {
            return nil
        }
        if let ns = try? NSAttributedString(parsed, including: \.uiKit) {
            cache.setObject(ns, forKey: key)
        }
        return parsed
    }
}

/// Native chunked Markdown + CodeBlock + Citation Pill + Thinking Indicator +
/// Error Retry Card + Inline MediaCard renderer.
struct MarkdownMessageView: View {
    let message: ChatMessage
    let statusNote: String?
    let isStreaming: Bool
    let palette: WorkspacePilotPalette
    let onTapCitation: (KBCitation) -> Void
    let onRetry: () -> Void
    var onResume: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var citationsExpanded = false
    @State private var replyCopied = false
    @State private var stepsExpanded = false

    private var shouldAnimateEntrance: Bool {
        Date().timeIntervalSince(message.createdAt) < 2.0
    }

    var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 8) {
            if message.role == .user {
                userBubble
                    .workspacePilotMessageEntrance(isUser: true, animate: shouldAnimateEntrance)
            } else {
                assistantBlock
                    .workspacePilotMessageEntrance(isUser: false, animate: shouldAnimateEntrance)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
    }

    private var userBubble: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.content.isEmpty {
                Text(message.content)
                    .font(.body)
                    .foregroundStyle(palette.userBubbleForeground)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .lineSpacing(3.5)
                    .background(
                        palette.userBubbleBackground,
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: 22,
                            bottomLeadingRadius: 22,
                            bottomTrailingRadius: 22,
                            topTrailingRadius: 6,
                            style: .continuous
                        )
                    )
                    .padding(.leading, 44)
            }

            if let attachments = message.attachments, !attachments.isEmpty {
                ForEach(attachments) { attachment in
                    if attachment.isImage, let image = WorkspacePilotThumbnailCache.image(atPath: attachment.url.path, maxPixelSize: 440) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 220, maxHeight: 180)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    Label(attachment.fileName, systemImage: attachment.isImage ? "photo" : "doc.text")
                        .font(.caption)
                        .foregroundStyle(palette.userBubbleForeground.opacity(0.92))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(palette.userBubbleBackground, in: Capsule())
                }
            }

            if !message.citations.isEmpty {
                citationsStrip(alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func citationsStrip(alignment: HorizontalAlignment) -> some View {
        let collapsedLimit = 3
        let needsCollapse = message.citations.count > collapsedLimit
        let shown = (needsCollapse && !citationsExpanded)
            ? Array(message.citations.prefix(collapsedLimit))
            : message.citations
        let hiddenCount = max(0, message.citations.count - collapsedLimit)

        return WorkspacePilotCitationWrapLayout(spacing: 6, lineSpacing: 6, alignment: alignment) {
            ForEach(shown) { cite in
                Button {
                    WorkspacePilotHaptics.shared.tick()
                    onTapCitation(cite)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "book.closed.fill")
                            .font(.caption2)
                            .foregroundStyle(palette.accent)
                        Text("[\(cite.index)] \(cite.title)")
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if !cite.locator.isEmpty {
                            Text(cite.locator)
                                .font(.caption2.monospacedDigit())
                                .opacity(0.85)
                                .layoutPriority(1)
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.primaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .frame(maxWidth: 256, alignment: .leading)
                    .background(palette.secondarySurface, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(palette.hairline, lineWidth: 0.6)
                    )
                }
                .workspacePilotSpringPress(scale: 0.96)
            }

            if needsCollapse {
                Button {
                    WorkspacePilotHaptics.shared.tick()
                    WorkspacePilotMotion.perform(WorkspacePilotMotion.snappy, reduceMotion: reduceMotion) {
                        citationsExpanded.toggle()
                    }
                } label: {
                    Text(citationsExpanded ? "收起" : "+\(hiddenCount) 項來源")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(palette.secondarySurface, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(palette.hairline, lineWidth: 0.6)
                        )
                }
                .workspacePilotSpringPress(scale: 0.95)
                .accessibilityIdentifier("citations_toggle_button")
            }
        }
    }

    private var assistantBlock: some View {
        let hasRunningTool = message.toolEvents.contains { !$0.completed }
        let lastCompletedSummary = message.toolEvents.last(where: { $0.completed })?.summary
        let dedupedNote: String = {
            if let note = statusNote?.trimmingCharacters(in: .whitespacesAndNewlines),
               !note.isEmpty,
               note != lastCompletedSummary {
                return note
            }
            return message.toolEvents.isEmpty ? "Workspace Pilot 正在思考…" : "Workspace Pilot 正在整理回覆…"
        }()

        let activeToolSummary = message.toolEvents.last(where: { !$0.completed })?.summary
        let headerSummary: String = {
            if let activeToolSummary { return activeToolSummary }
            if isStreaming { return dedupedNote }
            let count = message.toolEvents.count
            return count == 1 ? "已完成 1 項步驟" : "已完成 \(count) 項步驟"
        }()

        let hasGeneratedFiles = !(message.generatedFiles ?? []).isEmpty
        let activeImageTool = message.toolEvents.last(where: { $0.toolName == "generate_image" && !$0.completed })
        let showImageProgressCard = activeImageTool != nil || (
            isStreaming &&
            message.mediaItems.isEmpty &&
            ((statusNote?.contains("生成圖片") == true) || (statusNote?.contains("生成 AI 圖像") == true))
        )

        return VStack(alignment: .leading, spacing: 12) {
            // Minimalist line-art cat brand header + collapsible thinking/tool steps
            HStack(alignment: .center, spacing: 10) {
                WorkspacePilotCatSketchMark(size: 24, palette: palette, animated: isStreaming)

                if !message.toolEvents.isEmpty {
                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        WorkspacePilotMotion.perform(WorkspacePilotMotion.snappy, reduceMotion: reduceMotion) {
                            stepsExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if hasRunningTool || isStreaming {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(headerSummary)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                                .contentTransition(.interpolate)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(palette.secondaryText)
                                .rotationEffect(.degrees(stepsExpanded ? 180 : 0))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.secondarySurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 0.6))
                    }
                    .workspacePilotSpringPress(scale: 0.96)
                } else if isStreaming && message.content.isEmpty && message.errorText == nil && message.mediaItems.isEmpty && !hasGeneratedFiles {
                    HStack(spacing: 7) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(dedupedNote)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .contentTransition(.interpolate)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.secondarySurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 0.6))
                }
                Spacer(minLength: 0)
            }
            .animation(reduceMotion ? nil : WorkspacePilotMotion.snappy, value: headerSummary)

            if stepsExpanded && !message.toolEvents.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(message.toolEvents) { event in
                        HStack(spacing: 8) {
                            if event.completed {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(palette.accent)
                                    .font(.caption)
                                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                            } else {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(event.summary)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let ms = event.durationMs {
                                Text("\(ms) ms")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(palette.secondaryText.opacity(0.8))
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(palette.secondarySurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.hairline, lineWidth: 0.6))
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }

            if message.content.isEmpty && message.errorText == nil && message.mediaItems.isEmpty && !hasGeneratedFiles && !isStreaming {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.clockwise.circle")
                        .foregroundStyle(palette.secondaryText)
                    Text("生成已中斷")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                    Button("重試") {
                        WorkspacePilotHaptics.shared.tap()
                        onRetry()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.accentForeground)
                    .workspacePilotGlassButtonStyle(prominent: true, tint: palette.accent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(palette.secondarySurface, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(palette.hairline, lineWidth: 0.6)
                )
            }

            if !message.content.isEmpty {
                EquatableMarkdownBlocksView(
                    content: message.content,
                    palette: palette
                )
                .equatable()
            }

            if !message.citations.isEmpty {
                citationsStrip(alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let err = message.errorText {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(palette.primaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 8) {
                        if message.canResume == true || message.checkpointWireJSON != nil, let onResume {
                            Button("從斷點繼續") {
                                WorkspacePilotHaptics.shared.tap()
                                onResume()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.accentForeground)
                            .workspacePilotGlassButtonStyle(prominent: true, tint: palette.accent)
                            .controlSize(.small)
                        }
                        Button("重試") {
                            WorkspacePilotHaptics.shared.tap()
                            onRetry()
                        }
                        .font(.caption.weight(.semibold))
                        .workspacePilotGlassButtonStyle(prominent: false, tint: palette.accent)
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.8)
                )
            }

            if showImageProgressCard {
                ImageGenerationProgressCardView(
                    aspectRatio: activeImageTool?.aspectRatio ?? "3:2",
                    promptPreview: activeImageTool?.detail,
                    palette: palette
                )
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
            }

            if !message.mediaItems.isEmpty {
                ForEach(message.mediaItems) { media in
                    GeneratedMediaCardView(item: media, palette: palette)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                }
            }

            if let files = message.generatedFiles, !files.isEmpty {
                ForEach(files) { file in
                    GeneratedOfficeFileCardView(file: file, palette: palette)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                }
            }

            if !isStreaming && (!message.content.isEmpty || message.modelUsed != nil) {
                // 1:1 Gemini clean icon action row with >= 32x32 hit targets
                HStack(spacing: 6) {
                    if !message.content.isEmpty {
                        Button {
                            WorkspacePilotHaptics.shared.tick()
                            UIPasteboard.general.string = message.content
                            WorkspacePilotMotion.perform(WorkspacePilotMotion.snappy, reduceMotion: reduceMotion) {
                                replyCopied = true
                            }
                            Task {
                                try? await Task.sleep(for: .seconds(1.4))
                                WorkspacePilotMotion.perform(WorkspacePilotMotion.snappy, reduceMotion: reduceMotion) {
                                    replyCopied = false
                                }
                            }
                        } label: {
                            Image(systemName: replyCopied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(replyCopied ? palette.accent : palette.secondaryText)
                                .contentTransition(.symbolEffect(.replace.offUp))
                                .frame(minWidth: 32, minHeight: 32)
                                .contentShape(Rectangle())
                        }
                        .workspacePilotSpringPress(scale: 0.88)
                        .accessibilityLabel(replyCopied ? "已複製" : "複製回覆")
                        .accessibilityIdentifier("copy_reply_button")

                        Button {
                            WorkspacePilotHaptics.shared.tap()
                            onRetry()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                                .frame(minWidth: 32, minHeight: 32)
                                .contentShape(Rectangle())
                        }
                        .workspacePilotSpringPress(scale: 0.88)
                        .accessibilityLabel("重新生成")

                        ShareLink(item: message.content) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                                .frame(minWidth: 32, minHeight: 32)
                                .contentShape(Rectangle())
                        }
                        .workspacePilotSpringPress(scale: 0.88)
                        .accessibilityLabel("分享回覆")
                    }

                    Spacer(minLength: 8)

                    if let model = message.modelUsed {
                        let suffix = message.totalMs.map { String(format: " · %.1fs", Double($0) / 1000.0) } ?? ""
                        Text("\(RelayModelCatalog.displayName(for: model))\(suffix)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.secondaryText.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.vertical, 4)
        .animation(reduceMotion ? nil : WorkspacePilotMotion.smooth, value: showImageProgressCard)
        .animation(reduceMotion ? nil : WorkspacePilotMotion.smooth, value: message.mediaItems.count)
        .animation(reduceMotion ? nil : WorkspacePilotMotion.smooth, value: message.generatedFiles?.count ?? 0)
    }

}

private struct EquatableMarkdownBlocksView: View, Equatable {
    let content: String
    let palette: WorkspacePilotPalette

    nonisolated static func == (lhs: EquatableMarkdownBlocksView, rhs: EquatableMarkdownBlocksView) -> Bool {
        lhs.content == rhs.content && lhs.palette == rhs.palette
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(MarkdownMessageView.splitBlocks(content).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .prose(let text):
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(Array(MarkdownMessageView.parseProseBlocks(text).enumerated()), id: \.offset) { _, block in
                            switch block {
                            case .heading(let level, let headingText):
                                inlineMarkdown(headingText)
                                    .font(headingFont(for: level))
                                    .foregroundStyle(palette.primaryText)
                                    .tint(palette.accent)
                                    .textSelection(.enabled)
                                    .padding(.top, 8)

                            case .bullet(let marker, let itemText):
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(marker)
                                        .font(marker == "•" ? .body.weight(.bold) : .callout.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(palette.secondaryText)
                                        .frame(minWidth: marker == "•" ? 10 : 18, alignment: .leading)
                                    inlineMarkdown(itemText)
                                        .font(.body)
                                        .foregroundStyle(palette.primaryText)
                                        .tint(palette.accent)
                                        .textSelection(.enabled)
                                        .lineSpacing(5.5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }

                            case .quote(let quoteText):
                                HStack(alignment: .top, spacing: 10) {
                                    Capsule()
                                        .fill(palette.accent.opacity(0.60))
                                        .frame(width: 2.5)
                                    inlineMarkdown(quoteText)
                                        .font(.subheadline)
                                        .foregroundStyle(palette.secondaryText)
                                        .tint(palette.accent)
                                        .textSelection(.enabled)
                                        .lineSpacing(4.5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 4)

                            case .divider:
                                Rectangle()
                                    .fill(palette.hairline)
                                    .frame(height: 0.8)
                                    .padding(.vertical, 4)

                            case .table(let headers, let rows):
                                tableBlockView(headers: headers, rows: rows)

                            case .paragraph(let paraText):
                                inlineMarkdown(paraText)
                                    .font(.body)
                                    .foregroundStyle(palette.primaryText)
                                    .tint(palette.accent)
                                    .textSelection(.enabled)
                                    .lineSpacing(5.5)
                            }
                        }
                    }

                case .code(let language, let code):
                    CodeCardView(language: language, code: code, palette: palette)
                }
            }
        }
    }

    private func inlineMarkdown(_ text: String) -> Text {
        if let attributed = BLAInlineMarkdownCache.attributed(for: text) {
            return Text(attributed)
        }
        return Text(text)
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1, 2: return .title3.weight(.bold)
        case 3: return .headline.weight(.semibold)
        default: return .subheadline.weight(.semibold)
        }
    }

    private func tableBlockView(headers: [String], rows: [[String]]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Group {
            if headers.count <= 3 {
                tableGrid(headers: headers, rows: rows, fitWidth: true)
                    .background(palette.background.opacity(0.45))
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.8))
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    tableGrid(headers: headers, rows: rows, fitWidth: false)
                        .background(palette.background.opacity(0.45))
                        .clipShape(shape)
                        .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.8))
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func tableGrid(headers: [String], rows: [[String]], fitWidth: Bool) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(headers.enumerated()), id: \.offset) { colIndex, header in
                    inlineMarkdown(header)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8.5)
                        .frame(
                            width: fitWidth ? nil : 148,
                            alignment: .leading
                        )
                        .frame(maxWidth: fitWidth ? .infinity : nil, maxHeight: .infinity, alignment: .leading)
                        .overlay(alignment: .trailing) {
                            if colIndex < headers.count - 1 {
                                Rectangle()
                                    .fill(palette.hairline)
                                    .frame(width: 0.6)
                            }
                        }
                }
            }
            .background(palette.secondarySurface)

            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: 0.6)
                GridRow {
                    ForEach(Array(headers.indices), id: \.self) { colIndex in
                        let cell = colIndex < row.count ? row[colIndex] : ""
                        inlineMarkdown(cell)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(palette.primaryText)
                            .tint(palette.accent)
                            .textSelection(.enabled)
                            .lineSpacing(2.5)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8.5)
                            .frame(
                                width: fitWidth ? nil : 148,
                                alignment: .leading
                            )
                            .frame(maxWidth: fitWidth ? .infinity : nil, maxHeight: .infinity, alignment: .topLeading)
                            .overlay(alignment: .trailing) {
                                if colIndex < headers.count - 1 {
                                    Rectangle()
                                        .fill(palette.hairline)
                                        .frame(width: 0.6)
                                }
                            }
                    }
                }
            }
        }
    }
}

extension MarkdownMessageView {
    enum ProseBlock: Equatable {
        case heading(level: Int, text: String)
        case bullet(marker: String, text: String)
        case quote(String)
        case divider
        case table(headers: [String], rows: [[String]])
        case paragraph(String)
    }

    nonisolated static func parseTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return [] }
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed
            .components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    nonisolated static func isTableSeparatorLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    nonisolated static func parseProseBlocks(_ raw: String) -> [ProseBlock] {
        var blocks: [ProseBlock] = []
        var paraBuffer: [String] = []
        var quoteBuffer: [String] = []

        func flushPara() {
            let joined = paraBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paraBuffer.removeAll()
        }

        func flushQuote() {
            let joined = quoteBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.quote(joined)) }
            quoteBuffer.removeAll()
        }

        let lines = raw.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let rawLine = lines[i]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushPara()
                flushQuote()
                i += 1
                continue
            }

            // GFM pipe table: header row + separator row (+ 0 or more body rows)
            if i + 1 < lines.count, Self.isTableSeparatorLine(lines[i + 1]) {
                let headers = Self.parseTableRow(rawLine)
                if headers.count >= 2 {
                    flushPara()
                    flushQuote()
                    i += 2
                    var rows: [[String]] = []
                    while i < lines.count {
                        let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                        if candidate.isEmpty || !candidate.contains("|") { break }
                        var cells = Self.parseTableRow(lines[i])
                        if cells.count < headers.count {
                            cells.append(contentsOf: Array(repeating: "", count: headers.count - cells.count))
                        } else if cells.count > headers.count {
                            cells = Array(cells.prefix(headers.count))
                        }
                        rows.append(cells)
                        i += 1
                    }
                    blocks.append(.table(headers: headers, rows: rows))
                    continue
                }
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushPara()
                flushQuote()
                blocks.append(.divider)
                i += 1
                continue
            }

            if trimmed.hasPrefix("> ") || trimmed == ">" {
                flushPara()
                let content = trimmed.hasPrefix("> ") ? String(trimmed.dropFirst(2)) : ""
                quoteBuffer.append(content)
                i += 1
                continue
            } else {
                flushQuote()
            }

            // Headings: # to #### followed by space
            var hashCount = 0
            for ch in trimmed {
                if ch == "#" { hashCount += 1 } else { break }
            }
            if (1...4).contains(hashCount),
               trimmed.count > hashCount,
               trimmed[trimmed.index(trimmed.startIndex, offsetBy: hashCount)] == " " {
                flushPara()
                let title = trimmed.dropFirst(hashCount + 1).trimmingCharacters(in: .whitespaces)
                blocks.append(.heading(level: hashCount, text: title))
                i += 1
                continue
            }

            // Unordered bullets
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                flushPara()
                blocks.append(.bullet(marker: "•", text: String(trimmed.dropFirst(2))))
                i += 1
                continue
            }

            // Ordered bullets: e.g. "1. text" or "2) text"
            if let range = trimmed.range(of: #"^\d+[\.\)]\s+"#, options: .regularExpression) {
                flushPara()
                let marker = String(trimmed[range]).trimmingCharacters(in: .whitespaces)
                let body = String(trimmed[range.upperBound...])
                blocks.append(.bullet(marker: marker, text: body))
                i += 1
                continue
            }

            paraBuffer.append(rawLine)
            i += 1
        }

        flushPara()
        flushQuote()
        return blocks
    }

    enum BlockSegment {
        case prose(String)
        case code(language: String, content: String)
    }

    nonisolated static func splitBlocks(_ raw: String) -> [BlockSegment] {
        var result: [BlockSegment] = []
        let lines = raw.components(separatedBy: "\n")
        var inCode = false
        var lang = ""
        var buffer: [String] = []

        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    result.append(.code(language: lang, content: buffer.joined(separator: "\n")))
                    buffer.removeAll()
                    inCode = false
                    lang = ""
                } else {
                    if !buffer.isEmpty {
                        result.append(.prose(buffer.joined(separator: "\n")))
                        buffer.removeAll()
                    }
                    lang = line.trimmingCharacters(in: .whitespaces).dropFirst(3).trimmingCharacters(in: .whitespaces)
                    inCode = true
                }
            } else {
                buffer.append(line)
            }
        }
        if !buffer.isEmpty {
            if inCode {
                result.append(.code(language: lang, content: buffer.joined(separator: "\n")))
            } else {
                result.append(.prose(buffer.joined(separator: "\n")))
            }
        }
        return result
    }
}

private struct CodeCardView: View {
    let language: String
    let code: String
    let palette: WorkspacePilotPalette
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "程式碼" : language)
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Button {
                    WorkspacePilotHaptics.shared.tick()
                    UIPasteboard.general.string = code
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.3))
                        copied = false
                    }
                } label: {
                    Label(copied ? "已複製" : "複製", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.accent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.secondarySurface)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(palette.secondarySurface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 0.8)
        )
    }
}

struct GeneratedMediaCardView: View {
    let item: GeneratedMediaItem
    let palette: WorkspacePilotPalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var saved = false
    @State private var saveError: String?
    @State private var previewURL: URL?
    @State private var revealed: Bool

    init(item: GeneratedMediaItem, palette: WorkspacePilotPalette) {
        self.item = item
        self.palette = palette
        _revealed = State(initialValue: Date().timeIntervalSince(item.createdAt) >= 15.0)
    }

    var body: some View {
        let showSharp = revealed || reduceMotion
        VStack(alignment: .leading, spacing: 8) {
            if let image = WorkspacePilotThumbnailCache.image(atPath: item.localURL.path, maxPixelSize: 960) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 360, maxHeight: 460)
                    .blur(radius: showSharp ? 0 : 14)
                    .scaleEffect(showSharp ? 1.0 : 1.02)
                    .opacity(showSharp ? 1.0 : 0.85)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .onAppear {
                        guard !revealed else { return }
                        if reduceMotion {
                            revealed = true
                        } else {
                            withAnimation(.spring(duration: 0.72, bounce: 0.0)) {
                                revealed = true
                            }
                        }
                    }
                    .onTapGesture {
                        WorkspacePilotHaptics.shared.tick()
                        previewURL = item.localURL
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("生成的圖片，\(item.aspectRatio)")
                    .accessibilityHint("點按全螢幕預覽圖片")
                    .quickLookPreview($previewURL)

                HStack(spacing: 10) {
                    Text("\(RelayModelCatalog.displayName(for: item.model)) · \(item.aspectRatio)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    ShareLink(item: item.localURL) { Label("分享圖片", systemImage: "square.and.arrow.up").labelStyle(.iconOnly) }
                        .workspacePilotSpringPress(scale: 0.90)
                    Button {
                        Task {
                            let url = item.localURL
                            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                            guard status == .authorized || status == .limited else {
                                saveError = "請在系統設定允許 Workspace Pilot 儲存相片。"
                                return
                            }
                            do {
                                try await PHPhotoLibrary.shared().performChanges {
                                    PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
                                }
                                saveError = nil
                                WorkspacePilotHaptics.shared.success()
                                WorkspacePilotMotion.perform(WorkspacePilotMotion.snappy, reduceMotion: reduceMotion) {
                                    saved = true
                                }
                            } catch { saveError = error.localizedDescription }
                        }
                    } label: {
                        Label(saved ? "已儲存" : "儲存相簿", systemImage: saved ? "checkmark" : "square.and.arrow.down")
                            .font(.caption.weight(.semibold))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .workspacePilotGlassButtonStyle(prominent: false)
                    .workspacePilotSpringPress(scale: 0.95)
                    .controlSize(.small)
                }
                if let saveError { Text(saveError).font(.caption).foregroundStyle(.orange) }
            } else {
                Label("找不到圖片檔案", systemImage: "photo.badge.exclamationmark")
            }
        }
        .padding(10)
        .background(palette.elevatedCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 0.8)
        )
    }
}

private struct GeneratedOfficeFileCardView: View {
    let file: GeneratedOfficeFile
    let palette: WorkspacePilotPalette

    @State private var previewURL: URL?

    private var accentColor: Color {
        switch file.kind.lowercased() {
        case "pptx": return Color(red: 0.88, green: 0.34, blue: 0.16)
        case "docx": return Color(red: 0.17, green: 0.44, blue: 0.88)
        case "xlsx": return Color(red: 0.12, green: 0.60, blue: 0.34)
        default: return palette.accent
        }
    }

    private var iconName: String {
        switch file.kind.lowercased() {
        case "pptx": return "rectangle.stack.fill"
        case "docx": return "doc.richtext.fill"
        case "xlsx": return "tablecells.fill"
        default: return "doc.fill"
        }
    }

    private var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(file.bytes), countStyle: .file)
    }

    private var exists: Bool {
        FileManager.default.fileExists(atPath: file.filePath)
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(accentColor.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: iconName)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(file.fileName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(file.summary) · \(formattedSize)")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if exists {
                Button {
                    WorkspacePilotHaptics.shared.tap()
                    previewURL = file.fileURL
                } label: {
                    Text("預覽")
                        .font(.caption.weight(.semibold))
                }
                .workspacePilotGlassButtonStyle(prominent: true, tint: accentColor)
                .controlSize(.small)
                .accessibilityIdentifier("preview_office_file_\(file.kind)")

                ShareLink(item: file.fileURL) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("分享 \(file.fileName)")
            }
        }
        .padding(12)
        .background(palette.elevatedCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 0.8)
        )
        .quickLookPreview($previewURL)
    }
}

private struct WorkspacePilotCitationWrapLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6
    var alignment: HorizontalAlignment = .leading

    private struct LayoutRows {
        var rows: [[(index: Int, size: CGSize)]] = []
        var totalHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 340
        let computed = arrange(maxWidth: maxWidth, subviews: subviews)
        return CGSize(width: min(maxWidth, computed.maxRowWidth), height: computed.totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width > 0 ? bounds.width : 340
        let computed = arrange(maxWidth: maxWidth, subviews: subviews)
        var y = bounds.minY
        for row in computed.rows {
            let rowWidth = row.reduce(0) { $0 + $1.size.width } + CGFloat(max(0, row.count - 1)) * spacing
            let rowHeight = row.map(\.size.height).max() ?? 0
            var x = (alignment == .trailing) ? (bounds.maxX - rowWidth) : bounds.minX
            for item in row {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += rowHeight + lineSpacing
        }
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> LayoutRows {
        var data = LayoutRows()
        var currentRow: [(Int, CGSize)] = []
        var currentWidth: CGFloat = 0
        var currentRowHeight: CGFloat = 0

        for idx in subviews.indices {
            let ideal = subviews[idx].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let cappedSize = CGSize(width: min(maxWidth, ideal.width), height: ideal.height)
            let needed = currentRow.isEmpty ? cappedSize.width : (currentWidth + spacing + cappedSize.width)
            if !currentRow.isEmpty && needed > maxWidth {
                data.rows.append(currentRow)
                data.totalHeight += currentRowHeight + lineSpacing
                data.maxRowWidth = max(data.maxRowWidth, currentWidth)
                currentRow = [(idx, cappedSize)]
                currentWidth = cappedSize.width
                currentRowHeight = cappedSize.height
            } else {
                currentRow.append((idx, cappedSize))
                currentWidth = needed
                currentRowHeight = max(currentRowHeight, cappedSize.height)
            }
        }
        if !currentRow.isEmpty {
            data.rows.append(currentRow)
            data.totalHeight += currentRowHeight
            data.maxRowWidth = max(data.maxRowWidth, currentWidth)
        }
        return data
    }
}
