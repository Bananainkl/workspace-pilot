import QuickLook
import SwiftUI
import UIKit

/// Native iOS & iPadOS 27 Pixel-Exact Google Gemini Adaptive Shell (matches Reference 2):
/// - Compact (iPhone): Stationary `ChatView` at `x = 0` with a full-screen pure `#000000` (Light: `#FFFFFF`)
///   overlay menu carrying `Workspace Pilot`, merged glass `[🔍 ✕]` pill, 4 ultra-clean hub rows, `全部` + filter
///   funnel, divider-free chat list with right-aligned outline pin icons, floating bottom-left glass gear
///   button, and floating bottom-right Google Blue `[✎ 對話]` capsule.
/// - Regular (iPad): Balanced `NavigationSplitView` hosting the identical Gemini menu in the sidebar.
struct RootShellView: View {
    @Bindable var controller: AppController

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var dragTranslation: CGFloat = 0
    @State private var renameID: UUID?
    @State private var newTitle = ""
    @State private var deleting: ChatSession?
    @State private var isSearchActive = false
    @FocusState private var sidebarSearchFocused: Bool

    private var palette: WorkspacePilotPalette {
        WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast)
    }

    var body: some View {
        Group {
            if sizeClass == .regular {
                iPadSplitShell
            } else {
                iPhoneMenuShell
            }
        }
        .tint(palette.accent)
        .allowsHitTesting(controller.ready)
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                Task {
                    await controller.receiveShares()
                    controller.handleSceneDidBecomeActive()
                }
            }
        }
        .onChange(of: sizeClass) { _, next in
            if next == .regular {
                controller.isDrawerOpen = false
                sidebarSearchFocused = false
                isSearchActive = false
            }
        }
        .onChange(of: controller.isDrawerOpen) { _, open in
            if !open {
                sidebarSearchFocused = false
                isSearchActive = false
                dragTranslation = 0
            }
        }
        .alert("重新命名", isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } })) {
            TextField("對話名稱", text: $newTitle)
            Button("儲存") {
                if let id = renameID { controller.updateSession(id, title: newTitle) }
            }.disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $controller.isSettingsPresented) {
            NavigationStack {
                SettingsView(controller: controller, isEmbeddedInTab: false)
            }
            .presentationDragIndicator(.visible)
            .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
        .sheet(isPresented: $controller.workspacePresented) {
            WorkspaceView(controller: controller, isModal: true)
                .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
        .sheet(isPresented: $controller.schedulesPresented) {
            SchedulesView(controller: controller, isPushed: false)
                .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
        .sheet(isPresented: $controller.longTermMemoryPresented) {
            NavigationStack {
                LongTermMemoryView(controller: controller, isModal: true)
            }
            .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
        .sheet(isPresented: $controller.skillsPresented) {
            NavigationStack {
                GeminiSkillsSheet(controller: controller)
            }
            .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
        .sheet(isPresented: Bindable(controller.browser).isAgentTakeoverPresented) {
            AgentBrowserTakeoverSheet(browser: controller.browser)
                .presentationSizing(.page)
                .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
        .sheet(item: Bindable(controller.browser).previewURL) { url in
            LinkPreviewSheet(url: url) { targetURL in
                controller.isDrawerOpen = false
                controller.send(prompt: "請用內置瀏覽器開啟 \(targetURL.absoluteString) 並幫我讀取總結頁面要點。")
            }
            .presentationSizing(.page)
            .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
        .sheet(item: $deleting) { session in
            WorkspacePilotDestructiveConfirmSheet(
                icon: "trash.circle.fill",
                title: "刪除對話及其附件？",
                message: "「\(session.title)」中的 \(session.messages.count) 則訊息與本地附件將被永久移除。",
                confirmTitle: "刪除對話及附件",
                cancelTitle: "取消"
            ) {
                controller.deleteSession(session.id)
            }
            .preferredColorScheme(controller.appearanceMode.colorScheme)
        }
    }

    // MARK: - iPadOS Balanced Split View Shell

    private var iPadSplitShell: some View {
        let visibility = Binding<NavigationSplitViewVisibility>(
            get: { controller.isIPadSidebarVisible ? .all : .detailOnly },
            set: { next in
                controller.isIPadSidebarVisible = (next != .detailOnly)
            }
        )
        return NavigationSplitView(columnVisibility: visibility) {
            GeminiMenuContent(
                controller: controller,
                palette: palette,
                isFullScreenOverlay: false,
                isSearchActive: $isSearchActive,
                searchFocused: $sidebarSearchFocused,
                onDismissMenu: {
                    sidebarSearchFocused = false
                    isSearchActive = false
                    controller.searchFilter = ""
                    resignResponder()
                    WorkspacePilotMotion.perform(WorkspacePilotMotion.drawer, reduceMotion: reduceMotion) {
                        controller.isIPadSidebarVisible = false
                    }
                },
                onRequestRename: { session in
                    newTitle = session.title
                    renameID = session.id
                },
                onRequestDelete: { session in
                    deleting = session
                }
            )
            .background(palette.drawerSurface.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        } detail: {
            NavigationStack {
                ChatView(
                    controller: controller,
                    onToggleDrawer: {
                        resignResponder()
                        WorkspacePilotMotion.perform(WorkspacePilotMotion.drawer, reduceMotion: reduceMotion) {
                            controller.toggleSidebar(isRegularWidth: true)
                        }
                    },
                    showTrailingNewChat: true
                )
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    // MARK: - iPhone Full-Screen Pure Black Navigation Menu Shell (Reference 2)

    private var iPhoneMenuShell: some View {
        GeometryReader { geo in
            let menuWidth = geo.size.width
            let closedOffset = -menuWidth
            let baseOffset: CGFloat = controller.isDrawerOpen ? 0 : closedOffset
            let rawOffset = baseOffset + dragTranslation
            let currentOffset: CGFloat = {
                if rawOffset > 0 {
                    return WorkspacePilotMotion.rubberband(rawOffset, dimension: menuWidth, constant: 0.28)
                }
                return max(closedOffset, rawOffset)
            }()
            let progress = max(0, min(1, 1 + (currentOffset / max(1, menuWidth))))

            ZStack(alignment: .leading) {
                NavigationStack {
                    ChatView(
                        controller: controller,
                        onToggleDrawer: {
                            resignResponder()
                            WorkspacePilotMotion.perform(WorkspacePilotMotion.drawer, reduceMotion: reduceMotion) {
                                controller.isDrawerOpen.toggle()
                            }
                        },
                        showTrailingNewChat: true
                    )
                }
                .scaleEffect(reduceMotion ? 1.0 : (1.0 - 0.025 * progress), anchor: .trailing)
                .offset(x: reduceMotion ? 0 : progress * 24)
                .allowsHitTesting(!controller.isDrawerOpen)
                .accessibilityHidden(controller.isDrawerOpen)

                if progress > 0.001 {
                    Color.black.opacity(0.28 * progress)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                // Full-screen pure OLED black (Light: white) menu matching Reference 2
                GeminiMenuContent(
                    controller: controller,
                    palette: palette,
                    isFullScreenOverlay: true,
                    isSearchActive: $isSearchActive,
                    searchFocused: $sidebarSearchFocused,
                    onDismissMenu: closeMenu,
                    onRequestRename: { session in
                        newTitle = session.title
                        renameID = session.id
                    },
                    onRequestDelete: { session in
                        deleting = session
                    }
                )
                .frame(width: menuWidth)
                .frame(maxHeight: .infinity)
                .background {
                    palette.drawerSurface
                        .ignoresSafeArea(.container, edges: .vertical)
                }
                .shadow(
                    color: Color.black.opacity(progress > 0.01 && progress < 0.99 ? 0.32 * progress : 0),
                    radius: 22,
                    x: 8,
                    y: 0
                )
                .offset(x: currentOffset)
                .allowsHitTesting(controller.isDrawerOpen || progress > 0.1)
                .accessibilityElement(children: .contain)
                .accessibilityHidden(!controller.isDrawerOpen && progress < 0.1)
                .accessibilityIdentifier("left_side_drawer")
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 16, coordinateSpace: .local)
                    .onChanged { value in
                        let startX = value.startLocation.x
                        let tx = value.translation.width
                        let ty = value.translation.height
                        guard abs(tx) > abs(ty) * 1.35 else { return }
                        if !controller.isDrawerOpen {
                            guard startX <= 28 && tx > 0 else { return }
                            resignResponder()
                            dragTranslation = tx
                        } else if tx < 0 {
                            sidebarSearchFocused = false
                            dragTranslation = tx
                        }
                    }
                    .onEnded { value in
                        let started = dragTranslation != 0
                        guard started else { return }
                        let tx = value.translation.width
                        let predicted = value.predictedEndTranslation.width
                        let shouldOpen: Bool
                        if !controller.isDrawerOpen {
                            shouldOpen = tx > menuWidth * 0.25 || predicted > menuWidth * 0.45
                        } else {
                            shouldOpen = !(tx < -menuWidth * 0.22 || predicted < -menuWidth * 0.40)
                        }
                        WorkspacePilotMotion.perform(WorkspacePilotMotion.drawer, reduceMotion: reduceMotion) {
                            controller.isDrawerOpen = shouldOpen
                            dragTranslation = 0
                        }
                    }
            )
        }
    }

    private func closeMenu() {
        sidebarSearchFocused = false
        isSearchActive = false
        controller.searchFilter = ""
        resignResponder()
        WorkspacePilotMotion.perform(WorkspacePilotMotion.drawer, reduceMotion: reduceMotion) {
            controller.isDrawerOpen = false
            dragTranslation = 0
        }
    }

    private func resignResponder() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

// MARK: - Shared Pixel-Exact Reference 2 Menu Content

private struct GeminiMenuContent: View {
    @Bindable var controller: AppController
    let palette: WorkspacePilotPalette
    let isFullScreenOverlay: Bool
    @Binding var isSearchActive: Bool
    var searchFocused: FocusState<Bool>.Binding
    let onDismissMenu: () -> Void
    let onRequestRename: (ChatSession) -> Void
    let onRequestDelete: (ChatSession) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var displayedSessions: [ChatSession] {
        let base = controller.filteredSessions
        if isSearchActive { return base }
        return controller.pinnedOnlyFilter ? base.filter(\.pinned) : base
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    .padding(.bottom, isSearchActive ? 12 : 18)

                List {
                    if !isSearchActive {
                        Section {
                            menuHubRow(icon: "square.grid.2x2", title: "項目與檔案") {
                                resignKeyboard()
                                onDismissMenu()
                                controller.workspacePresented = true
                            }
                            menuHubRow(icon: "clock", title: "已排定") {
                                resignKeyboard()
                                onDismissMenu()
                                controller.schedulesPresented = true
                            }
                            menuHubRow(icon: "hexagon", title: "自訂技能", centerDot: true) {
                                resignKeyboard()
                                onDismissMenu()
                                controller.skillsPresented = true
                            }
                            menuHubRow(icon: "book.pages", title: "長期記憶") {
                                resignKeyboard()
                                onDismissMenu()
                                controller.longTermMemoryPresented = true
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }

                    Section {
                        sectionHeader
                            .listRowInsets(EdgeInsets(top: isSearchActive ? 10 : 30, leading: 20, bottom: 12, trailing: 20))
                        if displayedSessions.isEmpty {
                            Text(isSearchActive ? "找不到符合的對話" : (controller.pinnedOnlyFilter ? "暫無已置頂的對話" : "暫無對話"))
                                .font(.system(size: 15))
                                .foregroundStyle(palette.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 18)
                                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        } else {
                            ForEach(displayedSessions) { session in
                                sessionRow(session)
                                    .listRowInsets(EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10))
                            }
                        }
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .contentMargins(.bottom, isSearchActive ? 24 : 108, for: .scrollContent)
                .environment(\.defaultMinListRowHeight, 52)
                .animation(reduceMotion ? nil : WorkspacePilotMotion.snappy, value: displayedSessions.map(\.id))
            }

            if !isSearchActive {
                bottomFloatingControls
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : WorkspacePilotMotion.snappy, value: isSearchActive)
        .background(palette.drawerSurface.ignoresSafeArea())
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            if isSearchActive {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(palette.secondaryText)
                    TextField(
                        "",
                        text: $controller.searchFilter,
                        prompt: Text("搜尋對話").foregroundStyle(palette.secondaryText)
                    )
                    .font(.system(size: 16))
                    .foregroundStyle(palette.primaryText)
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .focused(searchFocused)
                    .submitLabel(.search)
                    .accessibilityIdentifier("drawer_search_input")

                    if !controller.searchFilter.isEmpty {
                        Button {
                            controller.searchFilter = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜尋")
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(
                    colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06),
                    in: Capsule()
                )
                .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 0.6))

                Button {
                    controller.searchFilter = ""
                    searchFocused.wrappedValue = false
                    resignKeyboard()
                    withAnimation(WorkspacePilotMotion.snappy) {
                        isSearchActive = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .frame(width: 44, height: 44)
                        .workspacePilotGeminiGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消搜尋")
            } else {
                Text("Workspace Pilot")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(palette.primaryText)

                Spacer()

                // Merged translucent glass pill containing `[🔍  ✕]` matching Reference 2
                HStack(spacing: 4) {
                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        withAnimation(WorkspacePilotMotion.snappy) {
                            isSearchActive = true
                        }
                        Task {
                            try? await Task.sleep(for: .milliseconds(80))
                            searchFocused.wrappedValue = true
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(palette.primaryText)
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("搜尋對話")
                    .accessibilityIdentifier("drawer_search_toggle")
                    .workspacePilotSpringPress(scale: 0.90)

                    Button {
                        WorkspacePilotHaptics.shared.tick()
                        onDismissMenu()
                    } label: {
                        Image(systemName: isFullScreenOverlay ? "xmark" : "sidebar.left")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(palette.primaryText)
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                    }
                    .workspacePilotSpringPress(scale: 0.90)
                    .accessibilityLabel(isFullScreenOverlay ? "關閉側邊欄" : "收合側邊欄")
                    .accessibilityIdentifier("drawer_close_button")
                }
                .padding(.horizontal, 4)
                .frame(height: 44)
                .modifier(WorkspacePilotGeminiGlassCapsuleModifier())
            }
        }
        .animation(WorkspacePilotMotion.snappy, value: isSearchActive)
    }

    private func menuHubRow(
        icon: String,
        title: String,
        centerDot: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            WorkspacePilotHaptics.shared.tick()
            action()
        } label: {
            HStack(spacing: 16) {
                ZStack {
                    Image(systemName: icon)
                        .font(.system(size: 19, weight: .light))
                        .foregroundStyle(palette.primaryText)
                    if centerDot {
                        Circle()
                            .stroke(palette.primaryText, lineWidth: 1.4)
                            .frame(width: 6.5, height: 6.5)
                    }
                }
                .frame(width: 26, height: 26, alignment: .center)

                Text(title)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .workspacePilotRowPress()
    }

    private var sectionHeader: some View {
        HStack {
            Text(isSearchActive ? "搜尋結果" : (controller.pinnedOnlyFilter ? "已置頂" : "全部"))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .textCase(nil)

            Spacer()

            if !isSearchActive {
                Button {
                    WorkspacePilotHaptics.shared.tick()
                    WorkspacePilotMotion.perform(WorkspacePilotMotion.snappy, reduceMotion: reduceMotion) {
                        controller.pinnedOnlyFilter.toggle()
                    }
                } label: {
                    WorkspacePilotFunnelOutlineIcon(
                        color: controller.pinnedOnlyFilter ? palette.googleBluePill : palette.secondaryText
                    )
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
                }
                .workspacePilotSpringPress(scale: 0.90)
                .accessibilityLabel(controller.pinnedOnlyFilter ? "顯示全部對話" : "只看已置頂")
                .accessibilityIdentifier("drawer_filter_button")
            }
        }
    }

    private func sessionRow(_ session: ChatSession) -> some View {
        let isSelected = session.id == controller.activeSessionID
        return Button {
            searchFocused.wrappedValue = false
            resignKeyboard()
            onDismissMenu()
            controller.selectSession(session.id)
        } label: {
            HStack(spacing: 12) {
                Text(session.title)
                    .font(.system(size: 16.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(session.pinned ? 2 : 1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 8)

                if controller.isStreaming(sessionID: session.id) {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("正在生成")
                }

                if session.pinned {
                    WorkspacePilotPinOutlineIcon(color: palette.secondaryText.opacity(0.88))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .background(
                isSelected
                    ? (colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06))
                    : Color.clear,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .workspacePilotRowPress()
        .accessibilityIdentifier("session_row_\(session.id.uuidString)")
        .contextMenu {
            Button(session.pinned ? "取消置頂" : "置頂", systemImage: session.pinned ? "pin.slash" : "pin") {
                controller.updateSession(session.id, pinned: !session.pinned)
            }
            Button("重新命名", systemImage: "pencil") {
                onRequestRename(session)
            }
            ShareLink(item: session.transcript) {
                Label("分享對話", systemImage: "square.and.arrow.up")
            }
            Divider()
            Button("刪除", systemImage: "trash", role: .destructive) {
                onRequestDelete(session)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // Do NOT use role: .destructive here: iOS 27 UICollectionView assumes immediate
            // synchronous row removal and throws SIGABRT when presenting a confirmation sheet.
            Button {
                onRequestDelete(session)
            } label: {
                Label("刪除", systemImage: "trash")
            }
            .tint(.red)
        }
    }

    private var bottomFloatingControls: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 36)
            HStack {
                Button {
                    WorkspacePilotHaptics.shared.tick()
                    searchFocused.wrappedValue = false
                    resignKeyboard()
                    onDismissMenu()
                    controller.isSettingsPresented = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 21, weight: .regular))
                        .foregroundStyle(palette.primaryText)
                        .frame(width: 48, height: 48)
                        .workspacePilotGeminiGlassCircle(interactive: true)
                }
                .workspacePilotSpringPress()
                .accessibilityLabel("設定")
                .accessibilityIdentifier("drawer_settings_button")

                Spacer()

                Button {
                    WorkspacePilotHaptics.shared.tap()
                    searchFocused.wrappedValue = false
                    resignKeyboard()
                    onDismissMenu()
                    controller.createNewSession()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 16, weight: .semibold))
                        Text("對話")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .frame(height: 48)
                    .background(palette.googleBluePill, in: Capsule())
                    .shadow(color: palette.googleBluePill.opacity(0.35), radius: 12, y: 4)
                }
                .workspacePilotSpringPress(scale: 0.94)
                .accessibilityLabel("新建對話")
                .accessibilityIdentifier("drawer_new_chat_button")
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .background {
            LinearGradient(
                stops: [
                    .init(color: palette.drawerSurface.opacity(0.0), location: 0.0),
                    .init(color: palette.drawerSurface.opacity(0.95), location: 0.34),
                    .init(color: palette.drawerSurface, location: 0.48),
                    .init(color: palette.drawerSurface, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
    }

    private func resignKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private struct WorkspacePilotGeminiGlassCapsuleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isDark = (colorScheme == .dark)
        let rim = LinearGradient(
            stops: [
                .init(color: Color.white.opacity(isDark ? 0.34 : 0.72), location: 0.0),
                .init(color: Color.white.opacity(isDark ? 0.08 : 0.18), location: 0.5),
                .init(color: Color.white.opacity(isDark ? 0.22 : 0.42), location: 1.0),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .overlay {
                    if contrast == .increased {
                        Capsule().strokeBorder(isDark ? Color.white : Color.black, lineWidth: 1.0)
                    } else {
                        Capsule().strokeBorder(rim, lineWidth: 0.65)
                    }
                }
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(rim, lineWidth: 0.65) }
        }
    }
}

private struct GeminiSkillsSheet: View {
    @Bindable var controller: AppController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: WorkspacePilotPalette {
        WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast)
    }

    var body: some View {
        List(BuiltInSkill.catalog) { skill in
            let tint = skill.geminiAccentColor(for: colorScheme)
            Button {
                WorkspacePilotHaptics.shared.tap()
                controller.composerText += (controller.composerText.isEmpty ? "" : "\n") + skill.starterPrompt
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: skill.symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                        .frame(width: 36, height: 36)
                        .background(
                            tint.opacity(colorScheme == .dark ? 0.16 : 0.11),
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(skill.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                        Text(skill.subtitle)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryText.opacity(0.65))
                }
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .listRowBackground(palette.secondarySurface)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(20)
        .scrollContentBackground(.hidden)
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("自訂技能")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") {
                    WorkspacePilotHaptics.shared.tick()
                    dismiss()
                }
                .foregroundStyle(palette.accent)
            }
        }
    }
}

import UniformTypeIdentifiers
import WebKit

private struct TranscriptDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let text: String
    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw WorkspaceError("無法讀取對話。") }
        text = String(decoding: bytes, as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private struct WorkspaceView: View {
    @Bindable var controller: AppController
    var isModal: Bool = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var exporting = false
    @State private var error: String?
    @State private var browse = false
    @State private var importToSandbox = false
    @State private var showNewProjectDialog = false
    @State private var confirmClearLedger = false
    @State private var pendingDeleteFilePath: String?
    @State private var newProjectName = ""
    @State private var newProjectGoal = ""
    @State private var query = ""

    private var palette: WorkspacePilotPalette {
        WorkspacePilotPalette.resolve(colorScheme: scheme, contrast: contrast)
    }

    private var matches: [ChatSession] {
        controller.sessions.filter { session in
            query.isEmpty || session.title.localizedStandardContains(query) ||
                session.messages.contains { message in
                    message.content.localizedStandardContains(query) ||
                    (message.attachments ?? []).contains { $0.fileName.localizedStandardContains(query) }
                }
        }
    }

    var body: some View {
        if isModal {
            NavigationStack {
                workspaceContent
            }
        } else {
            workspaceContent
        }
    }

    private var workspaceContent: some View {
            List {
                Section(controller.activeSession?.title ?? "目前對話") {
                    Button("從「檔案」加入附件（PDF / Office / 圖片）", systemImage: "paperclip") { browse = true }
                        .foregroundStyle(palette.primaryText)
                        .disabled(controller.importing)
                    Button("匯出對話文字", systemImage: "square.and.arrow.up") { exporting = true }
                        .foregroundStyle(palette.primaryText)
                        .disabled(controller.activeSession?.messages.isEmpty != false)
                }
                .listRowBackground(palette.elevatedCard)
                Section("長鏈路記憶帳本") {
                    let ledger = controller.activeSession?.memoryLedger
                    if let ledger, !ledger.isEmpty {
                        if !ledger.goal.isEmpty {
                            LabeledContent("核心目標", value: ledger.goal)
                        }
                        if !ledger.confirmedFacts.isEmpty {
                            LabeledContent("已鎖定事實", value: "\(ledger.confirmedFacts.count) 條")
                            ForEach(Array(ledger.confirmedFacts.prefix(6).enumerated()), id: \.offset) { _, fact in
                                Text("• \(fact)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if !ledger.steps.isEmpty {
                            let doneCount = ledger.steps.filter { $0.status == .done }.count
                            LabeledContent("步驟進度", value: "\(doneCount)/\(ledger.steps.count)")
                        }
                        if ledger.compactedMessageCount > 0 {
                            LabeledContent("已壓縮對話", value: "前 \(ledger.compactedMessageCount) 則")
                        }
                    } else {
                        Text("尚未產生記憶帳本；長對話超過 16 則時將自動結構化歸檔關鍵數字、條款與約束。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        Task {
                            let note = await controller.compactActiveSessionMemoryNow()
                            error = note
                        }
                    } label: {
                        Label("壓縮整理歷史記憶", systemImage: "arrow.trianglehead.2.clockwise")
                            .foregroundStyle(palette.primaryText)
                    }
                    .disabled((controller.activeSession?.messages.count ?? 0) <= 4 || controller.isActiveSessionStreaming)
                    if let ledger, !ledger.isEmpty {
                        Button("清空本會話記憶帳本", role: .destructive) {
                            confirmClearLedger = true
                        }
                    }
                }
                .listRowBackground(palette.elevatedCard)
                Section("沙盒項目資料夾與程式碼") {
                    if !controller.sandboxProjects.isEmpty {
                        Picker("目前項目", selection: Binding(
                            get: { controller.activeWorkspaceSlug },
                            set: { slug in Task { await controller.selectSandboxProject(slug) } }
                        )) {
                            ForEach(controller.sandboxProjects) { proj in
                                Text("\(proj.name) (\(proj.fileCount) 檔案)").tag(proj.slug)
                            }
                        }
                    }
                    Button("新建沙盒項目資料夾", systemImage: "folder.badge.plus") {
                        newProjectName = ""
                        newProjectGoal = ""
                        showNewProjectDialog = true
                    }
                    .foregroundStyle(palette.primaryText)
                    Button("匯入程式碼／文件至此項目 inputs/", systemImage: "square.and.arrow.down.on.square") {
                        importToSandbox = true
                    }
                    .foregroundStyle(palette.primaryText)
                    NavigationLink {
                        SandboxFileEditorView(
                            projectSlug: controller.activeWorkspaceSlug,
                            relativePath: SandboxWorkspaceStore.rootMemoryRelativePath,
                            onSaved: { Task { await controller.refreshSandboxWorkspace() } }
                        )
                    } label: {
                        Label("項目總記憶 (MEMORY.md)", systemImage: "doc.text.magnifyingglass")
                            .foregroundStyle(palette.primaryText)
                    }
                    NavigationLink {
                        SandboxFileEditorView(
                            projectSlug: controller.activeWorkspaceSlug,
                            relativePath: SandboxWorkspaceStore.handoffRelativePath,
                            onSaved: { Task { await controller.refreshSandboxWorkspace() } }
                        )
                    } label: {
                        Label("跨對話自動交接 (.workspace-pilot/HANDOFF.md)", systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(palette.primaryText)
                    }
                    NavigationLink {
                        LongTermMemoryView(controller: controller)
                    } label: {
                        Label("長期記憶與定期復盤", systemImage: "sparkles")
                            .foregroundStyle(palette.primaryText)
                    }
                    if controller.sandboxFiles.isEmpty {
                        Text("此沙盒項目暫無檔案；可要求 AI 使用 workspace_write 或 apply_patch 建立程式碼與報告。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(controller.sandboxFiles) { entry in
                            NavigationLink {
                                SandboxFileEditorView(
                                    projectSlug: controller.activeWorkspaceSlug,
                                    relativePath: entry.relativePath,
                                    onSaved: { Task { await controller.refreshSandboxWorkspace() } }
                                )
                            } label: {
                                LabeledContent(entry.relativePath) {
                                    Text(entry.bytes >= 1024
                                         ? String(format: "%.1f KB", Double(entry.bytes) / 1024.0)
                                         : "\(entry.bytes) B")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDeleteFilePath = entry.relativePath
                                } label: {
                                    Label("刪除", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                        }
                    }
                }
                .listRowBackground(palette.elevatedCard)
                Section("工具") {
                    NavigationLink {
                        skills
                    } label: {
                        Label("內置技能", systemImage: "sparkles")
                            .foregroundStyle(palette.primaryText)
                    }
                    NavigationLink {
                        RemoteWorkspace()
                    } label: {
                        Label("遠端主機及外掛程式", systemImage: "desktopcomputer")
                            .foregroundStyle(palette.primaryText)
                    }
                }
                .listRowBackground(palette.elevatedCard)
                Section("會話工作區") {
                    ForEach(matches) { session in
                        NavigationLink {
                            results(session)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(session.title)
                                    .foregroundStyle(palette.primaryText)
                                Text("\(session.messages.count) 則訊息 · \(session.updatedAt.formatted())")
                                    .font(.caption).foregroundStyle(palette.secondaryText)
                            }
                        }
                    }
                    if matches.isEmpty { ContentUnavailableView.search(text: query) }
                }
                .listRowBackground(palette.elevatedCard)
            }
            .listSectionSpacing(22)
            .scrollContentBackground(.hidden)
            .workspacePilotScrollEdgeGlass(.all)
            .contentMargins(.bottom, 36, for: .scrollContent)
            .background(palette.background)
            .searchable(text: $query, prompt: "搜尋對話、成果或檔案")
            .navigationTitle("工作區")
            .toolbar {
                if isModal {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                            .foregroundStyle(palette.primaryText)
                    }
                }
            }
            .fileImporter(isPresented: $browse, allowedContentTypes: AttachmentStore.supportedAttachmentTypes,
                          allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    dismiss()
                    Task { await controller.importFiles(urls) }
                case .failure(let issue): error = issue.localizedDescription
                }
            }
            .fileExporter(isPresented: $exporting, document: TranscriptDocument(controller.activeSession?.transcript ?? ""),
                          contentType: .plainText, defaultFilename: "Workspace Pilot") { result in
                if case .failure(let issue) = result { error = issue.localizedDescription }
            }
            .fileImporter(isPresented: $importToSandbox, allowedContentTypes: AttachmentStore.supportedAttachmentTypes,
                          allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    Task {
                        do {
                            let added = try await SandboxWorkspaceStore.shared.importExternalFiles(
                                urls: urls,
                                into: controller.activeWorkspaceSlug
                            )
                            await controller.refreshSandboxWorkspace()
                            if !added.isEmpty {
                                controller.composerText += (controller.composerText.isEmpty ? "" : "\n")
                                    + added.map { "請檢視沙盒項目檔案 `\($0)`。" }.joined(separator: " ")
                            }
                        } catch let issue {
                            error = issue.localizedDescription
                        }
                    }
                case .failure(let issue): error = issue.localizedDescription
                }
            }
            .alert("新建沙盒項目資料夾", isPresented: $showNewProjectDialog) {
                TextField("項目名稱（例如：iOS-Script）", text: $newProjectName)
                TextField("核心目標（可選，寫入項目記憶）", text: $newProjectGoal)
                Button("建立並切換") {
                    let n = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !n.isEmpty else { return }
                    let g = newProjectGoal.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task { await controller.createSandboxProject(name: n, goal: g.isEmpty ? nil : g) }
                }
                Button("取消", role: .cancel) {}
            }
            .task { await controller.refreshSandboxWorkspace() }
            .sheet(isPresented: $confirmClearLedger) {
                WorkspacePilotDestructiveConfirmSheet(
                    icon: "trash.circle.fill",
                    title: "清空本會話記憶帳本？",
                    message: "已鎖定的事實與壓縮進度將被清除，不會刪除原始對話訊息。",
                    confirmTitle: "清空記憶帳本",
                    cancelTitle: "取消"
                ) {
                    controller.clearActiveSessionLedger()
                }
                .preferredColorScheme(controller.appearanceMode.colorScheme)
            }
            .alert(
                "刪除工作區檔案？",
                isPresented: Binding(
                    get: { pendingDeleteFilePath != nil },
                    set: { if !$0 { pendingDeleteFilePath = nil } }
                ),
                presenting: pendingDeleteFilePath
            ) { path in
                Button("刪除檔案", role: .destructive) {
                    Task {
                        try? await SandboxWorkspaceStore.shared.deleteFile(
                            projectSlug: controller.activeWorkspaceSlug,
                            relativePath: path
                        )
                        await controller.refreshSandboxWorkspace()
                    }
                    pendingDeleteFilePath = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeleteFilePath = nil
                }
            } message: { path in
                Text("確定要永久刪除「\(path)」嗎？此操作無法復原。")
            }
            .alert("未能完成操作", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
    }

    private var skills: some View {
        List(BuiltInSkill.catalog) { skill in
            Button {
                controller.composerText += (controller.composerText.isEmpty ? "" : "\n") + skill.starterPrompt
                controller.workspacePresented = false
                dismiss()
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text(skill.title)
                        Text(skill.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: skill.symbol).foregroundStyle(skill.tint) }
            }
        }.navigationTitle("加入提示詞")
    }

    private func results(_ session: ChatSession) -> some View {
        let messages = controller.sessions.first { $0.id == session.id }?.messages ?? session.messages
        let files = Array(Set(messages.flatMap { $0.attachments ?? [] })).sorted { $0.fileName < $1.fileName }
        let media = messages.flatMap(\.mediaItems)
        let replies = messages.filter { $0.role == .assistant }
        return List {
            Button("開啟此對話", systemImage: "bubble.left") {
                controller.selectSession(session.id)
                controller.workspacePresented = false
                dismiss()
            }
            if !files.isEmpty {
                Section("附件及擷取文字") {
                    ForEach(files) { file in
                        NavigationLink {
                            AttachmentPreview(file: file) {
                                if let id = controller.activeSessionID { controller.add(file, to: id) }
                                controller.workspacePresented = false
                                dismiss()
                            }
                        } label: {
                            Label(file.fileName, systemImage: file.isImage ? "photo" : "doc.text")
                        }
                    }
                }
            }
            if !media.isEmpty {
                Section("生成圖片") {
                    ForEach(media) { item in
                        GeneratedMediaCardView(item: item, palette: .resolve(colorScheme: scheme, contrast: contrast))
                    }
                }
            }
            let snippets = replies.flatMap { reply in
                MarkdownMessageView.splitBlocks(reply.content).compactMap { block -> CodeSnippet? in
                    guard case let .code(language, content) = block, !content.isEmpty else { return nil }
                    return CodeSnippet(language: language, content: content)
                }
            }
            if !snippets.isEmpty {
                Section("程式碼") {
                    ForEach(Array(snippets.enumerated()), id: \.offset) { index, snippet in
                        NavigationLink {
                            CodeEditor(snippet: snippet)
                        } label: {
                            Label(snippet.title + " · " + String(index + 1), systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                }
            }
            Section("任務及成果") {
                ForEach(replies.reversed()) { reply in
                    DisclosureGroup {
                        ForEach(reply.toolEvents) { event in
                            Label(event.summary, systemImage: event.completed ? "checkmark.circle" : "clock")
                        }
                        if let failure = reply.errorText { Text(failure).foregroundStyle(.orange) }
                        if !reply.content.isEmpty {
                            Text(reply.content).textSelection(.enabled)
                            ShareLink(item: reply.content)
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(messages.prefix { $0.id != reply.id }.last?.content ?? "回覆").lineLimit(2)
                            Text(reply.createdAt.formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if replies.isEmpty { Text("尚未有任務").foregroundStyle(.secondary) }
            }
        }.navigationTitle(session.title).navigationBarTitleDisplayMode(.inline)
    }
}

private struct CodeSnippet {
    let language: String
    let content: String
    var title: String { language.isEmpty ? "程式碼" : language }
}

/// Edits stay separate from the original reply and are only written on export.
private struct CodeEditor: View {
    let snippet: CodeSnippet
    @State private var source: String
    @State private var exporting = false
    @State private var failure: String?

    init(snippet: CodeSnippet) {
        self.snippet = snippet
        _source = State(initialValue: snippet.content)
    }

    var body: some View {
        TextEditor(text: $source)
            .font(.system(.body, design: .monospaced))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .accessibilityLabel("程式碼副本")
            .padding(.horizontal)
            .navigationTitle(snippet.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ShareLink(item: source)
                Button("儲存副本", systemImage: "square.and.arrow.down") { exporting = true }
            }
            .fileExporter(isPresented: $exporting, document: TranscriptDocument(source),
                          contentType: .plainText, defaultFilename: "Workspace Pilot") { result in
                if case .failure(let error) = result { failure = error.localizedDescription }
            }
            .alert("無法儲存副本", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(failure ?? "") }
    }
}

private struct AttachmentPreview: View {
    let file: ChatAttachment
    let reuse: () -> Void
    @State private var text = ""
    var body: some View {
        ScrollView {
            if file.isImage, let image = WorkspacePilotThumbnailCache.image(atPath: file.url.path, maxPixelSize: 1600) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Text(text).textSelection(.enabled).padding()
            }
        }
        .task {
            guard !file.isImage else { return }
            do { text = try String(contentsOf: file.url, encoding: .utf8) }
            catch { text = error.localizedDescription }
        }
        .navigationTitle(file.fileName)
        .toolbar {
            ShareLink(item: file.url)
            Button("加入目前對話", action: reuse)
        }
    }
}

enum WorkspaceAddress {
    static func parse(_ input: String) -> URL? {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        return url
    }
}

private struct RemoteWorkspace: View {
    @State private var address = ""
    @State private var endpoint: URL?
    @State private var error: String?

    var body: some View {
        Group {
            if let endpoint {
                VStack {
                    if let error {
                        ContentUnavailableView("連線失敗", systemImage: "network.slash", description: Text(error))
                    } else {
                        HostConsole(endpoint: endpoint, error: $error)
                    }
                    Button("中斷連線") { self.endpoint = nil; error = nil }
                        .padding(.bottom)
                }
            } else {
                Form {
                    Section {
                        TextField("https://", text: $address)
                            .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                        Button("連接主機") {
                            error = nil
                            endpoint = WorkspaceAddress.parse(address)
                        }.disabled(WorkspaceAddress.parse(address) == nil)
                    } header: { Text("主機的 HTTPS 網頁控制台") } footer: {
                        Text("請輸入可信任的主機網址，勿附帶密碼或登入參數。連線後可使用該主機提供的終端機、程式碼、檔案及外掛程式。關閉此頁即結束本機連線。")
                    }
                }
            }
        }.navigationTitle(endpoint?.host ?? "遠端工作區").navigationBarTitleDisplayMode(.inline)
    }
}

/// Never connect the model-controlled browser to the user's host console.
private struct HostConsole: UIViewRepresentable {
    let endpoint: URL
    @Binding var error: String?
    func makeCoordinator() -> Coordinator { Coordinator(error: $error) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: endpoint))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.navigationDelegate = nil
        web.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let error: Binding<String?>
        init(error: Binding<String?>) { self.error = error }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.request.url?.scheme == "https" ? .allow : .cancel
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError issue: Error) {
            if (issue as NSError).code != NSURLErrorCancelled { error.wrappedValue = issue.localizedDescription }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError issue: Error) {
            if (issue as NSError).code != NSURLErrorCancelled { error.wrappedValue = issue.localizedDescription }
        }
    }
}

private struct QuickLookPreviewView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let ctrl = QLPreviewController()
        ctrl.dataSource = context.coordinator
        return ctrl
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {
        context.coordinator.url = url
        uiViewController.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

private struct SandboxFileEditorView: View {
    let projectSlug: String
    let relativePath: String
    let onSaved: () -> Void

    private static let binaryExtensions: Set<String> = ["pptx", "docx", "xlsx", "pdf", "png", "jpg", "jpeg", "webp", "zip"]

    @State private var content: String = ""
    @State private var initialContent: String = ""
    @State private var isSaving = false
    @State private var fileURL: URL?
    @State private var isBinaryPreview = false
    @State private var loading = true
    @State private var exporting = false
    @State private var statusBanner: String?

    var body: some View {
        Group {
            if loading {
                ProgressView("正在載入檔案…")
            } else if isBinaryPreview, let url = fileURL {
                QuickLookPreviewView(url: url)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                TextEditor(text: $content)
                    .font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal)
            }
        }
        .navigationTitle((relativePath as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if isBinaryPreview, let url = fileURL {
                    ShareLink(item: url)
                } else {
                    Menu {
                        ShareLink(item: content) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                        Button("匯出", systemImage: "arrow.up.doc") {
                            exporting = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多檔案操作")
                    Button("儲存") {
                        isSaving = true
                        Task {
                            defer { isSaving = false }
                            do {
                                statusBanner = try await SandboxWorkspaceStore.shared.writeTextFile(
                                    projectSlug: projectSlug,
                                    relativePath: relativePath,
                                    content: content
                                )
                                initialContent = content
                                onSaved()
                            } catch {
                                statusBanner = "儲存失敗：\(error.localizedDescription)"
                            }
                        }
                    }
                    .disabled(content == initialContent || isSaving)
                }
            }
        }
        .task {
            do {
                let url = try await SandboxWorkspaceStore.shared.resolveFileURL(
                    projectSlug: projectSlug,
                    relativePath: relativePath,
                    mustExist: true
                )
                fileURL = url
                let ext = url.pathExtension.lowercased()
                if Self.binaryExtensions.contains(ext) {
                    isBinaryPreview = true
                } else {
                    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                    let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
                    if fileSize > SandboxWorkspaceStore.maxEditableFileBytes {
                        isBinaryPreview = true
                        statusBanner = "檔案超過 1 MB（\(fileSize) 位元組），為保障穩定性請透過匯出／預覽開啟。"
                    } else {
                        let data = try Data(contentsOf: url)
                        if data.contains(0) || String(data: data, encoding: .utf8) == nil {
                            isBinaryPreview = true
                        } else {
                            let loaded = String(data: data, encoding: .utf8) ?? ""
                            content = loaded
                            initialContent = loaded
                        }
                    }
                }
            } catch {
                statusBanner = error.localizedDescription
            }
            loading = false
        }
        .fileExporter(
            isPresented: $exporting,
            document: TranscriptDocument(content),
            contentType: .plainText,
            defaultFilename: (relativePath as NSString).lastPathComponent
        ) { result in
            if case .failure(let err) = result { statusBanner = err.localizedDescription }
        }
        .alert("工作區檔案", isPresented: Binding(get: { statusBanner != nil }, set: { if !$0 { statusBanner = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(statusBanner ?? "")
        }
    }
}
