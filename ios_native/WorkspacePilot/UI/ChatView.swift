import SwiftUI
import UIKit
import PhotosUI
import PDFKit
import QuickLook
import UniformTypeIdentifiers

/// Minimalist Workspace Pilot Home & Conversation Screen:
/// - Pure OLED `#000000` top half with deep royal-navy ambient glow radiating beneath composer
/// - Custom top bar: circular Liquid Glass `=` button, left-aligned `Workspace Pilot <Model> v` dropdown,
///   right circular dashed-pencil new chat button + circular `WorkspacePilotGlyph` avatar settings button
/// - Centered minimalist line-art cat (`WorkspacePilotCatSketchMark`) + single-line `想討論甚麼新點子呢？`
/// - Centered `對話 | 任務` capsule switcher floating cleanly above the composer
/// - Single-row translucent Liquid Glass pill composer (`+`, `問問 Workspace Pilot`, `mic`, wave/send circle)
struct ChatView: View {
    @Bindable var controller: AppController
    var onToggleDrawer: (() -> Void)? = nil
    var showTrailingNewChat: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var activeCitation: KBCitation?
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var dictation = VoiceDictationService()
    @State private var photoPicker = false
    @State private var showToolsSheet = false
    @State private var showModelPicker = false
    @State private var showThinkingSubmenu = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var composerFocused: Bool = false
    @State private var composerHeight: CGFloat = 36
    @State private var isNearBottom: Bool = true
    @State private var scrollContentHeight: CGFloat = 0
    @State private var scrollContainerHeight: CGFloat = 0
    @State private var visibleMessageLimit: Int = 80
    @State private var snappedInitialBottomSessionID: UUID?
    @State private var lastStreamScrollAt: CFTimeInterval = 0
    @State private var autoFocusTask: Task<Void, Never>?
    @State private var lastHandledFocusToken: UInt64 = 0

    private struct ScrollViewportMetrics: Equatable {
        var contentHeight: CGFloat
        var containerHeight: CGFloat
        var nearBottom: Bool
    }

    private var isCompactDrawerOpen: Bool {
        sizeClass != .regular && controller.isDrawerOpen
    }

    private var canAutoFocusComposer: Bool {
        controller.ready &&
        !hasMessages &&
        !isCompactDrawerOpen &&
        !controller.isSettingsPresented &&
        !controller.workspacePresented &&
        !controller.schedulesPresented &&
        !controller.longTermMemoryPresented &&
        !controller.skillsPresented &&
        controller.temporaryBranch == nil &&
        !controller.browser.isAgentTakeoverPresented &&
        !showToolsSheet &&
        !showModelPicker &&
        !dictation.isListening &&
        !dictation.isTranscribing &&
        scenePhase == .active
    }

