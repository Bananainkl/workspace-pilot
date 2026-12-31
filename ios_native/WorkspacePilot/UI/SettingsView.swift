import SwiftUI

/// Pixel-exact 1:1 Google Gemini Settings Sheet (matches Reference 3):
/// - Pure OLED `#000000` (Light: `#F2F2F7`) background
/// - Top-right circular Liquid Glass `X` close button
/// - Large bold left-aligned `設定` title
/// - `#161618` (Light: `#FFFFFF`) rounded grouped cards (`cornerRadius: 24`) with monochrome
///   outline leading icons, crisp titles, trailing `系統預設 ↕` menus or `>` sub-page pushes.
struct SettingsView: View {
    @Bindable var controller: AppController
    var isEmbeddedInTab: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: WorkspacePilotPalette {
        WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast)
    }

    private var sheetBackground: Color {
        colorScheme == .dark ? Color.black : Color(red: 0.949, green: 0.949, blue: 0.969)
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color(red: 0.086, green: 0.086, blue: 0.094) : Color.white
    }

    private var versionString: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.7.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "51"
        return "\(short) (\(build))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Top-right circular glass `X` close button matching Reference 3
                if !isEmbeddedInTab {
                    HStack {
                        Spacer()
                        Button {
                            WorkspacePilotHaptics.shared.tick()
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .regular))
                                .foregroundStyle(palette.primaryText)
                                .frame(width: 40, height: 40)
                                .workspacePilotGeminiGlassCircle(interactive: true)
                        }
                        .workspacePilotSpringPress()
                        .accessibilityLabel("關閉設定")
                        .accessibilityIdentifier("settings_close_button")
                    }
                    .padding(.top, 14)
                    .padding(.trailing, 18)
                }

                // Large left-aligned `設定` heading
                Text("設定")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .padding(.horizontal, 20)
                    .padding(.top, isEmbeddedInTab ? 16 : 6)
                    .padding(.bottom, 22)

                // Group 1: 帳戶與模型
                groupHeader("帳戶與模型")
                settingsCard {
                    menuPickerRow(
                        icon: "cpu",
                        title: "預設模型",
                        valueText: RelayModelCatalog.displayName(for: controller.selectedModel)
                    ) {
                        Picker("預設模型", selection: $controller.selectedModel) {
                            ForEach(controller.availableModels, id: \.self) { model in
                                Text(RelayModelCatalog.displayName(for: model)).tag(model)
                            }
                        }
                    }

                    rowDivider

                    menuPickerRow(
                        icon: "sparkles",
                        title: "思考程度",
                        valueText: WorkspacePilotReasoningEffort.resolve(controller.effort).shortLabel
                    ) {
                        Picker("思考程度", selection: $controller.effort) {
                            ForEach(WorkspacePilotReasoningEffort.allCases) { level in
                                Text(level.title).tag(level.rawValue)
                            }
                        }
                    }

                    rowDivider

                    navRow(
                        icon: "clock",
                        title: "引擎與版本",
                        trailingText: versionString
                    ) {
                        EngineInfoSettingsSubView(controller: controller)
                    }
                }

                // Group 2: 偏好設定 (7 rows matching Reference 3 rhythm)
                groupHeader("偏好設定")
                    .padding(.top, 24)
                settingsCard {
                    navRow(icon: "bell", title: "通知") {
                        NotificationsSettingsSubView(controller: controller)
                    }

                    rowDivider

                    navRow(icon: "person.badge.clock", title: "個人化與長期記憶") {
                        LongTermMemoryView(controller: controller, isModal: false)
                    }

                    rowDivider

                    navRow(icon: "sparkles", title: "任務設定") {
                        SchedulesView(controller: controller, isPushed: true)
                    }

                    rowDivider

                    menuPickerRow(
                        icon: "moon",
                        title: "主題",
                        valueText: controller.appearanceMode.label
                    ) {
                        Picker("主題", selection: $controller.appearanceMode) {
                            ForEach(AppAppearanceMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                    }

                    rowDivider

                    navRow(icon: "waveform", title: "語音聽寫") {
                        VoiceSettingsSubView(controller: controller)
                    }

                    rowDivider

                    menuPickerRow(
                        icon: "photo",
                        title: "媒體",
                        valueText: imageSizeDisplayLabel(controller.imageSize)
                    ) {
                        Picker("媒體", selection: $controller.imageSize) {
                            Text("直向 2:3").tag("1024x1536")
                            Text("正方形 1:1").tag("1024x1024")
                            Text("橫向 3:2").tag("1536x1024")
                        }
                    }

                    rowDivider

                    navRow(icon: "globe", title: "瀏覽器") {
                        BrowserSettingsSubView(controller: controller)
                    }
                }

                Spacer(minLength: 40)
            }
            .padding(.bottom, 24)
        }
        .background(sheetBackground.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private func groupHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(palette.secondaryText)
            .padding(.leading, 32)
            .padding(.bottom, 8)
    }

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(palette.hairline.opacity(colorScheme == .dark ? 0.65 : 0.9), lineWidth: 0.5)
        )
        .padding(.horizontal, 16)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: 0.5)
            .padding(.leading, 56)
            .padding(.trailing, 18)
    }

    private func navRow<Destination: View>(
        icon: String,
        title: String,
        trailingText: String? = nil,
        trailingColor: Color? = nil,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .light))
                    .foregroundStyle(palette.primaryText)
                    .frame(width: 24, alignment: .center)

                Text(title)
                    .font(.system(size: 16.5, weight: .regular))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if let trailingText, !trailingText.isEmpty {
                    Text(trailingText)
                        .font(.system(size: 15).monospacedDigit())
                        .foregroundStyle(trailingColor ?? palette.secondaryText)
                        .lineLimit(1)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.secondaryText.opacity(0.65))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .contentShape(Rectangle())
        }
        .workspacePilotRowPress()
    }

    @ViewBuilder
    private func menuPickerRow<Content: View>(
        icon: String,
        title: String,
        valueText: String,
        @ViewBuilder menuContent: () -> Content
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .light))
                .foregroundStyle(palette.primaryText)
                .frame(width: 24, alignment: .center)

            Text(title)
                .font(.system(size: 16.5, weight: .regular))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)

            Spacer(minLength: 8)

            Menu {
                menuContent()
            } label: {
                HStack(spacing: 5) {
                    Text(valueText)
                        .font(.system(size: 15))
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : WorkspacePilotMotion.snappy, value: valueText)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(palette.secondaryText)
                .contentShape(Rectangle())
            }
            .tint(palette.secondaryText)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
    }

    private func imageSizeDisplayLabel(_ size: String) -> String {
        switch size {
        case "1024x1024": return "正方形 1:1"
        case "1536x1024": return "橫向 3:2"
        default: return "直向 2:3"
        }
    }
}