    private var palette: WorkspacePilotPalette {
        WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast)
    }

    private let contentMaxWidth: CGFloat = 720

    private var hasMessages: Bool {
        !(controller.activeSession?.messages.isEmpty ?? true)
    }

    private var isVoiceOverlayActive: Bool {
        dictation.isListening || dictation.isTranscribing
    }

    var body: some View {
        Group {
            if let session = controller.activeSession, !session.messages.isEmpty {
                messageList(session: session)
                    .id(session.id)
            } else {
                emptyHeroCanvas
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspacePilotGeminiAmbientCanvas(palette: palette, showAura: !hasMessages))
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 6) {
                geminiTopBar
                    .opacity(isVoiceOverlayActive ? 0.0 : 1.0)
                    .animation(reduceMotion ? nil : WorkspacePilotMotion.smooth, value: isVoiceOverlayActive)
                    .allowsHitTesting(!isVoiceOverlayActive)
                if controller.browser.isAgentBrowsing && !controller.browser.isAgentTakeoverPresented {
                    agentBrowsingBanner
                        .padding(.horizontal, 16)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .background {
                if hasMessages {
                    LinearGradient(
                        stops: [
                            .init(color: palette.background, location: 0.0),
                            .init(color: palette.background, location: 0.68),
                            .init(color: palette.background.opacity(0.88), location: 0.84),
                            .init(color: palette.background.opacity(0.0), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .padding(.bottom, -18)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composerBar
        }
        .overlay(alignment: .top) {
            DynamicIslandSiriVoiceOverlay(
                state: dictation.isTranscribing ? .thinking : (dictation.isListening ? .listening : .idle),
                voiceLevels: dictation.voiceLevels,
                palette: palette,
                onCancel: {
                    WorkspacePilotHaptics.shared.tick()
                    dictation.cancel(restoring: controller)
                }
            )
            .ignoresSafeArea(edges: .top)
            .zIndex(60)
        }
        .overlay {
            if showModelPicker {
                modelPickerOverlay
                    .zIndex(50)
            }
        }
        .animation(reduceMotion ? nil : WorkspacePilotMotion.popover, value: showModelPicker)
        .ignoresSafeArea(isCompactDrawerOpen ? .keyboard : [], edges: .bottom)
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden(isVoiceOverlayActive)
        .animation(reduceMotion ? nil : WorkspacePilotMotion.smooth, value: isVoiceOverlayActive)
        .onChange(of: pickedPhotos) { _, items in
            Task { await importPhotos(items) }
        }
        .onChange(of: controller.activeSessionID) {
            dismissModelPicker()
            dictation.cancel()
            isNearBottom = true
            visibleMessageLimit = 80
            scrollContentHeight = 0
            snappedInitialBottomSessionID = nil
            if controller.composerText.isEmpty {
                composerHeight = 36
            }
            if hasMessages {
                autoFocusTask?.cancel()
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background {
                autoFocusTask?.cancel()
                dictation.cancel()
                UIApplication.shared.isIdleTimerDisabled = false
                Task { await controller.flushPendingPersistence() }
            } else if scenePhase != .active {
                autoFocusTask?.cancel()
                UIApplication.shared.isIdleTimerDisabled = false
                Task { await controller.flushPendingPersistence() }
            } else {
                if controller.isStreaming {
                    UIApplication.shared.isIdleTimerDisabled = true
                }
                attemptPendingAutoFocus(delayMs: 220)
            }
        }
        .onAppear {
            attemptPendingAutoFocus(delayMs: 280)
        }
        .onChange(of: controller.composerFocusRequestToken) {
            attemptPendingAutoFocus(delayMs: 260)
        }
        .onChange(of: controller.ready) { _, nowReady in
            if nowReady {
                attemptPendingAutoFocus(delayMs: 260)
            }
        }
        .onDisappear {
            autoFocusTask?.cancel()
            dictation.cancel()
        }
        .onChange(of: controller.isDrawerOpen) { _, open in
            if open {
                autoFocusTask?.cancel()
            } else {
                attemptPendingAutoFocus(delayMs: 280)
            }
        }
        .onChange(of: controller.workspacePresented) {
            if controller.workspacePresented {
                autoFocusTask?.cancel()
                dictation.cancel()
            }
        }
        .onChange(of: controller.isSettingsPresented) {
            if controller.isSettingsPresented {
                autoFocusTask?.cancel()
                dictation.cancel()
            }
        }
        .onChange(of: showToolsSheet) { _, open in
            if open { autoFocusTask?.cancel() }
        }
        .photosPicker(isPresented: $photoPicker, selection: $pickedPhotos,
                      maxSelectionCount: max(1, ChatAttachment.limit - controller.draft.files.count), matching: .images)
        .fileImporter(isPresented: $controller.showFiles, allowedContentTypes: AttachmentStore.supportedAttachmentTypes,
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await controller.importFiles(urls) }
            case .failure(let error): controller.importError = error.localizedDescription
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !controller.importing, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            Task { await controller.importFiles(urls) }
            return true
        }
        .alert("未能完成操作", isPresented: Binding(
            get: { controller.importError != nil },
            set: { if !$0 { controller.importError = nil } }
        )) {
            Button("好", role: .cancel) { controller.importError = nil }
        } message: {
            Text(controller.importError ?? "請再試一次。")
        }
        .sheet(isPresented: $showToolsSheet) {
            GeminiPlusToolsSheet(
                controller: controller,
                palette: palette,
                onPickPhotos: {
                    showToolsSheet = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(160))
                        photoPicker = true
                    }
                },
                onPickFiles: {
                    showToolsSheet = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(160))
                        controller.showFiles = true
                    }
                },
                onOpenWorkspace: {
                    showToolsSheet = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(160))
                        controller.workspacePresented = true
                    }
                },
                onOpenSchedules: {
                    showToolsSheet = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(160))
                        controller.schedulesPresented = true
                    }
                },
            )
            .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
        .sheet(item: $activeCitation) { cite in
            CitationDetailSheet(citation: cite, palette: palette)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
        .sheet(isPresented: Binding(
            get: { controller.temporaryBranch != nil },
            set: { if !$0 { controller.closeTemporaryBranch() } }
        )) {
            TemporaryBranchChatSheet(controller: controller, palette: palette)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
    }

    // MARK: - Pixel-Exact Reference 1 Top Bar

    private var geminiTopBar: some View {
        HStack(spacing: 10) {
            if let onToggleDrawer {
                Button {
                    dismissModelPicker()
                    dismissKeyboard()
                    WorkspacePilotHaptics.shared.tick()
                    onToggleDrawer()
                } label: {
                    WorkspacePilotTwoLineMenuIcon(color: palette.primaryText)
                        .frame(width: 42, height: 42)
                        .workspacePilotGeminiGlassCircle(interactive: true)
                }
                .workspacePilotSpringPress()
                .accessibilityLabel("開啟側邊欄")
                .accessibilityIdentifier("open_drawer_button")
            }

            // Gemini-style categorized model picker pill opening compact Liquid Glass card
            Button {
                WorkspacePilotHaptics.shared.tick()
                WorkspacePilotMotion.perform(WorkspacePilotMotion.popover, reduceMotion: reduceMotion) {
                    if showModelPicker {
                        showModelPicker = false
                        showThinkingSubmenu = false
                    } else {
                        showThinkingSubmenu = false
                        showModelPicker = true
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("Workspace Pilot")
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                    Text(RelayModelCatalog.shortDisplayName(for: controller.selectedModel))
                        .font(.system(size: 16.5, weight: .regular))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : WorkspacePilotMotion.snappy, value: controller.selectedModel)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                        .rotationEffect(.degrees(showModelPicker ? 180 : 0))
                        .animation(reduceMotion ? nil : WorkspacePilotMotion.snappy, value: showModelPicker)
                        .padding(.leading, 1)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.84)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .workspacePilotSpringPress(scale: 0.96)
            .accessibilityLabel("Workspace Pilot, \(RelayModelCatalog.shortDisplayName(for: controller.selectedModel))")
            .accessibilityIdentifier("model_picker_pill")

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                Button {
                    dismissModelPicker()
                    dismissKeyboard()
                    WorkspacePilotHaptics.shared.tap()
                    controller.openTemporaryBranch()
                } label: {
                    WorkspacePilotDashedComposeIcon(color: palette.primaryText)
                        .frame(width: 42, height: 42)
                        .workspacePilotGeminiGlassCircle(interactive: true)
                }
                .workspacePilotSpringPress()
                .accessibilityLabel("臨時對話")
                .accessibilityIdentifier("temp_branch_chat_button")

                Button {
                    dismissModelPicker()
                    dismissKeyboard()
                    WorkspacePilotHaptics.shared.tick()
                    controller.isSettingsPresented = true
                } label: {
                    Group {
                        if colorScheme == .dark {
                            Image("WorkspacePilotGlyph")
                                .resizable()
                                .scaledToFill()
                                .colorInvert()
                        } else {
                            Image("WorkspacePilotGlyph")
                                .resizable()
                                .scaledToFill()
                        }
                    }
                    .frame(width: 38, height: 38)
                    .clipShape(Circle())
                    .padding(1)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.26) : Color.black.opacity(0.12),
                                lineWidth: 0.9
                            )
                    )
                }
                .workspacePilotSpringPress()
                .accessibilityLabel("開啟設定")
                .accessibilityIdentifier("header_profile_button")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    // MARK: - Pixel-Exact Compact Liquid Glass Model Picker Popover

    private var modelPickerOverlay: some View {
        let anchor: UnitPoint = (sizeClass == .regular) ? .topLeading : .top
        return ZStack(alignment: sizeClass == .regular ? .topLeading : .top) {
            Color.black.opacity(colorScheme == .dark ? 0.36 : 0.14)
                .ignoresSafeArea()
                .onTapGesture {
                    dismissModelPicker()
                }
                .transition(.opacity)
                .accessibilityHidden(true)

            modelPickerCard
                .frame(width: 248)
                .padding(.top, 56)
                .padding(.leading, sizeClass == .regular ? 12 : 0)
                .offset(x: sizeClass == .regular ? 0 : -6)
                .transition(
                    .asymmetric(
                        insertion: .scale(scale: 0.90, anchor: anchor)
                            .combined(with: .opacity)
                            .combined(with: .offset(y: -6)),
                        removal: .scale(scale: 0.94, anchor: anchor)
                            .combined(with: .opacity)
                    )
                )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: sizeClass == .regular ? .topLeading : .top)
    }

    private var modelPickerCard: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return Group {
            if showThinkingSubmenu {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        WorkspacePilotMotion.perform(WorkspacePilotMotion.snappy, reduceMotion: reduceMotion) {
                            showThinkingSubmenu = false
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 20, alignment: .leading)
                            Text("思考程度")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                            Spacer()
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .workspacePilotRowPress()
                    .accessibilityIdentifier("model_thinking_back_button")

                    Divider()
                        .overlay(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 4)

                    ForEach(WorkspacePilotReasoningEffort.allCases) { level in
                        let isSelected = WorkspacePilotReasoningEffort.resolve(controller.effort) == level
                        Button {
                            WorkspacePilotHaptics.shared.tick()
                            controller.effort = level.rawValue
                            dismissModelPicker()
                        } label: {
                            HStack(alignment: .center, spacing: 10) {
                                Group {
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(palette.primaryText)
                                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                                    } else {
                                        Color.clear
                                    }
                                }
                                .frame(width: 20, height: 18, alignment: .center)

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(level.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    Text(level.subtitle)
                                        .font(.system(size: 12, weight: .regular))
                                        .foregroundStyle(palette.secondaryText.opacity(0.9))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8.5)
                            .contentShape(Rectangle())
                        }
                        .workspacePilotRowPress()
                        .accessibilityLabel("\(level.title), \(level.subtitle)")
                        .accessibilityIdentifier("thinking_option_\(level.rawValue.isEmpty ? "auto" : level.rawValue)")
                    }
                }
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .trailing).combined(with: .opacity)
                ))
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(controller.availableModels, id: \.self) { model in
                        let meta = RelayModelCatalog.metadata(for: model)
                        let isSelected = (model == controller.selectedModel)
                        Button {
                            WorkspacePilotHaptics.shared.tick()
                            controller.selectedModel = model
                            dismissModelPicker()
                        } label: {
                            HStack(alignment: .center, spacing: 10) {
                                Group {
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(palette.primaryText)
                                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                                    } else {
                                        Color.clear
                                    }
                                }
                                .frame(width: 20, height: 18, alignment: .center)

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(meta.categoryTitle)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    Text(meta.subtitle)
                                        .font(.system(size: 12, weight: .regular))
                                        .foregroundStyle(palette.secondaryText.opacity(0.9))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9.5)
                            .contentShape(Rectangle())
                        }
                        .workspacePilotRowPress()
                        .accessibilityLabel("\(meta.categoryTitle), \(meta.subtitle)")
                        .accessibilityIdentifier("model_option_\(model)")
                    }

                    Divider()
                        .overlay(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 5)

                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        WorkspacePilotMotion.perform(WorkspacePilotMotion.snappy, reduceMotion: reduceMotion) {
                            showThinkingSubmenu = true
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text("思考程度")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.primaryText)
                            Spacer()
                            Text(WorkspacePilotReasoningEffort.resolve(controller.effort).shortLabel)
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(palette.secondaryText.opacity(0.88))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10.5)
                        .contentShape(Rectangle())
                    }
                    .workspacePilotRowPress()
                    .accessibilityLabel("思考程度, \(WorkspacePilotReasoningEffort.resolve(controller.effort).shortLabel)")
                    .accessibilityIdentifier("model_thinking_submenu")
                }
                .transition(.asymmetric(
                    insertion: .move(edge: .leading).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity)
                ))
            }
        }
        .padding(.vertical, 9)
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(
                    colorScheme == .dark
                        ? Color(red: 0.08, green: 0.09, blue: 0.13).opacity(0.84)
                        : Color.white.opacity(0.90)
                )
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.10),
                lineWidth: 0.6
            )
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.50 : 0.16), radius: 24, x: 0, y: 12)
        .animation(reduceMotion ? nil : WorkspacePilotMotion.snappy, value: showThinkingSubmenu)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("model_picker_popover")
    }

    private func dismissModelPicker() {
        guard showModelPicker || showThinkingSubmenu else { return }
        WorkspacePilotMotion.perform(WorkspacePilotMotion.popover, reduceMotion: reduceMotion) {
            showModelPicker = false
            showThinkingSubmenu = false
        }
    }

    // MARK: - Pixel-Exact Reference 1 Empty Hero Canvas

    private var emptyHeroCanvas: some View {
        VStack(spacing: sizeClass == .regular ? 18 : 14) {
            Spacer(minLength: 10)

            WorkspacePilotCatSketchMark(size: sizeClass == .regular ? 72 : 62, palette: palette)

            Text("想討論甚麼新點子呢？")
                .font(.system(size: sizeClass == .regular ? 29 : 26, weight: .regular))
                .foregroundStyle(palette.primaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Spacer(minLength: 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            dismissKeyboard()
        }
    }

    // MARK: - Centered Native iOS 27 SDK Liquid Glass Segmented `對話 | 任務` Switcher

    private var composerTrackSwitcher: some View {
        Picker("模式", selection: $controller.composerTrack) {
            ForEach(WorkspacePilotComposerTrack.allCases) { track in
                Text(track.rawValue).tag(track)
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.regular)
        .labelsHidden()
        .frame(width: 156)
        .onChange(of: controller.composerTrack) { _, _ in
            WorkspacePilotHaptics.shared.tick()
        }
        .accessibilityIdentifier("composer_track_switcher")
    }

    // MARK: - Conversation Stream

    private func messageList(session: ChatSession) -> some View {
        let totalCount = session.messages.count
        let hiddenCount = max(0, totalCount - visibleMessageLimit)
        let displayedMessages = hiddenCount > 0 ? Array(session.messages.suffix(visibleMessageLimit)) : session.messages

        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 24) {
                    if hiddenCount > 0 {
                        Button {
                            WorkspacePilotHaptics.shared.tick()
                            visibleMessageLimit += 80
                        } label: {
                            Text("載入較早 \(hiddenCount) 則訊息")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.secondaryText)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(palette.secondarySurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("load_older_messages_button")
                    }

                    ForEach(displayedMessages) { msg in
                        MarkdownMessageView(
                            message: msg,
                            statusNote: controller.isStreaming(sessionID: session.id) && msg.id == session.messages.last?.id ? controller.statusNote(for: session.id) : nil,
                            isStreaming: controller.isStreaming(sessionID: session.id) && msg.id == session.messages.last?.id,
                            palette: palette,
                            onTapCitation: { activeCitation = $0 },
                            onRetry: {
                                guard !controller.isStreaming(sessionID: session.id) else { return }
                                if msg.id == session.messages.last?.id {
                                    controller.retryLastTurn(in: session.id)
                                } else if let source = session.messages.prefix(while: { $0.id != msg.id }).last(where: { $0.role == .user }) {
                                    controller.send(prompt: source.content, attachments: source.attachments ?? [], mode: source.mode ?? .standard)
                                }
                            },
                            onResume: (msg.canResume == true || msg.checkpointWireJSON != nil) ? {
                                controller.resumeInterruptedTurn(in: session.id, messageID: msg.id)
                            } : nil
                        )
                        .id(msg.id)
                    }

                    Color.clear
                        .frame(height: 24)
                        .id("bottom-anchor")
                }
                .frame(maxWidth: contentMaxWidth)
                .padding(.horizontal, sizeClass == .regular ? 32 : 18)
                .padding(.top, 18)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.top, for: .alignment)
            .workspacePilotScrollEdgeGlass(.top)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: ScrollViewportMetrics.self) { geo in
                let effectiveContainer = max(0, geo.containerSize.height - geo.contentInsets.top - geo.contentInsets.bottom)
                let maxOffset = max(-geo.contentInsets.top, geo.contentSize.height + geo.contentInsets.bottom - geo.containerSize.height)
                let near = (geo.contentSize.height <= effectiveContainer + 24) || ((maxOffset - geo.contentOffset.y) <= 150)
                return ScrollViewportMetrics(
                    contentHeight: geo.contentSize.height,
                    containerHeight: effectiveContainer,
                    nearBottom: near
                )
            } action: { _, metrics in
                scrollContentHeight = metrics.contentHeight
                scrollContainerHeight = metrics.containerHeight
                isNearBottom = metrics.nearBottom
                if snappedInitialBottomSessionID != session.id,
                   metrics.containerHeight > 0,
                   metrics.contentHeight > 0 {
                    snappedInitialBottomSessionID = session.id
                    if metrics.contentHeight > metrics.containerHeight + 8 {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
            }
            .onChange(of: session.messages.last?.content.count) { _, _ in
                guard isNearBottom else { return }
                let now = CACurrentMediaTime()
                guard now - lastStreamScrollAt >= 0.12 else { return }
                lastStreamScrollAt = now
                scrollToBottomIfOverflowing(proxy: proxy, animated: false)
            }
            .onChange(of: session.messages.last?.mediaItems.count) { _, _ in
                guard isNearBottom else { return }
                scrollToBottomIfOverflowing(proxy: proxy, animated: false)
            }
            .onChange(of: session.messages.last?.generatedFiles?.count) { _, _ in
                guard isNearBottom else { return }
                scrollToBottomIfOverflowing(proxy: proxy, animated: false)
            }
            .onChange(of: session.messages.last?.toolEvents.count) { _, _ in
                guard isNearBottom else { return }
                let now = CACurrentMediaTime()
                guard now - lastStreamScrollAt >= 0.12 else { return }
                lastStreamScrollAt = now
                scrollToBottomIfOverflowing(proxy: proxy, animated: false)
            }
            .onChange(of: session.messages.count) { _, _ in
                isNearBottom = true
                lastStreamScrollAt = CACurrentMediaTime()
                Task { @MainActor in
                    await Task.yield()
                    scrollToBottomIfOverflowing(proxy: proxy, animated: !reduceMotion)
                }
            }
        }
    }

    private func scrollToBottomIfOverflowing(proxy: ScrollViewProxy, animated: Bool) {
        guard scrollContainerHeight > 0,
              scrollContentHeight > scrollContainerHeight - 8 else { return }
        if animated && !reduceMotion {
            withAnimation(WorkspacePilotMotion.smooth) {
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("bottom-anchor", anchor: .bottom)
        }
    }

    private var agentBrowsingBanner: some View {
        Button {
            WorkspacePilotHaptics.shared.tap()
            controller.browser.isAgentTakeoverPresented = true
        } label: {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                Text("AI 正在瀏覽 · \(controller.browser.agentBannerTitle)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Text("查看畫面")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(palette.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(palette.kbPillBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.kbPillBorder, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Pixel-Exact Reference 1 Single-Row Floating Glass Pill Composer

    private var composerBar: some View {
        let activeStreaming = controller.isActiveSessionStreaming
        let canSend = !controller.importing && (!controller.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !controller.draft.files.isEmpty)
        let actionKey = activeStreaming ? "stop" : (canSend ? "send" : "voice")

        return VStack(spacing: 12) {
            if !hasMessages && !isVoiceOverlayActive {
                composerTrackSwitcher
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            if isVoiceOverlayActive {
                GeminiVoiceComposerContent(
                    audioLevel: dictation.audioLevel,
                    isTranscribing: dictation.isTranscribing,
                    liveTranscript: dictation.liveRecognizedText,
                    palette: palette,
                    onCancel: {
                        WorkspacePilotHaptics.shared.tick()
                        dictation.cancel(restoring: controller)
                    },
                    onFinish: {
                        WorkspacePilotHaptics.shared.tap()
                        Task { await dictation.finishAndTranscribe(controller) }
                    }
                )
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
                .frame(minHeight: 56)
                .workspacePilotGeminiComposerSurface(palette: palette, cornerRadius: 28)
                .overlay {
                    GeminiVoiceBorderOverlay(audioLevel: dictation.audioLevel, cornerRadius: 28)
                }
                .frame(maxWidth: contentMaxWidth)
                .padding(.horizontal, sizeClass == .regular ? 32 : 14)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
            } else {
                VStack(spacing: 6) {
                    draftHeader

                    HStack(alignment: .center, spacing: 6) {
                        // Left `+` opening Tools & Attachments bottom sheet
                        Button {
                            dismissKeyboard()
                            WorkspacePilotHaptics.shared.tick()
                            showToolsSheet = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 21, weight: .light))
                                .foregroundStyle(palette.primaryText)
                                .frame(width: 38, height: 38)
                                .contentShape(Circle())
                        }
                        .workspacePilotSpringPress(scale: 0.90)
                        .disabled(controller.importing)
                        .accessibilityLabel("加入附件及工具")
                        .accessibilityIdentifier("composer_plus_button")

                        // Native UIKit composer: plain Return adds newline, ⌘+Return sends, IME-safe
                        WorkspacePilotComposerTextView(
                            sessionID: controller.activeSessionID,
                            text: $controller.composerText,
                            placeholder: controller.composerTrack == .task ? "派發任務予 Workspace Pilot" : "問問 Workspace Pilot",
                            palette: palette,
                            isFocused: $composerFocused,
                            measuredHeight: $composerHeight,
                            onCommandSubmit: {
                                submitComposer()
                            }
                        )
                        .frame(height: composerHeight)

                        // Mic dictation icon
                        Button {
                            if dictation.isTranscribing { return }
                            if dictation.isListening {
                                Task { await dictation.finishAndTranscribe(controller) }
                            } else if dictation.active {
                                dictation.cancel(restoring: controller)
                            } else {
                                dismissModelPicker()
                                dismissKeyboard()
                                Task { await dictation.start(controller) }
                            }
                        } label: {
                            Image(systemName: "mic")
                                .font(.system(size: 18, weight: .regular))
                                .foregroundStyle(palette.primaryText)
                                .frame(width: 34, height: 34)
                        }
                        .workspacePilotSpringPress(scale: 0.90)
                        .accessibilityLabel("語音輸入")
                        .accessibilityIdentifier("composer_voice_button")

                        // Rightmost circle: Stop (streaming) / Blue Send (text ready) / Voice-Wave circle (idle)
                        ZStack {
                            if activeStreaming {
                                Button {
                                    dismissKeyboard()
                                    WorkspacePilotHaptics.shared.impact()
                                    controller.stopStreaming(sessionID: controller.activeSessionID)
                                } label: {
                                    Image(systemName: "stop.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 40, height: 40)
                                        .background(Color.red, in: Circle())
                                }
                                .workspacePilotSpringPress(scale: 0.90)
                                .transition(.scale(scale: 0.72).combined(with: .opacity))
                                .accessibilityLabel("停止生成")
                            } else if canSend {
                                Button {
                                    submitComposer()
                                } label: {
                                    Image(systemName: "arrow.up")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 40, height: 40)
                                        .background(palette.googleBluePill, in: Circle())
                                }
                                .workspacePilotSpringPress(scale: 0.90)
                                .transition(.scale(scale: 0.72).combined(with: .opacity))
                                .accessibilityLabel("傳送")
                                .accessibilityIdentifier("composer_send_button")
                            } else {
                                Button {
                                    dismissModelPicker()
                                    dismissKeyboard()
                                    Task { await dictation.start(controller) }
                                } label: {
                                    WorkspacePilotGeminiVoiceWaveIcon(color: palette.primaryText)
                                        .frame(width: 40, height: 40)
                                        .background(
                                            colorScheme == .dark
                                                ? Color(red: 0.12, green: 0.22, blue: 0.52).opacity(0.55)
                                                : Color.black.opacity(0.06),
                                            in: Circle()
                                        )
                                        .overlay(
                                            Circle().strokeBorder(
                                                colorScheme == .dark ? Color.clear : Color.black.opacity(0.08),
                                                lineWidth: 0.6
                                            )
                                        )
                                }
                                .workspacePilotSpringPress(scale: 0.90)
                                .transition(.scale(scale: 0.72).combined(with: .opacity))
                                .accessibilityLabel("即時語音輸入")
                                .accessibilityIdentifier("composer_live_voice_button")
                            }
                        }
                        .frame(width: 40, height: 40)
                        .animation(reduceMotion ? nil : WorkspacePilotMotion.bouncy, value: actionKey)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
                .frame(minHeight: 56)
                .workspacePilotGeminiComposerSurface(palette: palette, cornerRadius: 28)
                .frame(maxWidth: contentMaxWidth)
                .padding(.horizontal, sizeClass == .regular ? 32 : 14)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
            }
        }
        .animation(reduceMotion ? nil : WorkspacePilotMotion.smooth, value: isVoiceOverlayActive)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background {
            if hasMessages {
                LinearGradient(
                    stops: [
                        .init(color: palette.background.opacity(0.0), location: 0.0),
                        .init(color: palette.background.opacity(0.86), location: 0.18),
                        .init(color: palette.background, location: 0.28),
                        .init(color: palette.background, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private var draftHeader: some View {
        if controller.importing { ProgressView("正在匯入…").font(.caption) }
        if controller.draft.mode != .standard || !controller.draft.files.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    if controller.draft.mode != .standard {
                        Button {
                            WorkspacePilotHaptics.shared.tick()
                            controller.draft.mode = .standard
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: controller.draft.mode == .search ? "globe" : "wand.and.stars")
                                    .font(.caption2.weight(.semibold))
                                Text(controller.draft.mode.rawValue)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption2)
                                    .opacity(0.75)
                            }
                            .foregroundStyle(palette.kbPillForeground)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.kbPillBackground, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.kbPillBorder, lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                    ForEach(controller.draft.files) { file in
                        Button {
                            WorkspacePilotHaptics.shared.tick()
                            controller.draft.files.removeAll { $0.id == file.id }
                            controller.removeUnused([file])
                        } label: {
                            HStack(spacing: 6) {
                                if file.isImage, let thumb = WorkspacePilotThumbnailCache.image(atPath: file.url.path, maxPixelSize: 80) {
                                    Image(uiImage: thumb)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 20, height: 20)
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                } else {
                                    Image(systemName: file.isImage ? "photo" : "doc.text")
                                        .font(.caption2.weight(.semibold))
                                }
                                Text(file.fileName)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: 160, alignment: .leading)
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption2)
                                    .opacity(0.75)
                            }
                            .foregroundStyle(palette.kbPillForeground)
                            .padding(.horizontal, file.isImage ? 6 : 10)
                            .padding(.vertical, 5)
                            .background(palette.kbPillBackground, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.kbPillBorder, lineWidth: 0.6))
                        }
                        .workspacePilotSpringPress(scale: 0.94)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                        .accessibilityLabel("移除 \(file.fileName)")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .animation(reduceMotion ? nil : WorkspacePilotMotion.snappy, value: controller.draft.files.count)
            .animation(reduceMotion ? nil : WorkspacePilotMotion.snappy, value: controller.draft.mode)
        }
    }

    private func submitComposer() {
        guard !controller.isActiveSessionStreaming, !controller.importing else { return }
        if let composer = activeComposerTextView() {
            let committed = composer.commitMarkedTextIfNeeded()
            if controller.composerText != committed {
                controller.composerText = committed
            }
        }
        dictation.cancel()
        if sizeClass != .regular {
            dismissKeyboard()
        }
        controller.sendCurrentComposer()
        composerHeight = 36
    }

    private func activeComposerTextView() -> WorkspacePilotComposerUITextView? {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.isKeyWindow {
                if let found = findFirstResponder(in: window) as? WorkspacePilotComposerUITextView {
                    return found
                }
            }
        }
        return nil
    }

    private func findFirstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for sub in view.subviews {
            if let found = findFirstResponder(in: sub) { return found }
        }
        return nil
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty, !controller.importing, let id = controller.activeSessionID else { return }
        controller.importing = true
        defer { pickedPhotos = []; controller.importing = false }
        let remaining = max(0, ChatAttachment.limit - (controller.drafts[id]?.files.count ?? 0))
        guard remaining > 0 else {
            controller.importError = "每次只可加入 \(ChatAttachment.limit) 個附件。"
            return
        }
        for item in items.prefix(remaining) {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw WorkspaceError("無法讀取所選圖片。")
                }
                let nextIndex = (controller.drafts[id]?.files.count ?? 0) + 1
                let name = "相片 \(nextIndex).jpg"
                let file = try await AttachmentStore.shared.prepare(data, name: name, type: .image)
                controller.add(file, to: id)
            } catch { controller.importError = error.localizedDescription }
        }
    }

    private func attemptPendingAutoFocus(delayMs: Int) {
        let token = controller.composerFocusRequestToken
        guard token > lastHandledFocusToken, canAutoFocusComposer else { return }
        scheduleComposerAutoFocus(token: token, delayMs: delayMs)
    }

    private func scheduleComposerAutoFocus(token: UInt64, delayMs: Int) {
        autoFocusTask?.cancel()
        guard canAutoFocusComposer else { return }
        autoFocusTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, canAutoFocusComposer else { return }
            lastHandledFocusToken = token
            composerFocused = true
        }
    }

    private func dismissKeyboard() {
        autoFocusTask?.cancel()
        lastHandledFocusToken = controller.composerFocusRequestToken
        composerFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

// MARK: - `+` Attachments & Tools Sheet

private struct GeminiPlusToolsSheet: View {
    @Bindable var controller: AppController
    let palette: WorkspacePilotPalette
    let onPickPhotos: () -> Void
    let onPickFiles: () -> Void
    let onOpenWorkspace: () -> Void
    let onOpenSchedules: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                quickTile(
                    icon: "photo.on.rectangle",
                    title: "相片",
                    disabled: controller.draft.files.count >= ChatAttachment.limit,
                    action: onPickPhotos
                )
                quickTile(
                    icon: "doc.badge.plus",
                    title: "檔案",
                    disabled: controller.draft.files.count >= ChatAttachment.limit,
                    action: onPickFiles
                )
                quickTile(
                    icon: "folder",
                    title: "工作區",
                    disabled: false,
                    action: onOpenWorkspace
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("工具與模式")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.leading, 6)

                VStack(spacing: 0) {
                    modeRow(
                        icon: "globe",
                        tint: colorScheme == .dark ? Color(red: 0.506, green: 0.788, blue: 0.584) : Color(red: 0.094, green: 0.502, blue: 0.220),
                        title: "聯網搜尋",
                        subtitle: "實時搜尋公開網頁與新聞",
                        active: controller.draft.mode == .search
                    ) {
                        WorkspacePilotHaptics.shared.tick()
                        controller.draft.mode = (controller.draft.mode == .search) ? .standard : .search
                        dismiss()
                    }

                    Divider().overlay(palette.hairline).padding(.leading, 58)

                    modeRow(
                        icon: "wand.and.stars",
                        tint: colorScheme == .dark ? Color(red: 0.773, green: 0.541, blue: 0.976) : Color(red: 0.576, green: 0.204, blue: 0.902),
                        title: "生成圖片",
                        subtitle: "GPT Image 2.6 直出高清視覺海報",
                        active: controller.draft.mode == .image
                    ) {
                        WorkspacePilotHaptics.shared.tick()
                        controller.draft.mode = (controller.draft.mode == .image) ? .standard : .image
                        dismiss()
                    }

                    Divider().overlay(palette.hairline).padding(.leading, 58)

                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        onOpenSchedules()
                    } label: {
                        HStack(spacing: 12) {
                            toolIcon("clock", tint: colorScheme == .dark ? Color(red: 0.949, green: 0.545, blue: 0.510) : Color(red: 0.851, green: 0.188, blue: 0.145))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已排定任務")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                Text("管理本機排程與提醒")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .background(palette.elevatedCard, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 0.6)
                )
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .background(palette.background.ignoresSafeArea())
        .presentationDetents([.height(488), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .accessibilityIdentifier("gemini_tools_sheet")
    }

    private func quickTile(icon: String, title: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            WorkspacePilotHaptics.shared.tick()
            action()
        } label: {
            VStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(disabled ? palette.secondaryText.opacity(0.5) : palette.primaryText)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(disabled ? palette.secondaryText.opacity(0.5) : palette.primaryText)
            }
            .frame(maxWidth: .infinity, minHeight: 82)
            .background(palette.elevatedCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 0.6)
            )
        }
        .workspacePilotSpringPress(scale: 0.95)
        .disabled(disabled)
    }

    private func toolIcon(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 32, height: 32)
            .background(
                tint.opacity(colorScheme == .dark ? 0.16 : 0.11),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
    }

    private func modeRow(icon: String, tint: Color, title: String, subtitle: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                toolIcon(icon, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(active ? palette.googleBluePill : palette.secondaryText.opacity(0.45))
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .workspacePilotRowPress()
    }
}

private struct CitationDetailSheet: View {
    let citation: KBCitation
    let palette: WorkspacePilotPalette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Text("來源 [\(citation.index)]")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.kbPillForeground)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(palette.kbPillBackground, in: Capsule())
                        if !citation.locator.isEmpty {
                            Text(citation.locator)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    Text(citation.title)
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                    Divider()
                    Text(citation.snippet)
                        .font(.body)
                        .foregroundStyle(palette.primaryText)
                        .textSelection(.enabled)
                        .lineSpacing(5)
                }
                .padding(18)
            }
            .background(palette.background)
            .navigationTitle("知識庫來源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(palette.accent)
                }
            }
        }
    }
}