// MARK: - Settings Sub-Views

private struct EngineInfoSettingsSubView: View {
    @Bindable var controller: AppController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var palette: WorkspacePilotPalette { WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast) }
    private var versionString: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.7.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "51"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image("WorkspacePilotGlyph")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 52, height: 52)
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Workspace Pilot")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(palette.primaryText)
                        Text("iOS & iPadOS 27 原生 SwiftUI · Gemini 風格")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                        Text("版本 \(versionString)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(palette.secondarySurface)
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct NotificationsSettingsSubView: View {
    @Bindable var controller: AppController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var palette: WorkspacePilotPalette { WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast) }

    var body: some View {
        Form {
            Section {
                Toggle("完成後通知我", isOn: Binding(
                    get: { controller.notificationsEnabled },
                    set: { enabled in Task { await controller.setNotifications(enabled) } }
                ))
                .tint(.green)
                if let notice = controller.notificationError {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("長任務在背景完成或定時任務到期時發送系統提醒。")
            }
            .listRowBackground(palette.secondarySurface)
        }
        .scrollContentBackground(.hidden)
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("通知")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct VoiceSettingsSubView: View {
    @Bindable var controller: AppController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var palette: WorkspacePilotPalette { WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast) }

    var body: some View {
        Form {
            Section("語音聽寫") {
                LabeledContent("識別引擎", value: "系統語音識別 + 雲端轉寫回退")
                LabeledContent("藍牙支援", value: "支援 AirPods / HFP 採樣率自適應")
            }
            .listRowBackground(palette.secondarySurface)
        }
        .scrollContentBackground(.hidden)
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("語音聽寫")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct BrowserSettingsSubView: View {
    @Bindable var controller: AppController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var palette: WorkspacePilotPalette { WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast) }

    var body: some View {
        Form {
            Section("AI 專屬內置瀏覽器") {
                LabeledContent("運行策略", value: "AI 後台自動化 · 零跳出 Safari")
                LabeledContent("登入協助", value: "遇到驗證時彈出內置協助面板")
            }
            .listRowBackground(palette.secondarySurface)
        }
        .scrollContentBackground(.hidden)
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("瀏覽器")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Viewer, editor, and manual trigger for on-device global long-term user memory
/// (`Documents/WorkspacePilot_Projects/.global/LONG_TERM_MEMORY.md`).
struct LongTermMemoryView: View {
    @Bindable var controller: AppController
    var isModal: Bool = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var draftText: String = ""
    @State private var dirty = false
    @State private var notice: String?

    private var palette: WorkspacePilotPalette {
        WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: colorSchemeContrast)
    }

    var body: some View {
        Form {
            Section {
                Toggle("自動定期復盤（每 8 次深度對話／每週）", isOn: Binding(
                    get: { controller.longTermMemory?.autoRetrospectEnabled ?? true },
                    set: { enabled in Task { await controller.setAutoRetrospect(enabled) } }
                ))
                .tint(.green)
                LabeledContent("上次復盤時間") {
                    if let dt = controller.longTermMemory?.lastRetrospectionAt {
                        Text(dt.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline.monospacedDigit())
                    } else {
                        Text("尚未執行").foregroundStyle(.secondary)
                    }
                }
                LabeledContent("本週期深度對話") {
                    Text("\(controller.longTermMemory?.substantiveTurnCount ?? 0)/\(UserMemoryStore.retrospectionInterval)")
                        .font(.subheadline.monospacedDigit())
                }
                HStack(spacing: 12) {
                    Button {
                        Task {
                            await controller.runImmediateRetrospection()
                            draftText = controller.longTermMemory?.content ?? ""
                            dirty = false
                            notice = "已完成跨會話／項目復盤並更新長期記憶。"
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if controller.isRetrospecting {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(palette.accentForeground)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text("立即復盤總結")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.accentForeground)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(palette.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(controller.isRetrospecting)

                    Button {
                        guard dirty else { return }
                        Task {
                            await controller.saveLongTermMemory(draftText)
                            dirty = false
                            notice = "已安全儲存長期記憶（已自動過濾金鑰）。"
                        }
                    } label: {
                        Text("儲存修改")
                            .font(.subheadline.weight(dirty ? .semibold : .medium))
                            .foregroundStyle(dirty ? palette.accentForeground : palette.secondaryText)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 38)
                            .background(
                                dirty
                                    ? AnyShapeStyle(palette.accent)
                                    : AnyShapeStyle(palette.primaryText.opacity(colorScheme == .dark ? 0.10 : 0.06)),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(dirty ? Color.clear : palette.hairline, lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(dirty)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(dirty ? "" : "尚未修改內容")
                }
            } footer: {
                Text("長期記憶只儲存在本機，所有敏感金鑰與權杖會自動脫敏，並輕量注入每次對話以保持長期偏好一致。")
            }
            .listRowBackground(palette.secondarySurface)

            Section("LONG_TERM_MEMORY.md") {
                TextEditor(text: $draftText)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 280)
                    .onChange(of: draftText) { _, newValue in
                        dirty = newValue != (controller.longTermMemory?.content ?? "")
                    }
            }
            .listRowBackground(palette.secondarySurface)
        }
        .listSectionSpacing(20)
        .scrollContentBackground(.hidden)
        .workspacePilotScrollEdgeGlass(.all)
        .contentMargins(.bottom, 36, for: .scrollContent)
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("長期記憶與定期復盤")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isModal {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        WorkspacePilotHaptics.shared.tick()
                        dismiss()
                    }
                    .foregroundStyle(palette.accent)
                }
            }
        }
        .task {
            await controller.refreshLongTermMemory()
            draftText = controller.longTermMemory?.content ?? UserMemoryStore.defaultTemplate
            dirty = false
        }
        .alert("長期記憶", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(notice ?? "")
        }
    }
}