// MARK: - Ephemeral `/btw` Temporary Branch Chat Sheet

private struct TemporaryBranchChatSheet: View {
    @Bindable var controller: AppController
    let palette: WorkspacePilotPalette

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inputText = ""
    @State private var activeCitation: KBCitation?
    @State private var tempContentHeight: CGFloat = 0
    @State private var tempContainerHeight: CGFloat = 0
    @FocusState private var inputFocused: Bool

    private var branch: TemporaryBranchSession? { controller.temporaryBranch }

    var body: some View {
        let current = branch
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                WorkspacePilotDashedComposeIcon(color: palette.primaryText)
                    .frame(width: 34, height: 34)
                    .background(palette.secondarySurface, in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text("臨時對話")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    if let current, !current.inheritedContext.isEmpty {
                        Text("基於「\(current.parentTitle)」分支提問 · 不影響主會話")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    } else {
                        Text("無痕臨時對話 · 關閉即銷毀，不寫入歷史")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if let current, !current.messages.isEmpty {
                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        controller.clearTemporaryBranchMessages()
                    } label: {
                        Text("清除")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.secondarySurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("temp_branch_clear_button")
                }

                Button {
                    WorkspacePilotHaptics.shared.tick()
                    controller.closeTemporaryBranch()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .frame(width: 34, height: 34)
                        .workspacePilotGeminiGlassCircle(interactive: true)
                }
                .workspacePilotSpringPress()
                .accessibilityLabel("關閉臨時對話")
                .accessibilityIdentifier("temp_branch_close_button")
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 12)

            Divider().overlay(palette.hairline)

            // Body
            if let current, !current.messages.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 20) {
                            ForEach(current.messages) { msg in
                                MarkdownMessageView(
                                    message: msg,
                                    statusNote: current.isStreaming && msg.id == current.messages.last?.id ? current.statusNote : nil,
                                    isStreaming: current.isStreaming && msg.id == current.messages.last?.id,
                                    palette: palette,
                                    onTapCitation: { activeCitation = $0 },
                                    onRetry: {
                                        controller.retryTemporaryBranchLastTurn()
                                    },
                                    onResume: nil
                                )
                                .id(msg.id)
                            }
                            Color.clear.frame(height: 16).id("temp-bottom-anchor")
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                    }
                    .defaultScrollAnchor(.top, for: .alignment)
                    .scrollDismissesKeyboard(.interactively)
                    .onScrollGeometryChange(for: CGSize.self) { geo in
                        CGSize(width: geo.containerSize.height, height: geo.contentSize.height)
                    } action: { _, sizes in
                        tempContainerHeight = sizes.width
                        tempContentHeight = sizes.height
                    }
                    .onChange(of: current.messages.last?.content.count) { _, _ in
                        guard tempContainerHeight > 0, tempContentHeight > tempContainerHeight - 8 else { return }
                        proxy.scrollTo("temp-bottom-anchor", anchor: .bottom)
                    }
                    .onChange(of: current.messages.count) { _, _ in
                        Task { @MainActor in
                            await Task.yield()
                            guard tempContainerHeight > 0, tempContentHeight > tempContainerHeight - 8 else { return }
                            WorkspacePilotMotion.perform(WorkspacePilotMotion.smooth, reduceMotion: reduceMotion) {
                                proxy.scrollTo("temp-bottom-anchor", anchor: .bottom)
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 14) {
                    Spacer()
                    WorkspacePilotCatSketchMark(size: 46, palette: palette)
                        .opacity(0.85)
                    Text("隨時插話，不打亂主對話")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                    Text("如同 /btw 分支提問：系統只會讀取目前主會話的語境與知識庫作答，所有問答均只保留於記憶體，關閉後立即清除。")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .lineSpacing(4)
                        .padding(.horizontal, 28)
                    if let current, !current.inheritedContext.isEmpty {
                        Label("已唯讀載入主會話 \(current.inheritedContext.count) 則語境", systemImage: "arrow.branch")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.kbPillForeground)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(palette.kbPillBackground, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.kbPillBorder, lineWidth: 0.6))
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { inputFocused = false }
            }

            // Bottom Composer Pill
            let canSend = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isStreaming = current?.isStreaming ?? false
            HStack(spacing: 8) {
                TextField(
                    "",
                    text: $inputText,
                    prompt: Text((current?.inheritedContext.isEmpty ?? true) ? "無痕臨時提問…" : "針對目前對話臨時提問…")
                        .foregroundStyle(palette.secondaryText.opacity(0.88)),
                    axis: .vertical
                )
                .font(.system(size: 16))
                .foregroundStyle(palette.primaryText)
                .tint(palette.googleBluePill)
                .lineLimit(1...4)
                .focused($inputFocused)
                .submitLabel(.send)
                .onSubmit { submit() }
                .padding(.leading, 10)
                .padding(.vertical, 6)
                .accessibilityIdentifier("temp_branch_input")

                Button {
                    if isStreaming {
                        WorkspacePilotHaptics.shared.tap()
                        controller.stopTemporaryBranchStreaming()
                    } else {
                        submit()
                    }
                } label: {
                    Image(systemName: isStreaming ? "stop.fill" : "arrow.up")
                        .font(.system(size: isStreaming ? 13 : 16, weight: .bold))
                        .foregroundStyle(isStreaming || canSend ? Color.white : palette.secondaryText)
                        .frame(width: 36, height: 36)
                        .background(
                            (isStreaming || canSend)
                                ? palette.googleBluePill
                                : (colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)),
                            in: Circle()
                        )
                }
                .workspacePilotSpringPress()
                .disabled(!isStreaming && !canSend)
                .accessibilityLabel(isStreaming ? "停止回覆" : "傳送臨時問題")
                .accessibilityIdentifier("temp_branch_send_button")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 50)
            .workspacePilotGeminiComposerSurface(palette: palette, cornerRadius: 25)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 14)
        }
        .background(palette.background.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("temp_branch_chat_sheet")
        .sheet(item: $activeCitation) { cite in
            CitationDetailSheet(citation: cite, palette: palette)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
        .onAppear {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(260))
                inputFocused = true
            }
        }
    }

    private func submit() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        WorkspacePilotHaptics.shared.tap()
        inputText = ""
        controller.sendTemporaryBranchMessage(trimmed)
    }
}
