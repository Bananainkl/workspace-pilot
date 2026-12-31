import Foundation
import Observation
import SwiftUI
import UIKit
import UserNotifications
import ActivityKit

/// Central @MainActor @Observable orchestrator for Workspace Pilot iOS & iPadOS 27.
@MainActor
@Observable
final class AppController {
    static let shared = AppController()

    // MARK: - Navigation & UI State
    var isDrawerOpen: Bool = false
    var isIPadSidebarVisible: Bool = true
    var isSettingsPresented: Bool = false

    func toggleSidebar(isRegularWidth: Bool? = nil) {
        let regular = isRegularWidth ?? (UIDevice.current.userInterfaceIdiom == .pad)
        if regular {
            isIPadSidebarVisible.toggle()
            isDrawerOpen = false
        } else {
            isDrawerOpen.toggle()
        }
    }
    var composerTrack: WorkspacePilotComposerTrack = .chat
    var pinnedOnlyFilter: Bool = false
    var appearanceMode: AppAppearanceMode = .system {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: "workspace_pilot.appearance")
            applyAppearanceStyle()
        }
    }
    var selectedModel: String = GeneratedRelayConfig.defaultChatModel {
        didSet { UserDefaults.standard.set(selectedModel, forKey: "workspace_pilot.selectedModel") }
    }
    var availableModels: [String] = RelayModelCatalog.availableCuratedModels(
        deepSeekEnabled: !GeneratedRelayConfig.deepSeekAPIKey.isEmpty
    )

    // MARK: - Conversations
    var sessions: [ChatSession] = []
    var activeSessionID: UUID?
    struct Draft {
        var text = ""
        var files: [ChatAttachment] = []
        var mode = ConversationMode.standard
    }
    private(set) var drafts: [UUID: Draft] = [:]
    private var compactingSessionIDs: Set<UUID> = []
    private var memoryWarningObserver: NSObjectProtocol?
    var draft: Draft {
        get { activeSessionID.flatMap { drafts[$0] } ?? Draft() }
        set { if let id = activeSessionID { drafts[id] = newValue } }
    }
    var composerText: String {
        get { draft.text }
        set { draft.text = newValue }
    }

    func setDraftText(_ text: String, for sessionID: UUID) {
        guard sessions.contains(where: { $0.id == sessionID }) else { return }
        var entry = drafts[sessionID] ?? Draft()
        entry.text = text
        drafts[sessionID] = entry
    }
    var importing = false
    var importError: String?
    var workspacePresented = false
    var schedulesPresented = false
    var longTermMemoryPresented = false
    var skillsPresented = false
    var composerFocusRequestToken: UInt64 = 0
    var showFiles = false
    var effort = UserDefaults.standard.string(forKey: "reasoning") ?? "" {
        didSet { UserDefaults.standard.set(effort, forKey: "reasoning") }
    }
    var imageSize = UserDefaults.standard.string(forKey: "imageSize") ?? "1024x1536" {
        didSet { UserDefaults.standard.set(imageSize, forKey: "imageSize") }
    }
    var notificationsEnabled = UserDefaults.standard.bool(forKey: "notify")
    var notificationError: String?
    private struct ActiveTurnState {
        let assistantID: UUID
        var task: Task<Void, Never>?
        var statusNote: String?
        var apiMessages: [[String: Any]]?
        var completedRounds: Int = 0
        var workspaceSlug: String
    }

    private var activeTurns: [UUID: ActiveTurnState] = [:]
    private var startup: Task<Void, Never>?
    private var activityID: String?
    private var voiceActivityID: String?
    private(set) var ready = false
    var isStreaming: Bool { !activeTurns.isEmpty }
    var isActiveSessionStreaming: Bool { isStreaming(sessionID: activeSessionID) }
    var streamingSessionID: UUID? {
        if let active = activeSessionID, activeTurns[active] != nil { return active }
        return activeTurns.keys.first
    }
    var activeStatusNote: String? { statusNote(for: activeSessionID) }

    func isStreaming(sessionID: UUID?) -> Bool {
        guard let sessionID else { return false }
        return activeTurns[sessionID] != nil
    }

    func statusNote(for sessionID: UUID?) -> String? {
        guard let sessionID else { return nil }
        return activeTurns[sessionID]?.statusNote
    }

    private func setStatusNote(_ note: String?, for sessionID: UUID, assistantID: UUID? = nil) {
        guard var turn = activeTurns[sessionID] else { return }
        if let assistantID, turn.assistantID != assistantID { return }
        turn.statusNote = note
        activeTurns[sessionID] = turn
    }

    var searchFilter: String = ""
    var temporaryBranch: TemporaryBranchSession? = nil
    private var tempBranchTask: Task<Void, Never>? = nil

    // MARK: - Knowledge Base & Telemetry
    var coldStartMs: Double = 0

    // MARK: - Dependencies
    let browser = InAppBrowserEngine.shared
    let scheduleStore = LocalScheduleStore()
    private let launchTimestamp = CFAbsoluteTimeGetCurrent()
    private var bgTaskID: UIBackgroundTaskIdentifier = .invalid
    private var saveGeneration: UInt64 = 0
    private var persistTask: Task<Void, Never>?
    private var launchHandlersRegistered = false
    private let notificationDelegate = WorkspacePilotNotificationDelegate()
    private static let maxToolRounds = 32
    private static let readOnlyParallelTools: Set<String> = [
        "session_memory_read",
        "workspace_list",
        "workspace_read",
        "web_search",
    ]

    var defaultWorkspaceSlug: String = UserDefaults.standard.string(forKey: "workspace_pilot.defaultWorkspaceSlug") ?? SandboxWorkspaceStore.defaultProjectSlug {
        didSet { UserDefaults.standard.set(defaultWorkspaceSlug, forKey: "workspace_pilot.defaultWorkspaceSlug") }
    }

    var activeWorkspaceSlug: String {
        activeSession?.activeWorkspaceSlug ?? defaultWorkspaceSlug
    }

    var sandboxProjects: [SandboxProjectInfo] = []
    var sandboxFiles: [SandboxFileEntry] = []
    var longTermMemory: LongTermMemorySnapshot?
    var isRetrospecting: Bool = false

    var activeSession: ChatSession? {
        guard let id = activeSessionID else { return sessions.first }
        return sessions.first(where: { $0.id == id })
    }

    var filteredSessions: [ChatSession] {
        let q = searchFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sessions.filter { s in
            let hasContent = !s.messages.isEmpty || s.pinned || !(drafts[s.id]?.files.isEmpty ?? true)
            guard hasContent else { return false }
            return q.isEmpty ||
            s.title.lowercased().contains(q) ||
            s.messages.contains { $0.content.lowercased().contains(q) || ($0.attachments ?? []).contains { $0.fileName.lowercased().contains(q) } }
        }.sorted { $0.pinned != $1.pinned ? $0.pinned : $0.updatedAt > $1.updatedAt }
    }

    func requestComposerFocus() {
        composerFocusRequestToken &+= 1
    }

    private init() {
        if let raw = UserDefaults.standard.string(forKey: "workspace_pilot.appearance"),
           let mode = AppAppearanceMode(rawValue: raw) {
            appearanceMode = mode
        }
        if let savedModel = UserDefaults.standard.string(forKey: "workspace_pilot.selectedModel"), !savedModel.isEmpty {
            selectedModel = availableModels.contains(savedModel) ? savedModel : GeneratedRelayConfig.defaultChatModel
        }
    }

    func applyAppearanceStyle() {
        let style: UIUserInterfaceStyle
        switch appearanceMode {
        case .system: style = .unspecified
        case .light: style = .light
        case .dark: style = .dark
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    func registerLaunchHandlers() {
        guard !launchHandlersRegistered else { return }
        launchHandlersRegistered = true
        UNUserNotificationCenter.current().delegate = notificationDelegate
        scheduleStore.registerBackgroundTaskIfNeeded { [weak self] in
            guard let self else { return false }
            return await self.runDueScheduledTasksForBackgroundRefresh()
        }
    }

    /// Runs asynchronously after the first frame so UI launch remains < 250 ms.
    func bootstrap() async {
        if let startup { return await startup.value }
        let task = Task { await self.loadInitialState() }
        startup = task
        await task.value
    }

    private func loadInitialState() async {
        coldStartMs = (CFAbsoluteTimeGetCurrent() - launchTimestamp) * 1000.0
        applyAppearanceStyle()

        // 1. Always launch into a fresh empty conversation while keeping prior history intact.
        if ProcessInfo.processInfo.arguments.contains("--uitesting-reset-sessions") {
            var initial = ChatSession()
            initial.activeWorkspaceSlug = defaultWorkspaceSlug
            sessions = [initial]
            activeSessionID = initial.id
            persistSoon()
        } else {
            let loaded = Self.sanitizeRestoredSessions(await ConversationStore.shared.loadSessions())
            let history = loaded.filter { !$0.messages.isEmpty || $0.pinned }
            var fresh = ChatSession()
            fresh.activeWorkspaceSlug = defaultWorkspaceSlug
            sessions = [fresh] + history
            activeSessionID = fresh.id
        }

        for previous in Activity<DSHLiveAttributes>.activities {
            await previous.end(nil, dismissalPolicy: .immediate)
        }
        if #available(iOS 17.0, *) {
            DSHLiveStopIntent.handler = { [weak self] _, session in
                let targetID = UUID(uuidString: session)
                await MainActor.run { self?.stopStreaming(sessionID: targetID) }
            }
        }
        if memoryWarningObserver == nil {
            memoryWarningObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: .main
            ) { _ in
            }
        }
        registerLaunchHandlers()
        ready = true
        await receiveShares()
        let hasAutoResumePending = sessions.contains { session in
            guard let last = session.messages.last else { return false }
            return last.role == .assistant && last.canResume == true && last.autoResumePending == true && last.checkpointWireJSON != nil
        }
        if !hasAutoResumePending &&
            activeSession?.messages.isEmpty == true &&
            !isDrawerOpen &&
            !isSettingsPresented &&
            !workspacePresented &&
            !schedulesPresented &&
            !longTermMemoryPresented &&
            !skillsPresented {
            requestComposerFocus()
        }
        async let tlsWarm: Void = OpenAIRelayClient.shared.prewarm(baseURL: GeneratedRelayConfig.baseURL)
        async let dsWarm: Void = {
            if !GeneratedRelayConfig.deepSeekAPIKey.isEmpty {
                await OpenAIRelayClient.shared.prewarm(baseURL: GeneratedRelayConfig.deepSeekBaseURL)
            }
        }()
        async let modelsFetch = OpenAIRelayClient.shared.fetchModels(
            baseURL: GeneratedRelayConfig.baseURL,
            apiKey: GeneratedRelayConfig.apiKey
        )

        browser.prewarm()
        await refreshSandboxWorkspace()
        await refreshLongTermMemory()
        _ = await tlsWarm
        _ = await dsWarm
        let models = await modelsFetch
        if !models.isEmpty {
            availableModels = models
            if !availableModels.contains(selectedModel) {
                selectedModel = availableModels.first ?? GeneratedRelayConfig.defaultChatModel
            }
        }
    }

    func createNewSession(focusComposer: Bool = true) {
        WorkspacePilotHaptics.shared.tap()
        isDrawerOpen = false
        workspacePresented = false
        skillsPresented = false

        if let current = activeSession,
           current.messages.isEmpty,
           !current.pinned,
           (drafts[current.id]?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
           (drafts[current.id]?.files.isEmpty ?? true) {
            if focusComposer {
                requestComposerFocus()
            }
            return
        }

        sessions.removeAll { s in
            s.messages.isEmpty &&
            !s.pinned &&
            (drafts[s.id]?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) &&
            (drafts[s.id]?.files.isEmpty ?? true)
        }
        var fresh = ChatSession()
        fresh.activeWorkspaceSlug = defaultWorkspaceSlug
        sessions.insert(fresh, at: 0)
        activeSessionID = fresh.id
        persistSoon()
        if focusComposer {
            requestComposerFocus()
        }
    }

    func selectSession(_ id: UUID) {
        WorkspacePilotHaptics.shared.tick()
        activeSessionID = id
        isDrawerOpen = false
        workspacePresented = false
        skillsPresented = false
        Task { await refreshSandboxWorkspace() }
    }

    func deleteSession(_ id: UUID) {
        if activeTurns[id] != nil { stopStreaming(sessionID: id) }
        let messages = sessions.first(where: { $0.id == id })?.messages ?? []
        let removed = messages.flatMap { $0.attachments ?? [] }
        let images = messages.flatMap { $0.mediaItems }
        Task {
            do { try await AttachmentStore.shared.removeGenerated(images) }
            catch { importError = error.localizedDescription }
        }
        let discarded = drafts.removeValue(forKey: id)?.files ?? []
        removeUnused(removed + discarded, excluding: id)
        sessions.removeAll(where: { $0.id == id })
        if sessions.isEmpty {
            var fresh = ChatSession()
            fresh.activeWorkspaceSlug = defaultWorkspaceSlug
            sessions = [fresh]
            activeSessionID = fresh.id
        } else if activeSessionID == id {
            activeSessionID = sessions.first?.id
        }
        persistSoon()
    }

    func injectPrompt(_ text: String) {
        composerText = text
    }

    func retryLastTurn(in sessionID: UUID) {
        guard !isStreaming(sessionID: sessionID),
              let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
              let lastUser = sessions[sIdx].messages.last(where: { $0.role == .user }) else { return }
        let retryPrompt = lastUser.content
        activeSessionID = sessionID
        if let last = sessions[sIdx].messages.last, last.role == .assistant {
            let discardedImages = last.mediaItems
            if !discardedImages.isEmpty {
                Task { try? await AttachmentStore.shared.removeGenerated(discardedImages) }
            }
            sessions[sIdx].messages.removeLast()
        }
        if let last = sessions[sIdx].messages.last, last.role == .user {
            sessions[sIdx].messages.removeLast()
        }
        send(prompt: retryPrompt, attachments: lastUser.attachments ?? [], mode: lastUser.mode ?? .standard)
    }

    func resumeInterruptedTurn(in sessionID: UUID, messageID: UUID, switchActiveSession: Bool = true) {
        guard !isStreaming(sessionID: sessionID),
              let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
              let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageID }),
              let rawCheckpoint = sessions[sIdx].messages[mIdx].checkpointWireJSON,
              let data = rawCheckpoint.data(using: .utf8),
              let restored = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !restored.isEmpty else {
            if switchActiveSession {
                retryLastTurn(in: sessionID)
            }
            return
        }
        let startRound = sessions[sIdx].messages[mIdx].completedRounds ?? 0
        let resumePrompt = sessions[sIdx].messages.prefix(mIdx).last(where: { $0.role == .user })?.content ?? ""
        let dummyUser = ChatMessage(role: .user, content: resumePrompt)
        let turnWorkspaceSlug = sessions[sIdx].activeWorkspaceSlug ?? defaultWorkspaceSlug

        if switchActiveSession {
            activeSessionID = sessionID
        }
        activeTurns[sessionID] = ActiveTurnState(
            assistantID: messageID,
            task: nil,
            statusNote: "正在從第 \(startRound + 1) 步斷點繼續…",
            apiMessages: restored,
            completedRounds: startRound,
            workspaceSlug: turnWorkspaceSlug
        )
        mutateMessage(sessionID: sessionID, messageID: messageID) { m in
            m.errorText = nil
            m.canResume = false
            m.autoResumePending = false
        }
        persistSoon()
        beginLongTaskKeepAlive()
        if activityID == nil {
            startActivity(session: sessionID)
        } else {
            updateActivityProgress(text: "正在從斷點繼續…", chip: "進行中")
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runChatTurn(
                sessionID: sessionID,
                user: dummyUser,
                assistantID: messageID,
                workspaceSlug: turnWorkspaceSlug,
                resumedMessages: restored,
                startRound: startRound
            )
            guard self.activeTurns[sessionID]?.assistantID == messageID else { return }
            self.finishTurn(sessionID, id: messageID)
        }
        activeTurns[sessionID]?.task = task
    }

    func handleSceneDidBecomeActive() {
        if !isStreaming {
            // Scan all sessions (not just activeSession) so receiveShares() never strands auto-resume.
            // Keep autoResumePending = true until resumeInterruptedTurn actually starts.
            if let target = sessions.first(where: { session in
                guard let last = session.messages.last else { return false }
                return last.role == .assistant && last.canResume == true && last.autoResumePending == true && last.checkpointWireJSON != nil
            }), let last = target.messages.last {
                let sid = target.id
                let mid = last.id
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(600))
                    guard let self, self.activeTurns.count < 2 else { return }
                    guard let latestSession = self.sessions.first(where: { $0.id == sid }),
                          let latestMsg = latestSession.messages.first(where: { $0.id == mid }),
                          latestMsg.canResume == true,
                          latestMsg.autoResumePending == true else { return }
                    self.resumeInterruptedTurn(in: sid, messageID: mid, switchActiveSession: (self.activeSessionID == nil || self.activeSessionID == sid))
                }
                return
            }
            // Do not hijack the user's active session on foreground return; due tasks run on notification tap or manual trigger.
        }
    }

    func requestNotificationPermissionIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            if granted {
                scheduleStore.resyncAllNotifications(enabled: true)
            }
        }
    }

    func runScheduledTask(id: UUID) {
        guard let task = scheduleStore.tasks.first(where: { $0.id == id }) else { return }
        runScheduledTask(task)
    }

    func runDueScheduledTasksIfIdle() {
        guard !isStreaming else { return }
        guard let next = scheduleStore.dueTasks().first else { return }
        runScheduledTask(next)
    }

    func runDueScheduledTasksForBackgroundRefresh() async -> Bool {
        await bootstrap()
        guard !isStreaming else { return false }
        let due = scheduleStore.dueTasks()
        guard !due.isEmpty else { return true }
        for task in due {
            if Task.isCancelled { return false }
            let ok = await runScheduledTaskAndWait(task)
            if !ok { return false }
        }
        return true
    }

    func runScheduledTask(_ task: WorkspacePilotScheduledTask) {
        guard !task.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        createNewSession(focusComposer: false)
        guard let sessionID = activeSessionID else { return }
        send(prompt: task.prompt)
        guard let assistantID = activeTurns[sessionID]?.assistantID else { return }
        let taskID = task.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            while self.activeTurns[sessionID]?.assistantID == assistantID && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled else { return }
            let lastMsg = self.sessions.first(where: { $0.id == sessionID })?.messages.first(where: { $0.id == assistantID })
            if let lastMsg, lastMsg.role == .assistant, lastMsg.errorText == nil,
               !lastMsg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let summary = String(lastMsg.content.prefix(120))
                self.scheduleStore.markExecuted(id: taskID, summary: summary, now: Date())
            }
        }
    }

    private func runScheduledTaskAndWait(_ task: WorkspacePilotScheduledTask) async -> Bool {
        guard !task.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        createNewSession(focusComposer: false)
        guard let sessionID = activeSessionID else { return false }
        send(prompt: task.prompt)
        guard let assistantID = activeTurns[sessionID]?.assistantID else { return false }
        while activeTurns[sessionID]?.assistantID == assistantID && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
        }
        if Task.isCancelled {
            stopStreaming(sessionID: sessionID)
            return false
        }
        let lastMsg = sessions.first(where: { $0.id == sessionID })?.messages.first(where: { $0.id == assistantID })
        let ok = (lastMsg?.role == .assistant && lastMsg?.errorText == nil &&
                  !(lastMsg?.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))
        if ok, let content = lastMsg?.content {
            scheduleStore.markExecuted(id: task.id, summary: String(content.prefix(120)), now: Date())
        }
        return ok
    }

    func stopStreaming(sessionID: UUID? = nil) {
        let targets: [UUID]
        if let sessionID {
            targets = activeTurns[sessionID] != nil ? [sessionID] : []
        } else if let active = activeSessionID, activeTurns[active] != nil {
            targets = [active]
        } else {
            targets = Array(activeTurns.keys)
        }
        guard !targets.isEmpty else { return }

        for sid in targets {
            guard let turn = activeTurns.removeValue(forKey: sid) else { continue }
            turn.task?.cancel()
            if let sIdx = sessions.firstIndex(where: { $0.id == sid }),
               let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == turn.assistantID }),
               sessions[sIdx].messages[mIdx].role == .assistant {
                var msg = sessions[sIdx].messages[mIdx]
                msg.toolEvents = msg.toolEvents.map { ev in
                    ev.completed ? ev : ToolActivityEvent(
                        id: ev.id,
                        toolName: ev.toolName,
                        summary: ev.summary,
                        durationMs: ev.durationMs,
                        completed: true
                    )
                }
                if msg.checkpointWireJSON != nil {
                    msg.canResume = true
                }
                if msg.content.isEmpty && msg.errorText == nil && msg.mediaItems.isEmpty && (msg.generatedFiles ?? []).isEmpty {
                    msg.errorText = "已停止生成，點擊可重試。"
                }
                sessions[sIdx].messages[mIdx] = msg
            }
        }
        for sid in targets {
            browser.finishAgentSession(for: sid)
        }
        if activeTurns.isEmpty {
            finishActivity(failed: false, sessionID: targets.last)
            endLongTaskKeepAlive()
            browser.finishAgentSession()
        } else {
            updateActivityProgress(text: "其他對話仍在生成中…", chip: "進行中")
        }
        persistSoon()
    }

    func sendCurrentComposer() {
        let current = draft
        guard !isActiveSessionStreaming, !importing,
              !current.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !current.files.isEmpty else { return }
        draft = Draft()
        send(prompt: current.text, attachments: current.files, mode: current.mode)
    }

    func send(prompt: String, attachments: [ChatAttachment] = [], mode: ConversationMode = .standard) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!trimmed.isEmpty || !attachments.isEmpty) else { return }

        if activeSessionID == nil || !sessions.contains(where: { $0.id == activeSessionID }) {
            var fresh = ChatSession()
            fresh.activeWorkspaceSlug = defaultWorkspaceSlug
            sessions.insert(fresh, at: 0)
            activeSessionID = fresh.id
        }
        guard let sid = activeSessionID, !isStreaming(sessionID: sid) else { return }
        WorkspacePilotHaptics.shared.tap()

        let id = UUID()
        let turnWorkspaceSlug = sessions.first(where: { $0.id == sid })?.activeWorkspaceSlug ?? defaultWorkspaceSlug
        activeTurns[sid] = ActiveTurnState(
            assistantID: id,
            task: nil,
            statusNote: "正在準備…",
            apiMessages: nil,
            completedRounds: 0,
            workspaceSlug: turnWorkspaceSlug
        )
        let question = trimmed.isEmpty ? "請閱讀附件並整理重點。" : trimmed
        var user = ChatMessage(role: .user, content: question, attachments: attachments)
        user.mode = mode
        let response = ChatMessage(id: id, role: .assistant, content: "", modelUsed: selectedModel)
        mutateSession(sid) { session in
            if session.messages.isEmpty { session.title = String((attachments.first?.fileName ?? question).prefix(30)) }
            session.messages += [user, response]
            session.updatedAt = Date()
        }
        persistSoon()
        beginLongTaskKeepAlive()
        if activityID == nil { startActivity(session: sid) }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runChatTurn(sessionID: sid, user: user, assistantID: id, workspaceSlug: turnWorkspaceSlug)
            guard self.activeTurns[sid]?.assistantID == id else { return }
            self.finishTurn(sid, id: id)
        }
        activeTurns[sid]?.task = task
    }

    private func beginLongTaskKeepAlive() {
        if UIApplication.shared.applicationState == .active {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        renewBackgroundTask()
    }

    private func renewBackgroundTask() {
        let oldID = bgTaskID
        let newID = UIApplication.shared.beginBackgroundTask(withName: "WorkspacePilotResearchTurn") { [weak self] in
            let handleExpire: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                let expiredID = self.bgTaskID
                self.bgTaskID = .invalid
                if !self.activeTurns.isEmpty {
                    let snapshotTurns = self.activeTurns
                    self.activeTurns.removeAll()
                    for (sid, turn) in snapshotTurns {
                        let mid = turn.assistantID
                        let rounds = turn.completedRounds
                        if let apiSnapshot = turn.apiMessages, !apiSnapshot.isEmpty {
                            self.saveCheckpoint(sessionID: sid, messageID: mid, apiMessages: apiSnapshot, completedRounds: rounds)
                        }
                        self.mutateMessage(sessionID: sid, messageID: mid) { m in
                            m.toolEvents = m.toolEvents.map { ev in
                                ev.completed ? ev : ToolActivityEvent(
                                    id: ev.id,
                                    toolName: ev.toolName,
                                    summary: ev.summary,
                                    durationMs: ev.durationMs,
                                    completed: true
                                )
                            }
                            if m.checkpointWireJSON != nil {
                                m.canResume = true
                                m.autoResumePending = true
                                m.errorText = "應用進入背景後已暫停（已儲存前 \(rounds) 步成果，返回前台將自動續跑）"
                            }
                        }
                        turn.task?.cancel()
                        self.finishActivity(failed: false, sessionID: sid)
                    }
                    self.endLongTaskKeepAlive()
                    self.browser.finishAgentSession()
                    self.persistSoon()
                }
                if expiredID != .invalid {
                    UIApplication.shared.endBackgroundTask(expiredID)
                }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { handleExpire() }
            } else {
                Task { @MainActor in handleExpire() }
            }
        }
        bgTaskID = newID
        if oldID != .invalid {
            UIApplication.shared.endBackgroundTask(oldID)
        }
    }

    private func endLongTaskKeepAlive() {
        UIApplication.shared.isIdleTimerDisabled = false
        if bgTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskID)
            bgTaskID = .invalid
        }
    }

    /// Compacts older `role: "tool"` messages beyond the latest 6 so 20-32 round
    /// deep-research tasks never blow up context size or stall SSE streams.
    nonisolated static func compactHistoricalToolMessages(
        _ messages: [[String: Any]],
        keepRecentVerbatim: Int = 6,
        maxOldChars: Int = 2200,
        keepRecentVisuals: Int = 2
    ) -> [[String: Any]] {
        let toolIndices = messages.enumerated().compactMap { idx, msg -> Int? in
            (msg["role"] as? String) == "tool" ? idx : nil
        }
        let compactToolSet = toolIndices.count > keepRecentVerbatim
            ? Set(toolIndices.dropLast(keepRecentVerbatim))
            : Set<Int>()

        let visualIndices = messages.enumerated().compactMap { idx, msg -> Int? in
            guard (msg["role"] as? String) == "user",
                  let parts = msg["content"] as? [[String: Any]],
                  parts.contains(where: { ($0["type"] as? String) == "image_url" }) else { return nil }
            return idx
        }
        let compactVisualSet = visualIndices.count > keepRecentVisuals
            ? Set(visualIndices.dropLast(keepRecentVisuals))
            : Set<Int>()

        if compactToolSet.isEmpty && compactVisualSet.isEmpty { return messages }
        return messages.enumerated().map { idx, msg in
            if compactVisualSet.contains(idx) {
                var copy = msg
                return copy
            }
            guard compactToolSet.contains(idx),
                  let content = msg["content"] as? String,
                  !content.contains("<workspace-pilot-session-ledger>"),
                  !content.contains("已更新會話記憶帳本"),
                  content.count > maxOldChars else { return msg }
            var copy = msg
            let head = String(content.prefix(1400))
            let tail = String(content.suffix(480))
            copy["content"] = "\(head)\n\n[…歷史檢索原文已摺疊（原 \(content.count) 字），以保障長任務穩定運行；如需核對請重讀對應文件/頁碼…]\n\n\(tail)"
            return copy
        }
    }

    private func runChatTurn(
        sessionID: UUID,
        user: ChatMessage,
        assistantID: UUID,
        workspaceSlug: String,
        resumedMessages: [[String: Any]]? = nil,
        startRound: Int = 0
    ) async {
        let userPrompt = user.content
        let model = selectedModel
        let reasoning = effort
        let track = composerTrack
        let endpoint = RelayModelCatalog.endpoint(for: model)
        var currentWorkspaceSlug = workspaceSlug

        var apiMessages: [[String: Any]] = []
        if let resumedMessages {
            apiMessages = resumedMessages
            // Always re-inject latest persistent session ledger on resumed checkpoints too.
            if let anchor = sessions.first(where: { $0.id == sessionID })?.memoryLedger?.renderAnchorPrompt() {
                apiMessages = apiMessages.filter { msg in
                    guard (msg["role"] as? String) == "system",
                          let content = msg["content"] as? String else { return true }
                    return !content.contains("<workspace-pilot-session-ledger>")
                }
                let insertIdx = min(1, apiMessages.count)
                apiMessages.insert(["role": "system", "content": anchor], at: insertIdx)
            }
        } else {
            if user.mode == .image && (user.attachments ?? []).isEmpty {
                let imageStarted = CFAbsoluteTimeGetCurrent()
                setStatusNote("正在生成圖片（GPT Image 2.6）…", for: sessionID, assistantID: assistantID)
                updateActivityProgress(text: "正在生成 AI 圖像…", chip: "生圖中")
                do {
                    let args = try JSONEncoder().encode(["prompt": userPrompt])
                    let result = await executeNativeTool(name: "generate_image",
                        argumentsJSON: String(decoding: args, as: UTF8.self), sessionID: sessionID, assistantID: assistantID, workspaceSlug: workspaceSlug)
                    guard !Task.isCancelled else { return }
                    let totalMs = Int((CFAbsoluteTimeGetCurrent() - imageStarted) * 1000.0)
                    var succeeded = false
                    mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
                        if m.mediaItems.isEmpty {
                            m.errorText = result.text
                        } else {
                            m.totalMs = totalMs
                            m.modelUsed = m.mediaItems.last?.model ?? GeneratedRelayConfig.defaultImageModel
                            succeeded = true
                        }
                    }
                    if succeeded { WorkspacePilotHaptics.shared.success() }
                } catch {
                    mutateMessage(sessionID: sessionID, messageID: assistantID) { $0.errorText = error.localizedDescription }
                }
                return
            }
            // 2. Build API message history.
            let systemPrompt: String
            if track == .chat {
                let searchLine = endpoint.isDeepSeek
                    ? "- You have `web_search` for up-to-date real-world facts (news, prices, weather). Answer general knowledge directly WITHOUT calling tools."
                    : "- Built-in fast web search is active on the server; use it only for real-time/up-to-date facts (news, prices, weather). Answer general knowledge immediately without calling tools."
                systemPrompt = """
                You are Workspace Pilot in fast **對話** (Chat) mode, powered by \(model).
                Always identify yourself as Workspace Pilot — never refer to yourself as DSH or DeepSeek Harness.
                - Respond directly, concisely, and quickly in the user's language (Hong Kong Traditional Chinese when appropriate).
                \(searchLine)
                - Call `generate_image` when the user asks to create or draw an image.
                - Office Deliverables: you have `office_create_pptx`, `office_create_docx`, and `office_create_xlsx`. When asked to make a PowerPoint (`.pptx`), NEVER stop after generating images — first call `generate_image` (`size: "1536x1024"`, `filename: "assets/slide_cover.png"`, `"assets/slide_visual_1.png"`, etc.) 2 to 4 times with ZERO in-image text, then ALWAYS call `office_create_pptx` to compile the actual `.pptx` file.
                - Whenever `<workspace-pilot-session-ledger>`, `<workspace-pilot-workspace-anchor>`, or `<workspace-pilot-long-term-memory>` is present, stay consistent with confirmed facts and user preferences.
                """
            } else {
                systemPrompt = """
                You are Workspace Pilot in full **任務** (Task) workbench mode, powered by \(model).
                Always identify yourself as Workspace Pilot — never refer to yourself as DSH or DeepSeek Harness.
                - You can use session memory, project workspaces, Office tools, web search, the built-in browser, and image generation.
                - Web Search Strategy: prefer fast built-in search first when available; if results are incomplete, need verification, or require deeper research across multiple sources, escalate to `web_search` and `browser_open`/`browser_read`.
                - Default High-Craft Office & Illustrated PPT Rule (Mandatory):
                  1. Whenever asked to build a PowerPoint (`.pptx`), NEVER create plain-text bullet walls. First call `generate_image` (`size: "1536x1024"`, `filename: "assets/slide_cover.png"`, `"assets/slide_visual_1.png"`, etc.) **2 to 4 times with ZERO in-image text** to create cohesive illustrations, then call `office_create_pptx` (default theme `"illustrated_atlas"` with `#173C3C` dark-teal split cover, `#FAF5E9` ivory paper, `#A63422` vermilion highlight; or `"executive_editorial"`). `office_create_pptx` rejects `>= 3` slide decks with 0 images!
                  2. For Word (`.docx`) reports, call `office_create_docx` using strict Hong Kong Traditional Chinese (`香港繁體`) and `PingFang HK` typography.
                  3. For Excel (`.xlsx`) models, call `office_create_xlsx` with real dynamic Excel formulas (`=SUM`, `=AVERAGE`, `=IF`) rather than hardcoded totals.
                - Whenever `<workspace-pilot-session-ledger>`, `<workspace-pilot-workspace-anchor>`, or `<workspace-pilot-long-term-memory>` is present, stay 100% consistent with confirmed figures, filenames, handoffs, and user preferences. Save lasting user preferences via `long_term_memory_update` (never store API keys or secrets).
                - For research across project materials, compare the source documents and cite their titles and pages.
                - Whenever a website asks for login, password, 2FA, or CAPTCHA, call `browser_request_user(reason)` so Workspace Pilot pops up the in-app assistance sheet.
                - Reply concisely, accurately, and in the user's language (use Hong Kong Traditional Chinese when writing formal Hong Kong documents).
                """
            }

            apiMessages = [["role": "system", "content": systemPrompt]]
            if user.mode == .image {
                apiMessages.append(["role": "system", "content": "Use the attachments to describe and generate a new image with generate_image."])
            }
            guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
            let eligible = session.messages.dropLast().filter { $0.errorText == nil }
            let keepRecentCount = 12
            let autoCompactThreshold = 16
            var ledger = session.memoryLedger ?? SessionMemoryLedger()
            if eligible.count > autoCompactThreshold {
                let targetCompacted = eligible.count - keepRecentCount
                let startCompacted = min(max(0, ledger.compactedMessageCount), targetCompacted)
                if startCompacted < targetCompacted {
                    setStatusNote("正在壓縮整理較早對話事實帳本…", for: sessionID, assistantID: assistantID)
                    let slice = Array(eligible[startCompacted..<targetCompacted])
                    await compactSliceIntoLedger(sessionID: sessionID, slice: slice, newCompactedCount: targetCompacted, model: model)
                    ledger = sessions.first(where: { $0.id == sessionID })?.memoryLedger ?? ledger
                }
            }
            if let anchor = ledger.renderAnchorPrompt() {
                apiMessages.append(["role": "system", "content": anchor])
            }
            if let wsAnchor = await SandboxWorkspaceStore.shared.renderWorkspaceAnchor(projectSlug: workspaceSlug) {
                apiMessages.append(["role": "system", "content": wsAnchor])
            }
            if let ltmAnchor = try? await UserMemoryStore.shared.renderAnchorPrompt() {
                apiMessages.append(["role": "system", "content": ltmAnchor])
            }
            let history = eligible.count > keepRecentCount ? Array(eligible.suffix(keepRecentCount)) : eligible
            let latestFiles = history.last(where: { !($0.attachments ?? []).isEmpty })?.id
            do {
                for message in history {
                    var text = message.content
                    if message.id == latestFiles, let files = message.attachments {
                        let parts = try await AttachmentStore.shared.parts(files)
                        apiMessages.append(["role": "user", "content": Self.multimodal(text: text, parts: parts)])
                    } else if !text.isEmpty {
                        apiMessages.append(["role": message.role.rawValue, "content": text])
                    }
                }
            } catch {
                mutateMessage(sessionID: sessionID, messageID: assistantID) {
                    $0.errorText = "未能讀取附件，請重新匯入。\(error.localizedDescription)"
                }
                return
            }
        }

        let tools = OpenAIRelayClient.filteredToolsSchema(
            track: track,
            isDeepSeek: endpoint.isDeepSeek
        )
        let effectiveEffort = OpenAIRelayClient.effectiveReasoningEffort(
            userEffort: reasoning,
            model: model,
            track: track,
            isDeepSeek: endpoint.isDeepSeek
        )
        guard !Task.isCancelled else { return }
        var firstTtft: Int?
        var mutatedProjectFiles: [String] = []
        var ranAnyTools = false
        let turnStart = CFAbsoluteTimeGetCurrent()
        let maxRounds = Self.maxToolRounds

        activeTurns[sessionID]?.apiMessages = apiMessages
        activeTurns[sessionID]?.completedRounds = startRound

        for round in startRound..<maxRounds {
            if Task.isCancelled { break }
            renewBackgroundTask()
            updateActivityProgress(text: "第 \(round + 1) 步 · 正在檢索與分析…", chip: "第 \(round + 1)/\(maxRounds) 步")
            setStatusNote(round == 0 ? "正在思考與生成…" : "正在綜合第 \(round + 1) 步檢索結果…", for: sessionID, assistantID: assistantID)

            let compactMessages = Self.compactHistoricalToolMessages(apiMessages)
            let contentBeforeRound = sessions.first(where: { $0.id == sessionID })?
                .messages.first(where: { $0.id == assistantID })?.content ?? ""

            var roundResult: OpenAIRelayClient.ChatCompletionResult?
            var lastRoundError: Error?
            let retryDelays: [Double] = [1.2, 2.5, 5.0]

            for attempt in 0...retryDelays.count {
                if Task.isCancelled { return }
                do {
                    var payload: [String: Any] = [
                        "model": model,
                        "messages": compactMessages,
                        "stream": true,
                    ]
                    if !tools.isEmpty {
                        payload["tools"] = tools
                        payload["tool_choice"] = "auto"
                    }
                    if !endpoint.isDeepSeek {
                        let ctxSize = (track == .task || user.mode == .search) ? "medium" : "low"
                        payload["web_search_options"] = ["search_context_size": ctxSize]
                    }
                    OpenAIRelayClient.applyReasoningOptions(
                        to: &payload,
                        effort: effectiveEffort,
                        isDeepSeek: endpoint.isDeepSeek
                    )
                    if endpoint.isDeepSeek && user.mode == .search && round == 0 && resumedMessages == nil {
                        payload["tool_choice"] = ["type": "function", "function": ["name": "web_search"]] as [String: Any]
                    }
                    let requestBody = try JSONSerialization.data(withJSONObject: payload)
                    // Coalesce SSE token deltas into ~50ms batches to prevent iPad multi-thread UI thrash.
                    var pendingDelta = ""
                    var lastFlushTime = CFAbsoluteTimeGetCurrent()
                    let flushPending: @MainActor () -> Void = { [weak self] in
                        guard let self, self.activeTurns[sessionID]?.assistantID == assistantID, !pendingDelta.isEmpty else { return }
                        let chunk = pendingDelta
                        pendingDelta = ""
                        lastFlushTime = CFAbsoluteTimeGetCurrent()
                        self.setStatusNote(nil, for: sessionID, assistantID: assistantID)
                        self.mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
                            if !contentBeforeRound.isEmpty && m.content == contentBeforeRound {
                                if !contentBeforeRound.hasSuffix("\n\n") && !chunk.hasPrefix("\n\n") {
                                    m.content += (contentBeforeRound.hasSuffix("\n") || chunk.hasPrefix("\n")) ? "\n" : "\n\n"
                                }
                            }
                            m.content += chunk
                        }
                    }
                    let res = try await OpenAIRelayClient.shared.streamChatCompletion(
                        baseURL: endpoint.baseURL,
                        apiKey: endpoint.apiKey,
                        requestBody: requestBody,
                        onReasoning: { [weak self] in
                            await MainActor.run {
                                guard let self, self.activeTurns[sessionID]?.assistantID == assistantID else { return }
                                self.setStatusNote("正在深度思考…", for: sessionID, assistantID: assistantID)
                            }
                        }
                    ) { delta in
                        await MainActor.run {
                            guard !delta.isEmpty else { return }
                            pendingDelta += delta
                            if CFAbsoluteTimeGetCurrent() - lastFlushTime >= 0.05 {
                                flushPending()
                            }
                        }
                    }
                    flushPending()
                    roundResult = res
                    lastRoundError = nil
                    break
                } catch {
                    if Task.isCancelled { return }
                    lastRoundError = error
                    let canRetry = attempt < retryDelays.count && OpenAIRelayClient.isRetryableError(error)
                    if canRetry {
                        mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
                            m.content = contentBeforeRound
                        }
                        let delay = retryDelays[attempt]
                        setStatusNote("網絡波動，正在自動重連並繼續（\(attempt + 1)/\(retryDelays.count)）…", for: sessionID, assistantID: assistantID)
                        try? await Task.sleep(for: .seconds(delay))
                        continue
                    }
                    break
                }
            }

            guard let res = roundResult else {
                saveCheckpoint(sessionID: sessionID, messageID: assistantID, apiMessages: apiMessages, completedRounds: round)
                mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
                    // Roll back partial streamed prose so checkpoint resume never duplicates text.
                    if m.checkpointWireJSON != nil {
                        m.content = contentBeforeRound
                    }
                    m.canResume = true
                    m.errorText = (lastRoundError?.localizedDescription ?? "連線中斷") + "（已儲存前 \(round) 步成果，可從斷點繼續）"
                }
                persistSoon()
                return
            }

            guard !Task.isCancelled else { return }
            if firstTtft == nil { firstTtft = res.ttftMs }

            if res.toolCalls.isEmpty {
                let totalMs = Int((CFAbsoluteTimeGetCurrent() - turnStart) * 1000.0)
                mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
                    m.ttftMs = firstTtft
                    m.totalMs = totalMs
                    m.checkpointWireJSON = nil
                    m.canResume = false
                    m.completedRounds = round + 1
                }
                let slug = activeTurns[sessionID]?.workspaceSlug ?? workspaceSlug
                if !mutatedProjectFiles.isEmpty || (ranAnyTools && slug != SandboxWorkspaceStore.defaultProjectSlug) {
                    _ = try? await SandboxWorkspaceStore.shared.autoRecordTurnHandoff(
                        projectSlug: slug,
                        summary: String(res.text.prefix(260)),
                        touchedFiles: mutatedProjectFiles
                    )
                    await refreshSandboxWorkspace()
                }
                if userPrompt.count + res.text.count >= 120 {
                    if (try? await UserMemoryStore.shared.recordSubstantiveTurn()) == true {
                        Task { await self.runImmediateRetrospection() }
                    } else {
                        await refreshLongTermMemory()
                    }
                }
                WorkspacePilotHaptics.shared.success()
                return
            }
            ranAnyTools = true
            for tc in res.toolCalls {
                if let argData = tc.arguments.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: argData) as? [String: Any] {
                    if let rel = (parsed["relative_path"] as? String) ?? (parsed["output_path"] as? String) ?? (parsed["filename"] as? String),
                       !rel.isEmpty {
                        mutatedProjectFiles.append(rel)
                    } else if tc.name == "apply_patch" {
                        mutatedProjectFiles.append("apply_patch")
                    }
                }
            }

            let toolCallsWire: [[String: Any]] = res.toolCalls.map { tc in
                let safeArgs = tc.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : tc.arguments
                return [
                    "id": tc.id.isEmpty ? "call_\(UUID().uuidString.prefix(8))" : tc.id,
                    "type": "function",
                    "function": ["name": tc.name, "arguments": safeArgs],
                ]
            }
            var assistantWire: [String: Any] = [
                "role": "assistant",
                "content": res.text,
                "tool_calls": toolCallsWire,
            ]
            if endpoint.isDeepSeek && !res.reasoningContent.isEmpty {
                assistantWire["reasoning_content"] = res.reasoningContent
            }
            apiMessages.append(assistantWire)

            // Execute read-only search/inspect tools in parallel for high throughput,
            // while keeping stateful UI browser & image tools sequential.
            var resultsByIndex: [Int: ToolExecutionOutput] = [:]
            var parallelIndices: [Int] = []
            var sequentialIndices: [Int] = []
            for (idx, tc) in res.toolCalls.enumerated() {
                if Self.readOnlyParallelTools.contains(tc.name) {
                    parallelIndices.append(idx)
                } else {
                    sequentialIndices.append(idx)
                }
            }

            if parallelIndices.count > 1 {
                setStatusNote("正在並行執行 \(parallelIndices.count) 項檢索…", for: sessionID, assistantID: assistantID)
                let callsCopy = parallelIndices.map { ($0, res.toolCalls[$0].name, res.toolCalls[$0].arguments) }
                let slugForParallel = currentWorkspaceSlug
                await withTaskGroup(of: (Int, ToolExecutionOutput).self) { group in
                    for (idx, name, argsJSON) in callsCopy {
                        group.addTask { [weak self] in
                            guard let self else {
                                return (idx, ToolExecutionOutput(text: "已停止", imageDataURL: nil))
                            }
                            let out = await self.executeNativeTool(
                                name: name,
                                argumentsJSON: argsJSON,
                                sessionID: sessionID,
                                assistantID: assistantID,
                                track: track,
                                workspaceSlug: slugForParallel
                            )
                            return (idx, out)
                        }
                    }
                    for await (idx, out) in group {
                        resultsByIndex[idx] = out
                    }
                }
                if let updated = activeTurns[sessionID]?.workspaceSlug, !updated.isEmpty {
                    currentWorkspaceSlug = updated
                }
            } else {
                sequentialIndices.insert(contentsOf: parallelIndices, at: 0)
            }

            for idx in sequentialIndices {
                guard !Task.isCancelled else { return }
                let tc = res.toolCalls[idx]
                resultsByIndex[idx] = await executeNativeTool(
                    name: tc.name,
                    argumentsJSON: tc.arguments,
                    sessionID: sessionID,
                    assistantID: assistantID,
                    track: track,
                    workspaceSlug: currentWorkspaceSlug
                )
                if let updated = activeTurns[sessionID]?.workspaceSlug, !updated.isEmpty {
                    currentWorkspaceSlug = updated
                }
            }

            var visualPartsToInject: [[String: Any]] = []
            for (idx, tc) in res.toolCalls.enumerated() {
                let callID = (toolCallsWire[idx]["id"] as? String) ?? tc.id
                let out = resultsByIndex[idx] ?? ToolExecutionOutput(text: "工具未傳回結果", imageDataURL: nil)
                apiMessages.append([
                    "role": "tool",
                    "tool_call_id": callID,
                    "content": out.text,
                ])
                if let imgURL = out.imageDataURL {
                    visualPartsToInject.append(["type": "text", "text": "原件高清渲染圖（\(tc.name)）："])
                    visualPartsToInject.append(["type": "image_url", "image_url": ["url": imgURL]])
                }
            }
            if !visualPartsToInject.isEmpty {
                apiMessages.append(["role": "user", "content": visualPartsToInject])
            }

            // Compact historical tool payloads and base64 images in-place so 10+ concurrent sessions stay bounded.
            apiMessages = Self.compactHistoricalToolMessages(apiMessages, keepRecentVerbatim: 8, maxOldChars: 3600, keepRecentVisuals: 2)
            // Persist checkpoint after EVERY completed round so network loss never discards progress.
            activeTurns[sessionID]?.apiMessages = apiMessages
            activeTurns[sessionID]?.completedRounds = round + 1
            saveCheckpoint(sessionID: sessionID, messageID: assistantID, apiMessages: apiMessages, completedRounds: round + 1)
            persistSoon()
        }

        if !Task.isCancelled {
            saveCheckpoint(sessionID: sessionID, messageID: assistantID, apiMessages: apiMessages, completedRounds: maxRounds)
            mutateMessage(sessionID: sessionID, messageID: assistantID) {
                $0.canResume = true
                $0.errorText = "已完成 \(maxRounds) 輪深度檢索，已儲存進度；點擊「從斷點繼續」可再執行後續分析。"
            }
            persistSoon()
        }
    }

    private struct ToolExecutionOutput: Sendable {
        let text: String
        let imageDataURL: String?
    }

    private func saveCheckpoint(sessionID: UUID, messageID: UUID, apiMessages: [[String: Any]], completedRounds: Int) {
        let compactForDisk = Self.compactHistoricalToolMessages(apiMessages, keepRecentVerbatim: 8, maxOldChars: 2400)
        // Strip massive inline base64 images when persisting checkpoint JSON to UserDefaults/disk.
        let lightweight: [[String: Any]] = compactForDisk.map { msg in
            guard let parts = msg["content"] as? [[String: Any]] else { return msg }
            let filtered = parts.filter { ($0["type"] as? String) != "image_url" }
            var copy = msg
            copy["content"] = filtered.isEmpty ? "[已檢視原件圖像]" : filtered
            return copy
        }
        guard JSONSerialization.isValidJSONObject(lightweight),
              let data = try? JSONSerialization.data(withJSONObject: lightweight),
              let jsonStr = String(data: data, encoding: .utf8) else { return }
        mutateMessage(sessionID: sessionID, messageID: messageID) { m in
            m.checkpointWireJSON = jsonStr
            m.completedRounds = completedRounds
        }
    }

    private static func intArg(_ args: [String: Any], _ keys: String...) -> Int? {
        for key in keys {
            if let v = args[key] as? Int { return v }
            if let v = args[key] as? NSNumber, !(args[key] is Bool) { return v.intValue }
            if let s = args[key] as? String, let v = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) { return v }
        }
        return nil
    }

    private static func boolArg(_ args: [String: Any], _ keys: String...) -> Bool? {
        for key in keys {
            if let v = args[key] as? Bool { return v }
            if let s = args[key] as? String {
                let low = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if low == "true" || low == "1" { return true }
                if low == "false" || low == "0" { return false }
            }
        }
        return nil
    }

    private func executeNativeTool(
        name: String,
        argumentsJSON: String,
        sessionID: UUID,
        assistantID: UUID,
        track: WorkspacePilotComposerTrack = .task,
        workspaceSlug: String? = nil
    ) async -> ToolExecutionOutput {
        let boundSlug = workspaceSlug ?? activeTurns[sessionID]?.workspaceSlug ?? sessions.first(where: { $0.id == sessionID })?.activeWorkspaceSlug ?? defaultWorkspaceSlug
        let args = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8)) as? [String: Any]) ?? [:]
        let eventID = UUID()
        let label = Self.toolDisplayLabel(name, args: args)
        let eventAspectRatio: String?
        let eventDetail: String?
        if name == "generate_image" {
            let reqSize = args["size"] as? String ?? ""
            let effectiveSize = ["1024x1024", "1536x1024", "1024x1536"].contains(reqSize)
                ? reqSize
                : (["1024x1024", "1536x1024", "1024x1536"].contains(imageSize) ? imageSize : "1536x1024")
            switch effectiveSize {
            case "1024x1536": eventAspectRatio = "2:3"
            case "1024x1024": eventAspectRatio = "1:1"
            default: eventAspectRatio = "3:2"
            }
            let rawPrompt = (args["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            eventDetail = rawPrompt.isEmpty ? nil : String(rawPrompt.prefix(54))
        } else {
            eventAspectRatio = nil
            eventDetail = nil
        }
        setStatusNote(label, for: sessionID, assistantID: assistantID)

        mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
            m.toolEvents.append(ToolActivityEvent(
                id: eventID,
                toolName: name,
                summary: label,
                completed: false,
                aspectRatio: eventAspectRatio,
                detail: eventDetail
            ))
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        let output: String
        var imageDataURL: String?

        switch name {
        case "session_memory_read":
            let ledger = sessions.first(where: { $0.id == sessionID })?.memoryLedger
            output = ledger?.renderAnchorPrompt() ?? "<workspace-pilot-session-ledger>\n（目前尚未記錄結構化會話記憶，可在確認關鍵事實或數字後調用 session_memory_update 寫入。）\n</workspace-pilot-session-ledger>"

        case "session_memory_update":
            let goal = args["goal"] as? String
            let addFacts = args["add_facts"] as? [String]
            let addArtifacts = args["add_artifacts"] as? [String]
            let rawSteps = args["steps"] as? [[String: Any]]
            let parsedSteps: [LedgerStep]? = rawSteps?.compactMap { entry in
                guard let title = entry["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let st = LedgerStep.Status(rawValue: (entry["status"] as? String) ?? "todo") ?? .todo
                return LedgerStep(title: title, status: st)
            }
            if let sIdx = sessions.firstIndex(where: { $0.id == sessionID }) {
                var ledger = sessions[sIdx].memoryLedger ?? SessionMemoryLedger()
                ledger.merge(goal: goal, addFacts: addFacts, steps: parsedSteps, addArtifacts: addArtifacts)
                sessions[sIdx].memoryLedger = ledger
                persistSoon()
                output = "已更新會話記憶帳本：\n\n" + (ledger.renderAnchorPrompt() ?? "")
            } else {
                output = "找不到目前會話，未能更新記憶帳本。"
            }

        case "workspace_list":
            let slug = (args["project_slug"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? boundSlug
            do {
                let entries = try await SandboxWorkspaceStore.shared.listFiles(projectSlug: slug, includeHiddenMetadata: true)
                if entries.isEmpty {
                    output = "沙盒項目 `\(slug)` 目前尚無檔案。可使用 `workspace_write` 或 `apply_patch` 建立程式碼或報告檔案。"
                } else {
                    output = "沙盒項目 `\(slug)` 共有 \(entries.count) 份檔案：\n" + entries.map { e in
                        "- \(e.relativePath) (\(e.bytes) B)"
                    }.joined(separator: "\n")
                }
            } catch {
                output = "列出沙盒檔案失敗：\(error.localizedDescription)"
            }

        case "workspace_read":
            let slug = (args["project_slug"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? boundSlug
            let rel = args["relative_path"] as? String ?? ""
            let sLine = args["start_line"] as? Int ?? 1
            let mLines = args["max_lines"] as? Int ?? 220
            do {
                output = try await SandboxWorkspaceStore.shared.readFileWithLineNumbers(
                    projectSlug: slug,
                    relativePath: rel,
                    startLine: sLine,
                    maxLines: mLines
                )
            } catch {
                output = "讀取沙盒檔案失敗：\(error.localizedDescription)"
            }

        case "workspace_write":
            let slug = (args["project_slug"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? boundSlug
            let rel = args["relative_path"] as? String ?? ""
            let content = args["content"] as? String ?? ""
            do {
                output = try await SandboxWorkspaceStore.shared.writeTextFile(
                    projectSlug: slug,
                    relativePath: rel,
                    content: content
                )
                await refreshSandboxWorkspace()
            } catch {
                output = "寫入沙盒檔案失敗：\(error.localizedDescription)"
            }

        case "apply_patch":
            let slug = (args["project_slug"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? boundSlug
            let patchInput = args["input"] as? String ?? ""
            do {
                output = try await SandboxWorkspaceStore.shared.applyPatch(projectSlug: slug, patchText: patchInput)
                await refreshSandboxWorkspace()
            } catch {
                output = "套用程式碼補丁失敗：\(error.localizedDescription)"
            }

        case "workspace_eval_js":
            let slug = (args["project_slug"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? boundSlug
            let code = args["code"] as? String ?? ""
            do {
                output = try await SandboxWorkspaceStore.shared.evalJavaScript(projectSlug: slug, code: code)
            } catch {
                output = "沙盒腳本執行失敗：\(error.localizedDescription)"
            }

        case "schedule_list":
            if scheduleStore.tasks.isEmpty {
                output = "目前沒有任何本機定時任務。"
            } else {
                output = scheduleStore.tasks.map { t in
                    "- [\(t.enabled ? "啟用" : "停用")] \(t.title)（\(t.ruleDescription)）ID: \(t.id.uuidString)\n  指令：\(t.prompt)"
                }.joined(separator: "\n")
            }

        case "schedule_create":
            let title = args["title"] as? String ?? "定時任務"
            let prompt = args["prompt"] as? String ?? ""
            let rawRule = args["repeat_rule"] as? String ?? "daily"
            let rule = WorkspacePilotRepeatSchedule(rawValue: rawRule) ?? .daily
            let hour = args["hour"] as? Int ?? 9
            let minute = args["minute"] as? Int ?? 0
            let weekday = args["weekday"] as? Int ?? 2
            await requestNotificationPermissionIfNeeded()
            let created = scheduleStore.createTask(
                title: title, prompt: prompt, repeatRule: rule, hour: hour, minute: minute, weekday: weekday
            )
            output = "已建立本機定時任務：\(created.title)（\(created.ruleDescription)），ID: \(created.id.uuidString)。"

        case "schedule_toggle":
            let rawID = args["id"] as? String ?? ""
            guard let uuid = UUID(uuidString: rawID),
                  let updated = scheduleStore.toggleTask(id: uuid, enabled: args["enabled"] as? Bool) else {
                output = "找不到對應的定時任務 ID：\(rawID)"
                break
            }
            output = "已將「\(updated.title)」設為\(updated.enabled ? "啟用" : "停用")。"

        case "schedule_delete":
            let rawID = args["id"] as? String ?? ""
            guard let uuid = UUID(uuidString: rawID), scheduleStore.deleteTask(id: uuid) else {
                output = "找不到對應的定時任務 ID：\(rawID)"
                break
            }
            output = "已刪除定時任務（ID: \(rawID)）。"

        case "web_search":
            let q = args["query"] as? String ?? ""
            if let fast = await OpenAIRelayClient.shared.performNativeWebSearch(
                baseURL: GeneratedRelayConfig.baseURL,
                apiKey: GeneratedRelayConfig.apiKey,
                model: GeneratedRelayConfig.defaultChatModel,
                query: q
            ) {
                output = fast
            } else if track == .task {
                var search = URLComponents(string: "https://www.bing.com/search")
                search?.queryItems = [URLQueryItem(name: "q", value: q)]
                output = await browser.agentOpen(url: search?.url?.absoluteString ?? "", maxChars: 9000)
            } else {
                output = "未能完成即時網頁搜尋，請改用已知資訊作答或切換至「任務」模式深入檢索。"
            }

        case "browser_open":
            let url = args["url"] as? String ?? ""
            let maxC = args["maxChars"] as? Int ?? 7500
            output = await browser.agentOpen(url: url, maxChars: maxC, ownerSessionID: sessionID)

        case "browser_read":
            let maxC = args["maxChars"] as? Int ?? 7500
            output = await browser.agentRead(maxChars: maxC)

        case "browser_click":
            output = await browser.agentClick(selector: args["selector"] as? String, text: args["text"] as? String)

        case "browser_type":
            let text = args["text"] as? String ?? ""
            let submit = args["submit"] as? Bool ?? false
            output = await browser.agentType(
                selector: args["selector"] as? String,
                label: args["label"] as? String,
                text: text,
                submit: submit
            )

        case "browser_scroll":
            let px = args["pixels"] as? Int ?? 700
            output = await browser.agentScroll(pixels: px)

        case "browser_back":
            output = await browser.agentBack()

        case "browser_request_user", "browser_show":
            let reason = args["reason"] as? String ?? "請完成網頁登入或驗證後交回 AI"
            output = await browser.agentRequestUser(reason: reason, ownerSessionID: sessionID)

        case "generate_image":
            setStatusNote("正在生成圖片（GPT Image 2.6）…", for: sessionID, assistantID: assistantID)
            updateActivityProgress(text: "正在生成 AI 圖像…", chip: "生圖中")
            let prompt = args["prompt"] as? String ?? ""
            let reqSize = args["size"] as? String ?? ""
            let size = ["1024x1024", "1536x1024", "1024x1536"].contains(reqSize)
                ? reqSize
                : (["1024x1024", "1536x1024", "1024x1536"].contains(imageSize) ? imageSize : "1536x1024")
            var rawRel = (args["filename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            while rawRel.hasPrefix("./") { rawRel = String(rawRel.dropFirst(2)) }
            let cleanRel: String = {
                if rawRel.isEmpty || rawRel.contains("..") || rawRel.hasPrefix("/") {
                    return "assets/gen-\(UUID().uuidString.prefix(8)).png"
                }
                return rawRel.lowercased().hasSuffix(".png") ? rawRel : "\(rawRel).png"
            }()
            do {
                let media = try await OpenAIRelayClient.shared.generateImage(
                    baseURL: GeneratedRelayConfig.baseURL,
                    apiKey: GeneratedRelayConfig.apiKey,
                    prompt: prompt,
                    size: size
                )
                guard !Task.isCancelled, sessions.contains(where: { $0.id == sessionID }) else {
                    try? FileManager.default.removeItem(atPath: media.filePath)
                    return ToolExecutionOutput(text: "已停止", imageDataURL: nil)
                }
                let copiedDestURL = try? await SandboxWorkspaceStore.shared.resolveFileURL(
                    projectSlug: boundSlug,
                    relativePath: cleanRel,
                    mustExist: false
                )
                var copiedRelNote = ""
                if let destURL = copiedDestURL {
                    let srcPath = media.filePath
                    let wroteOK = await Task.detached(priority: .utility) { () -> Bool in
                        guard let srcData = try? Data(contentsOf: URL(fileURLWithPath: srcPath)) else { return false }
                        do {
                            try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try srcData.write(to: destURL, options: .atomic)
                            return true
                        } catch {
                            return false
                        }
                    }.value
                    guard !Task.isCancelled, sessions.contains(where: { $0.id == sessionID }) else {
                        try? FileManager.default.removeItem(atPath: media.filePath)
                        try? FileManager.default.removeItem(at: destURL)
                        return ToolExecutionOutput(text: "已停止", imageDataURL: nil)
                    }
                    if wroteOK {
                        await refreshSandboxWorkspace()
                        copiedRelNote = "，並同步寫入沙盒項目 `\(cleanRel)`（可直接用於 office_create_pptx / office_create_docx）"
                    }
                }
                mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
                    m.mediaItems.append(media)
                }
                output = "已成功生成圖片（\(media.width)×\(media.height)，模型 \(media.model)）\(copiedRelNote)，並已內嵌渲染在對話卡片中。"
            } catch {
                output = "生成圖片失敗：\(error.localizedDescription)"
            }

        case "project_create_or_switch":
            let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let goal = args["goal"] as? String
            if name.isEmpty {
                output = "請提供項目名稱。"
            } else {
                let slug = SandboxWorkspaceStore.sanitizeSlug(name)
                do {
                    _ = try await SandboxWorkspaceStore.shared.ensureProject(slug: slug, displayName: name, goal: goal)
                    guard !Task.isCancelled, sessions.contains(where: { $0.id == sessionID }) else {
                        return ToolExecutionOutput(text: "已停止", imageDataURL: nil)
                    }
                    // Bind project strictly to the calling sessionID so background turns never hijack the active chat!
                    activeTurns[sessionID]?.workspaceSlug = slug
                    if let sIdx = sessions.firstIndex(where: { $0.id == sessionID }) {
                        sessions[sIdx].activeWorkspaceSlug = slug
                    }
                    if activeSessionID == sessionID {
                        defaultWorkspaceSlug = slug
                    }
                    persistSoon()
                    await refreshSandboxWorkspace()
                    output = "已建立並切換至標準化沙盒項目「\(name)」（slug: `\(slug)`），已自動準備 `MEMORY.md`、`.workspace-pilot/HANDOFF.md`、`.workspace-pilot/TASK_LEDGER.md`、`inputs/`、`assets/`、`outputs/`。"
                } catch {
                    output = "建立沙盒項目失敗：\(error.localizedDescription)"
                }
            }

        case "project_handoff_update":
            let summary = (args["summary"] as? String) ?? ""
            let touched = (args["touched_files"] as? [String]) ?? []
            let facts = (args["verified_facts"] as? [String]) ?? []
            let nextSteps = (args["next_steps"] as? [String]) ?? []
            do {
                let text = try await SandboxWorkspaceStore.shared.autoRecordTurnHandoff(
                    projectSlug: boundSlug,
                    summary: summary,
                    touchedFiles: touched,
                    facts: facts,
                    nextSteps: nextSteps
                )
                await refreshSandboxWorkspace()
                output = "已更新跨對話交接（.workspace-pilot/HANDOFF.md 及 MEMORY.md）：\n\n\(text)"
            } catch {
                output = "更新交接失敗：\(error.localizedDescription)"
            }

        case "long_term_memory_update":
            do {
                let snap: LongTermMemorySnapshot
                if let rep = args["replace_md"] as? String, !rep.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    snap = try await UserMemoryStore.shared.saveContent(rep)
                } else if let entry = args["add_entry"] as? String, !entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    snap = try await UserMemoryStore.shared.appendEntry(entry)
                } else {
                    snap = try await UserMemoryStore.shared.loadSnapshot()
                }
                longTermMemory = snap
                output = "已更新用戶長期記憶（LONG_TERM_MEMORY.md）：\n\n\(String(snap.content.prefix(1200)))"
            } catch {
                output = "更新長期記憶失敗：\(error.localizedDescription)"
            }

        case "office_create_pptx":
            let rawOut = (args["output_path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "outputs/presentation.pptx"
            let relOut = rawOut.lowercased().hasSuffix(".pptx") ? rawOut : "\(rawOut).pptx"
            let slug = boundSlug
            do {
                let outURL = try await SandboxWorkspaceStore.shared.resolveFileURL(projectSlug: slug, relativePath: relOut, mustExist: false)
                let projectRoot = try await SandboxWorkspaceStore.shared.ensureProject(slug: slug)
                var normalizedSpec = args
                if let dt = args["deck_title"] as? String { normalizedSpec["deckTitle"] = dt }
                if let ato = Self.boolArg(args, "allow_text_only", "allowTextOnly") { normalizedSpec["allowTextOnly"] = ato }
                let specData = try JSONSerialization.data(withJSONObject: normalizedSpec)
                let built = try await Task.detached(priority: .userInitiated) {
                    let localSpec = (try? JSONSerialization.jsonObject(with: specData) as? [String: Any]) ?? [:]
                    return try OfficeDocumentBuilder.buildPPTX(spec: localSpec, outputURL: outURL) { imgRel in
                        let candidate = projectRoot.appending(path: imgRel.trimmingCharacters(in: .whitespacesAndNewlines))
                            .resolvingSymlinksInPath().standardizedFileURL
                        let prefix = projectRoot.path.hasSuffix("/") ? projectRoot.path : projectRoot.path + "/"
                        guard candidate.path.hasPrefix(prefix), FileManager.default.fileExists(atPath: candidate.path) else {
                            throw OfficeBuilderError.missingImage("找不到配圖檔案：\(imgRel)（請先以 generate_image 寫入 assets/）")
                        }
                        let data = try Data(contentsOf: candidate)
                        return (data, candidate.pathExtension)
                    }
                }.value
                guard !Task.isCancelled, sessions.contains(where: { $0.id == sessionID }) else {
                    try? FileManager.default.removeItem(at: outURL)
                    return ToolExecutionOutput(text: "已停止", imageDataURL: nil)
                }
                await refreshSandboxWorkspace()
                let pptFile = GeneratedOfficeFile(
                    fileName: outURL.lastPathComponent,
                    relativePath: relOut,
                    filePath: outURL.path,
                    kind: "pptx",
                    summary: "\(built.slideCount) 頁簡報 · \(built.imageCount) 張配圖",
                    bytes: built.bytes
                )
                mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
                    var list = m.generatedFiles ?? []
                    list.append(pptFile)
                    m.generatedFiles = list
                }
                output = "已生成 PowerPoint 簡報：`\(relOut)`（主題 `\(built.theme)`，共 \(built.slideCount) 頁，內嵌 \(built.imageCount) 張配圖，\(built.bytes) 位元組）。交付卡片已直接顯示於對話中，用戶可點擊預覽或分享。"
            } catch {
                output = "生成 PPTX 失敗：\(error.localizedDescription)"
            }

        case "office_create_docx":
            let rawOut = (args["output_path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "outputs/report.docx"
            let relOut = rawOut.lowercased().hasSuffix(".docx") ? rawOut : "\(rawOut).docx"
            let slug = boundSlug
            do {
                let outURL = try await SandboxWorkspaceStore.shared.resolveFileURL(projectSlug: slug, relativePath: relOut, mustExist: false)
                let projectRoot = try await SandboxWorkspaceStore.shared.ensureProject(slug: slug)
                let specData = try JSONSerialization.data(withJSONObject: args)
                let built = try await Task.detached(priority: .userInitiated) {
                    let localSpec = (try? JSONSerialization.jsonObject(with: specData) as? [String: Any]) ?? [:]
                    return try OfficeDocumentBuilder.buildDOCX(spec: localSpec, outputURL: outURL) { imgRel in
                        let candidate = projectRoot.appending(path: imgRel.trimmingCharacters(in: .whitespacesAndNewlines))
                            .resolvingSymlinksInPath().standardizedFileURL
                        let prefix = projectRoot.path.hasSuffix("/") ? projectRoot.path : projectRoot.path + "/"
                        guard candidate.path.hasPrefix(prefix), FileManager.default.fileExists(atPath: candidate.path) else {
                            throw OfficeBuilderError.missingImage("找不到插圖檔案：\(imgRel)")
                        }
                        return (try Data(contentsOf: candidate), candidate.pathExtension)
                    }
                }.value
                guard !Task.isCancelled, sessions.contains(where: { $0.id == sessionID }) else {
                    try? FileManager.default.removeItem(at: outURL)
                    return ToolExecutionOutput(text: "已停止", imageDataURL: nil)
                }
                await refreshSandboxWorkspace()
                let docFile = GeneratedOfficeFile(
                    fileName: outURL.lastPathComponent,
                    relativePath: relOut,
                    filePath: outURL.path,
                    kind: "docx",
                    summary: "Word 文件 · \(built.blockCount) 區塊",
                    bytes: built.bytes
                )
                mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
                    var list = m.generatedFiles ?? []
                    list.append(docFile)
                    m.generatedFiles = list
                }
                output = "已生成 Word 文件：`\(relOut)`（香港繁體 PingFang HK，共 \(built.blockCount) 個區塊，\(built.bytes) 位元組）。交付卡片已直接顯示於對話中，用戶可點擊預覽或分享。"
            } catch {
                output = "生成 DOCX 失敗：\(error.localizedDescription)"
            }

        case "office_create_xlsx":
            let rawOut = (args["output_path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "outputs/model.xlsx"
            let relOut = rawOut.lowercased().hasSuffix(".xlsx") ? rawOut : "\(rawOut).xlsx"
            let slug = boundSlug
            do {
                let outURL = try await SandboxWorkspaceStore.shared.resolveFileURL(projectSlug: slug, relativePath: relOut, mustExist: false)
                let specData = try JSONSerialization.data(withJSONObject: args)
                let built = try await Task.detached(priority: .userInitiated) {
                    let localSpec = (try? JSONSerialization.jsonObject(with: specData) as? [String: Any]) ?? [:]
                    return try OfficeDocumentBuilder.buildXLSX(spec: localSpec, outputURL: outURL)
                }.value
                guard !Task.isCancelled, sessions.contains(where: { $0.id == sessionID }) else {
                    try? FileManager.default.removeItem(at: outURL)
                    return ToolExecutionOutput(text: "已停止", imageDataURL: nil)
                }
                await refreshSandboxWorkspace()
                let xlsFile = GeneratedOfficeFile(
                    fileName: outURL.lastPathComponent,
                    relativePath: relOut,
                    filePath: outURL.path,
                    kind: "xlsx",
                    summary: "Excel · \(built.sheetCount) 工作表",
                    bytes: built.bytes
                )
                mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
                    var list = m.generatedFiles ?? []
                    list.append(xlsFile)
                    m.generatedFiles = list
                }
                output = "已生成 Excel 試算表：`\(relOut)`（共 \(built.sheetCount) 個工作表，含動態公式，\(built.bytes) 位元組）。交付卡片已直接顯示於對話中，用戶可點擊預覽或分享。"
            } catch {
                output = "生成 XLSX 失敗：\(error.localizedDescription)"
            }

        default:
            output = "未知工具：\(name)"
        }

        guard !Task.isCancelled else { return ToolExecutionOutput(text: "已停止", imageDataURL: nil) }
        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
            if let i = m.toolEvents.firstIndex(where: { $0.id == eventID }) {
                m.toolEvents[i] = ToolActivityEvent(
                    id: eventID,
                    toolName: name,
                    summary: label,
                    durationMs: elapsedMs,
                    completed: true,
                    aspectRatio: m.toolEvents[i].aspectRatio,
                    detail: m.toolEvents[i].detail
                )
            }
        }
        return ToolExecutionOutput(text: output, imageDataURL: imageDataURL)
    }

    private static func toolDisplayLabel(_ name: String, args: [String: Any]) -> String {
        switch name {
        case "session_memory_read": return "讀取會話記憶帳本"
        case "session_memory_update": return "更新會話記憶帳本"
        case "workspace_list": return "檢視沙盒項目檔案清單"
        case "workspace_read": return "讀取沙盒檔案：\(args["relative_path"] as? String ?? "")"
        case "workspace_write": return "寫入沙盒檔案：\(args["relative_path"] as? String ?? "")"
        case "apply_patch": return "套用程式碼補丁"
        case "workspace_eval_js": return "執行沙盒腳本"
        case "schedule_list": return "查看本機定時任務"
        case "schedule_create": return "建立本機定時任務"
        case "schedule_toggle": return "更新定時任務狀態"
        case "schedule_delete": return "刪除本機定時任務"
        case "web_search": return "搜尋公開網頁：\(args["query"] as? String ?? "")"
        case "browser_open": return "內置瀏覽器開啟：\(args["url"] as? String ?? "")"
        case "browser_read": return "內置瀏覽器讀取頁面"
        case "browser_click": return "內置瀏覽器點擊元素"
        case "browser_type": return "內置瀏覽器輸入內容"
        case "browser_scroll": return "內置瀏覽器捲動閱讀"
        case "browser_back": return "內置瀏覽器返回上頁"
        case "browser_request_user", "browser_show":
            if let rawReason = args["reason"] as? String {
                let clean = rawReason.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    let clipped = clean.count > 28 ? String(clean.prefix(28)) + "…" : clean
                    return "內置瀏覽器協助：\(clipped)"
                }
            }
            return "等待用戶在內置瀏覽器確認操作"
        case "generate_image": return "生成 AI 圖像（GPT Image 2.6）"
        case "project_create_or_switch": return "初始化沙盒項目：\(args["name"] as? String ?? "")"
        case "project_handoff_update": return "更新跨對話自動交接"
        case "long_term_memory_update": return "更新長期記憶偏好"
        case "office_create_pptx": return "生成圖文簡報：\(args["output_path"] as? String ?? "outputs/deck.pptx")"
        case "office_create_docx": return "生成 Word 報告：\(args["output_path"] as? String ?? "outputs/report.docx")"
        case "office_create_xlsx": return "生成 Excel 試算表：\(args["output_path"] as? String ?? "outputs/model.xlsx")"
        default: return name
        }
    }

    /// Compacts older history into `session.memoryLedger`, falling back cleanly to
    /// deterministic local excerpt rollover if the relay is unreachable so chat never stalls.
    private func compactSliceIntoLedger(
        sessionID: UUID,
        slice: [ChatMessage],
        newCompactedCount: Int,
        model: String
    ) async {
        guard !slice.isEmpty,
              compactingSessionIDs.insert(sessionID).inserted,
              let sIdx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        defer { compactingSessionIDs.remove(sessionID) }
        let baseLedger = sessions[sIdx].memoryLedger ?? SessionMemoryLedger()
        var fileArtifacts: [String] = []
        for msg in slice {
            for f in msg.attachments ?? [] { fileArtifacts.append(f.fileName) }
            for m in msg.mediaItems { fileArtifacts.append("AI海報(\(m.aspectRatio))") }
        }
        let addedSummary: String
        let addedFacts: [String]
        do {
            let ep = RelayModelCatalog.endpoint(for: model)
            let result = try await OpenAIRelayClient.shared.compactConversationHistory(
                baseURL: ep.baseURL,
                apiKey: ep.apiKey,
                model: model,
                existingLedger: baseLedger,
                messagesToCompact: slice
            )
            addedSummary = result.summary
            addedFacts = result.extractedFacts
        } catch {
            addedSummary = slice.suffix(8).map { msg -> String in
                let who = msg.role == .user ? "用戶" : "助手"
                let snippet = msg.content.replacingOccurrences(of: "\n", with: " ").prefix(180)
                return "• \(who): \(snippet)"
            }.joined(separator: "\n")
            addedFacts = []
        }
        // Re-fetch latest ledger after the await so concurrent session_memory_update calls are never overwritten.
        guard let latestIdx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        var latestLedger = sessions[latestIdx].memoryLedger ?? SessionMemoryLedger()
        if !addedSummary.isEmpty {
            if latestLedger.compactedSummary.isEmpty {
                latestLedger.compactedSummary = String(addedSummary.prefix(SessionMemoryLedger.maxSummaryChars))
            } else {
                let combined = "\(latestLedger.compactedSummary)\n\n\(addedSummary)"
                latestLedger.compactedSummary = String(combined.suffix(SessionMemoryLedger.maxSummaryChars))
            }
        }
        latestLedger.merge(addFacts: addedFacts, addArtifacts: fileArtifacts)
        latestLedger.compactedMessageCount = max(latestLedger.compactedMessageCount, newCompactedCount)
        sessions[latestIdx].memoryLedger = latestLedger
        persistSoon()
    }

    /// Manual `/compact`-equivalent action surfaced in the iOS Workspace sheet.
    func compactActiveSessionMemoryNow() async -> String {
        guard let session = activeSession else { return "目前無活躍對話。" }
        guard !compactingSessionIDs.contains(session.id) else { return "正在壓縮整理記憶，請稍候。" }
        let eligible = session.messages.filter { $0.errorText == nil && $0.role != .system }
        guard eligible.count > 4 else { return "目前對話較短，暫無需壓縮（保留全部原文）。" }
        let keepTail = 6
        let current = min(max(0, session.memoryLedger?.compactedMessageCount ?? 0), eligible.count)
        let targetCompacted = max(current, eligible.count - keepTail)
        guard targetCompacted > current else { return "歷史記憶已是最新壓縮狀態。" }
        let slice = Array(eligible[current..<targetCompacted])
        await compactSliceIntoLedger(sessionID: session.id, slice: slice, newCompactedCount: targetCompacted, model: selectedModel)
        return "已將前 \(targetCompacted) 則訊息結構化歸檔至記憶帳本。"
    }

    func clearActiveSessionLedger() {
        guard let id = activeSessionID, let sIdx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[sIdx].memoryLedger = nil
        persistSoon()
    }

    func refreshSandboxWorkspace() async {
        let slug = activeWorkspaceSlug
        let projects = (try? await SandboxWorkspaceStore.shared.listProjects()) ?? []
        let files = (try? await SandboxWorkspaceStore.shared.listFiles(projectSlug: slug)) ?? []
        sandboxProjects = projects
        sandboxFiles = files
    }

    func selectSandboxProject(_ slug: String) async {
        defaultWorkspaceSlug = slug
        if let id = activeSessionID {
            mutateSession(id) { $0.activeWorkspaceSlug = slug }
            persistSoon()
        }
        await refreshSandboxWorkspace()
    }

    func createSandboxProject(name: String, goal: String?) async {
        let slug = SandboxWorkspaceStore.sanitizeSlug(name)
        _ = try? await SandboxWorkspaceStore.shared.ensureProject(slug: slug, displayName: name, goal: goal)
        await selectSandboxProject(slug)
    }

    func refreshLongTermMemory() async {
        longTermMemory = try? await UserMemoryStore.shared.loadSnapshot()
    }

    func saveLongTermMemory(_ content: String) async {
        longTermMemory = try? await UserMemoryStore.shared.saveContent(content)
    }

    func setAutoRetrospect(_ enabled: Bool) async {
        longTermMemory = try? await UserMemoryStore.shared.setAutoRetrospectEnabled(enabled)
    }

    func runImmediateRetrospection() async {
        guard !isRetrospecting else { return }
        isRetrospecting = true
        defer { isRetrospecting = false }

        var digestLines: [String] = []
        for s in sessions.prefix(5) {
            if let ledger = s.memoryLedger, !ledger.confirmedFacts.isEmpty {
                let sample = ledger.confirmedFacts.suffix(2).joined(separator: "；")
                digestLines.append("- 對話「\(s.title)」：\(sample)")
            } else if s.messages.count >= 2 {
                digestLines.append("- 對話「\(s.title)」：共 \(s.messages.count) 則訊息")
            }
        }
        if let handoff = try? await SandboxWorkspaceStore.shared.readMetadataText(
            projectSlug: activeWorkspaceSlug,
            relativePath: SandboxWorkspaceStore.handoffRelativePath
        ) {
            if let line = handoff.components(separatedBy: "\n").first(where: { $0.hasPrefix("- 最新狀態摘要：") }) {
                digestLines.append("- 項目「\(activeWorkspaceSlug)」：\(line.replacingOccurrences(of: "- 最新狀態摘要：", with: ""))")
            }
        }
        let digest = digestLines.isEmpty
            ? "- 已完成定期復盤檢視，目前偏好與規範運作正常。"
            : digestLines.joined(separator: "\n")
        longTermMemory = try? await UserMemoryStore.shared.markRetrospectionCompleted(appendingDigest: digest)
    }

    nonisolated static func sanitizeRestoredSessions(_ input: [ChatSession]) -> [ChatSession] {
        input.map { session in
            var cleaned = session
            cleaned.messages = session.messages.map { msg in
                var updated = msg
                updated.toolEvents = msg.toolEvents.map { ev in
                    ev.completed ? ev : ToolActivityEvent(
                        id: ev.id,
                        toolName: ev.toolName,
                        summary: ev.summary,
                        durationMs: ev.durationMs,
                        completed: true
                    )
                }
                if updated.role == .assistant &&
                    updated.content.isEmpty &&
                    updated.errorText == nil &&
                    updated.mediaItems.isEmpty &&
                    (updated.generatedFiles ?? []).isEmpty {
                    updated.errorText = "上次生成已中斷，點擊可重試。"
                }
                return updated
            }
            return cleaned
        }
    }

    private func mutateSession(_ id: UUID, _ body: (inout ChatSession) -> Void) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        body(&sessions[idx])
    }

    private func mutateMessage(sessionID: UUID, messageID: UUID, _ body: (inout ChatMessage) -> Void) {
        guard let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
              let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageID }) else { return }
        body(&sessions[sIdx].messages[mIdx])
        sessions[sIdx].updatedAt = Date()
    }

    func persistSoon() {
        saveGeneration &+= 1
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }
            let gen = self.saveGeneration
            let snapshot = self.sessions
            self.persistTask = nil
            await ConversationStore.shared.saveSessions(snapshot, generation: gen)
        }
    }

    func flushPendingPersistence() async {
        persistTask?.cancel()
        persistTask = nil
        saveGeneration &+= 1
        let gen = saveGeneration
        let snapshot = sessions
        let bgID = UIApplication.shared.beginBackgroundTask(withName: "WorkspacePilotFlushPersistence") {}
        defer {
            if bgID != .invalid {
                UIApplication.shared.endBackgroundTask(bgID)
            }
        }
        await ConversationStore.shared.saveSessions(snapshot, generation: gen)
    }
}

extension AppController {
    nonisolated static func multimodal(text: String, parts: [String]) -> [[String: Any]] {
        var result: [[String: Any]] = [["type": "text", "text": text]]
        for part in parts {
            if part.hasPrefix("data:image/jpeg;base64,") {
                result.append(["type": "image_url", "image_url": ["url": part]])
            } else {
                result.append(["type": "text", "text": part])
            }
        }
        return result
    }

    func updateSession(_ id: UUID, title: String? = nil, pinned: Bool? = nil) {
        mutateSession(id) { session in
            if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                session.title = title
            }
            if let pinned { session.pinned = pinned }
        }
        persistSoon()
    }

    func removeUnused(_ files: [ChatAttachment], excluding id: UUID? = nil) {
        let retained = Set(sessions.filter { $0.id != id }.flatMap { $0.messages.flatMap { $0.attachments ?? [] } }
            + drafts.values.flatMap { $0.files })
        Task {
            do { try await AttachmentStore.shared.remove(files.filter { !retained.contains($0) }) }
            catch { importError = error.localizedDescription }
        }
    }

    func importFiles(_ urls: [URL]) async {
        guard !importing, let id = activeSessionID else { return }
        importing = true
        defer { importing = false }
        for url in urls {
            guard (drafts[id]?.files.count ?? 0) < ChatAttachment.limit else {
                importError = "每次只可加入 \(ChatAttachment.limit) 個附件，其餘檔案未有匯入。"
                break
            }
            do { add(try await AttachmentStore.shared.load(url), to: id) }
            catch { importError = error.localizedDescription }
        }
    }

    func add(_ file: ChatAttachment, to id: UUID) {
        guard sessions.contains(where: { $0.id == id }) else { return removeUnused([file]) }
        if (drafts[id]?.files.count ?? 0) >= ChatAttachment.limit {
            importError = "每次只可加入 \(ChatAttachment.limit) 個附件。"
            return removeUnused([file])
        }
        if drafts[id]?.files.contains(file) != true { drafts[id, default: Draft()].files.append(file) }
    }

    func receiveShares() async {
        guard ready, !importing, let folder = ShareInbox.folder,
              FileManager.default.fileExists(atPath: folder.path) else { return }
        importing = true
        defer { importing = false }
        let batches: [URL]
        do {
            batches = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                  options: .skipsHiddenFiles)
        } catch {
            importError = error.localizedDescription
            return
        }
        var failedBatches = 0
        for batch in batches where UUID(uuidString: batch.lastPathComponent) != nil {
            do {
                let data = try Data(contentsOf: batch.appending(path: ShareInbox.manifestName))
                let manifest = try JSONDecoder().decode(ShareInbox.Manifest.self, from: data)
                let targetID: UUID
                if isActiveSessionStreaming {
                    var bgSession = ChatSession()
                    bgSession.activeWorkspaceSlug = defaultWorkspaceSlug
                    sessions.insert(bgSession, at: 0)
                    targetID = bgSession.id
                } else {
                    createNewSession()
                    guard let id = activeSessionID else { return }
                    targetID = id
                }
                setDraftText(manifest.text ?? manifest.subject ?? "", for: targetID)
                var missed = manifest.skipped.count
                for file in manifest.files {
                    guard file.name == (file.name as NSString).lastPathComponent, file.name != "..",
                          (drafts[targetID]?.files.count ?? 0) < ChatAttachment.limit else { missed += 1; continue }
                    do { add(try await AttachmentStore.shared.load(batch.appending(path: file.name)), to: targetID) }
                    catch { missed += 1 }
                }
                if missed > 0 { importError = "有 \(missed) 個分享項目超出限制或格式不支援，請從原應用程式重新選取。" }
                try? FileManager.default.removeItem(at: batch)
            } catch {
                failedBatches += 1
                try? FileManager.default.removeItem(at: batch)
            }
        }
        if failedBatches > 0 {
            importError = "有 \(failedBatches) 個損壞的分享批次已略過並清理，不影響後續分享。"
        }
    }

    func setNotifications(_ enabled: Bool) async {
        notificationError = nil
        do {
            if enabled {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                if !granted { throw WorkspaceError("請在系統設定允許 Workspace Pilot 傳送通知。") }
            }
            notificationsEnabled = enabled
            UserDefaults.standard.set(enabled, forKey: "notify")
            scheduleStore.resyncAllNotifications(enabled: enabled)
        } catch { notificationError = error.localizedDescription }
    }

    private func startActivity(session: UUID) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let title = sessions.first(where: { $0.id == session })?.title ?? "Workspace Pilot"
        let state = DSHLiveAttributes.ContentState(
            kind: "running",
            mood: "working",
            title: title,
            text: "正在分析與規劃…",
            chip: "進行中",
            since: Date(),
            until: nil,
            host: "native",
            session: session.uuidString,
            event: nil,
            art: nil,
            pixelArt: false,
            tint: 0xff1c1d21,
            tintDark: 0xfff0f1f4,
            canStop: true,
            stopLabel: "停止",
            staleLabel: "請開啟應用程式查看進度",
            progress: 0.16
        )
        do {
            activityID = try Activity.request(
                attributes: DSHLiveAttributes(),
                content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
            ).id
        } catch { notificationError = "即時動態未能啟動。\(error.localizedDescription)" }
    }

    private func updateActivityProgress(text: String, chip: String, progress: Double? = nil) {
        guard let id = activityID else { return }
        let sessionUUID = streamingSessionID ?? activeSessionID
        let title = sessions.first(where: { $0.id == sessionUUID })?.title ?? "Workspace Pilot"
        let rounds = sessionUUID.flatMap { activeTurns[$0]?.completedRounds } ?? 0
        let pct = progress ?? min(0.88, 0.28 + Double(rounds) * 0.12)
        let state = DSHLiveAttributes.ContentState(
            kind: "running",
            mood: "working",
            title: title,
            text: text,
            chip: chip,
            since: Date(),
            until: nil,
            host: "native",
            session: sessionUUID?.uuidString ?? "",
            event: nil,
            art: nil,
            pixelArt: false,
            tint: 0xff1c1d21,
            tintDark: 0xfff0f1f4,
            canStop: true,
            stopLabel: "停止",
            staleLabel: "請開啟應用程式查看進度",
            progress: pct
        )
        Task.detached {
            let current = Activity<DSHLiveAttributes>.activities.first { $0.id == id }
            await current?.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(600)))
        }
    }

    func beginVoiceLiveActivity() {
        guard activityID == nil, voiceActivityID == nil,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let sessionUUID = activeSessionID
        let state = DSHLiveAttributes.ContentState(
            kind: "listening",
            mood: "listening",
            title: "Workspace Pilot 語音",
            text: "正在聆聽您的語音…",
            chip: "聆聽中",
            since: Date(),
            until: nil,
            host: "native",
            session: sessionUUID?.uuidString ?? "",
            event: nil,
            art: nil,
            pixelArt: false,
            tint: 0xff2973f5,
            tintDark: 0xff5ea6ff,
            canStop: false,
            stopLabel: "停止",
            staleLabel: "已結束",
            progress: nil
        )
        voiceActivityID = try? Activity.request(
            attributes: DSHLiveAttributes(),
            content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(150))
        ).id
    }

    func endVoiceLiveActivity() {
        guard let id = voiceActivityID else { return }
        voiceActivityID = nil
        Task.detached {
            let current = Activity<DSHLiveAttributes>.activities.first { $0.id == id }
            await current?.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func finishActivity(failed: Bool = false, sessionID: UUID? = nil) {
        guard let id = activityID else { return }
        activityID = nil
        let sessionUUID = sessionID ?? streamingSessionID ?? activeSessionID
        let title = sessions.first(where: { $0.id == sessionUUID })?.title ?? "Workspace Pilot"
        let finalState = DSHLiveAttributes.ContentState(
            kind: failed ? "failed" : "done",
            mood: failed ? "error" : "happy",
            title: title,
            text: failed ? "請求未完成" : "回覆已就緒",
            chip: failed ? "失敗" : "完成",
            since: nil,
            until: nil,
            host: "native",
            session: sessionUUID?.uuidString ?? "",
            event: nil,
            art: nil,
            pixelArt: false,
            tint: 0xff1c1d21,
            tintDark: 0xfff0f1f4,
            canStop: false,
            stopLabel: "停止",
            staleLabel: "已結束",
            progress: failed ? nil : 1.0
        )
        Task.detached {
            let current = Activity<DSHLiveAttributes>.activities.first { $0.id == id }
            await current?.update(ActivityContent(state: finalState, staleDate: Date().addingTimeInterval(10)))
            try? await Task.sleep(for: .seconds(4))
            await current?.end(ActivityContent(state: finalState, staleDate: nil), dismissalPolicy: .immediate)
        }
    }

    private func finishTurn(_ session: UUID, id: UUID) {
        activeTurns.removeValue(forKey: session)
        let targetMsg = sessions.first(where: { $0.id == session })?.messages.first(where: { $0.id == id })
        let failed = targetMsg?.errorText != nil
        if activeTurns.isEmpty {
            endLongTaskKeepAlive()
            browser.finishAgentSession()
            finishActivity(failed: failed, sessionID: session)
        } else {
            updateActivityProgress(text: "其他對話仍在生成中…", chip: "進行中")
        }
        mutateMessage(sessionID: session, messageID: id) {
            if $0.content.isEmpty && $0.mediaItems.isEmpty && ($0.generatedFiles ?? []).isEmpty && $0.errorText == nil {
                $0.errorText = "未取得完整回覆，請重試。"
            }
        }
        persistSoon()
        let postFailed = sessions.first(where: { $0.id == session })?.messages.first(where: { $0.id == id })?.errorText != nil
        if notificationsEnabled && UIApplication.shared.applicationState != .active {
            let content = UNMutableNotificationContent()
            content.title = "Workspace Pilot"
            content.body = postFailed ? "請求未完成，請開啟對話查看。" : "回覆已準備好。"
            content.sound = .default
            let request = UNNotificationRequest(identifier: session.uuidString, content: content, trigger: nil)
            Task {
                do { try await UNUserNotificationCenter.current().add(request) }
                catch { notificationError = error.localizedDescription }
            }
        }
        // Resume queued background auto-resume sessions without hijacking the user's current chat.
        if UIApplication.shared.applicationState == .active && activeTurns.count < 2,
           let nextSession = sessions.first(where: { s in
               guard activeTurns[s.id] == nil, let last = s.messages.last else { return false }
               return last.role == .assistant && last.canResume == true && last.autoResumePending == true && last.checkpointWireJSON != nil
           }),
           let nextMsg = nextSession.messages.last {
            let sid = nextSession.id
            let mid = nextMsg.id
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.activeTurns.count < 2, self.activeTurns[sid] == nil else { return }
                guard let s = self.sessions.first(where: { $0.id == sid }),
                      let m = s.messages.first(where: { $0.id == mid }),
                      m.canResume == true, m.autoResumePending == true else { return }
                self.resumeInterruptedTurn(in: sid, messageID: mid, switchActiveSession: false)
            }
        }
    }

    // MARK: - Ephemeral `/btw` Temporary Branch Chat (In-Memory Only)

    private static let tempBranchReadOnlyTools: Set<String> = [
        "web_search",
    ]

    /// Opens an in-memory `/btw` branch inheriting a read-only snapshot of the current conversation.
    /// Never modifies `sessions`, `activeSessionID`, or persisted disk state.
    func openTemporaryBranch() {
        tempBranchTask?.cancel()
        tempBranchTask = nil
        let parent = activeSession
        let contextSnapshot: [ChatMessage] = (parent?.messages ?? [])
            .filter { $0.errorText == nil && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(12)
            .map { $0 }
        let title = parent?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        temporaryBranch = TemporaryBranchSession(
            parentSessionID: parent?.id,
            parentTitle: title.isEmpty ? "當前會話" : title,
            inheritedContext: contextSnapshot,
            inheritedLedgerAnchor: parent?.memoryLedger?.renderAnchorPrompt()
        )
    }

    func clearTemporaryBranchMessages() {
        stopTemporaryBranchStreaming()
        temporaryBranch?.messages = []
        temporaryBranch?.statusNote = nil
    }

    func stopTemporaryBranchStreaming() {
        tempBranchTask?.cancel()
        tempBranchTask = nil
        if var branch = temporaryBranch {
            branch.isStreaming = false
            branch.statusNote = nil
            if let lastIdx = branch.messages.indices.last,
               branch.messages[lastIdx].role == .assistant,
               branch.messages[lastIdx].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               branch.messages[lastIdx].errorText == nil {
                branch.messages[lastIdx].errorText = "已停止生成，點擊可重試。"
            }
            temporaryBranch = branch
        }
    }

    func closeTemporaryBranch() {
        tempBranchTask?.cancel()
        tempBranchTask = nil
        temporaryBranch = nil
    }

    func retryTemporaryBranchLastTurn() {
        guard var branch = temporaryBranch, !branch.isStreaming else { return }
        guard let lastUserIdx = branch.messages.lastIndex(where: { $0.role == .user }) else { return }
        let prompt = branch.messages[lastUserIdx].content
        branch.messages.removeSubrange(lastUserIdx...)
        temporaryBranch = branch
        sendTemporaryBranchMessage(prompt)
    }

    func sendTemporaryBranchMessage(_ rawPrompt: String) {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, var branch = temporaryBranch, !branch.isStreaming else { return }

        let model = selectedModel
        let reasoning = effort
        let userMsg = ChatMessage(role: .user, content: prompt)
        let assistantMsg = ChatMessage(role: .assistant, content: "", modelUsed: model)
        branch.messages.append(userMsg)
        branch.messages.append(assistantMsg)
        branch.isStreaming = true
        branch.statusNote = "正在思考…"
        temporaryBranch = branch

        let branchID = branch.id
        let assistantID = assistantMsg.id
        let contextSnapshot = branch.inheritedContext
        let ledgerAnchor = branch.inheritedLedgerAnchor
        let branchHistory = branch.messages.dropLast()
        let parentSessionID = branch.parentSessionID ?? activeSessionID ?? UUID()

        tempBranchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.temporaryBranch?.id == branchID {
                    self.temporaryBranch?.isStreaming = false
                    self.temporaryBranch?.statusNote = nil
                }
                self.tempBranchTask = nil
            }

            let systemPrompt = """
            You are Workspace Pilot answering a temporary `/btw` side-branch question.
            - The prior conversation below is provided strictly as READ-ONLY background context.
            - This temporary branch is NOT saved to history and must NOT mutate the main session, workspace files, schedules, or long-term memory.
            - Answer concisely and directly in the user's language (Hong Kong Traditional Chinese when appropriate).
            """

            var apiMessages: [[String: Any]] = [["role": "system", "content": systemPrompt]]
            if let ledgerAnchor, !ledgerAnchor.isEmpty {
                apiMessages.append(["role": "system", "content": ledgerAnchor])
            }
            if !contextSnapshot.isEmpty {
                apiMessages.append(["role": "system", "content": "The following messages are read-only context from the user's main conversation:"])
                for m in contextSnapshot {
                    let role = (m.role == .assistant) ? "assistant" : "user"
                    apiMessages.append(["role": role, "content": String(m.content.prefix(2400))])
                }
                apiMessages.append(["role": "system", "content": "End of main conversation context. Now answer the user's temporary side-branch question below:"])
            }
            for m in branchHistory where m.errorText == nil {
                var text = m.content
                apiMessages.append(["role": m.role.rawValue, "content": text])
            }

            let endpoint = RelayModelCatalog.endpoint(for: model)
            let tools = OpenAIRelayClient.nativeToolsSchema.filter { entry in
                guard let name = (entry["function"] as? [String: Any])?["name"] as? String else { return false }
                guard Self.tempBranchReadOnlyTools.contains(name) else { return false }
                if !endpoint.isDeepSeek && name == "web_search" { return false }
                return true
            }
            let effectiveEffort = OpenAIRelayClient.effectiveReasoningEffort(
                userEffort: reasoning,
                model: model,
                track: .chat,
                isDeepSeek: endpoint.isDeepSeek
            )

            let start = CFAbsoluteTimeGetCurrent()
            var firstTtft: Int?
            let maxRounds = 6

            for round in 0..<maxRounds {
                guard !Task.isCancelled, self.temporaryBranch?.id == branchID else { return }
                let contentBeforeRound = self.temporaryBranch?.messages.first(where: { $0.id == assistantID })?.content ?? ""
                self.temporaryBranch?.statusNote = round == 0 ? "正在思考與回答…" : "正在綜合檢索結果…"
                do {
                    var payload: [String: Any] = [
                        "model": model,
                        "messages": Self.compactHistoricalToolMessages(apiMessages),
                        "stream": true,
                    ]
                    if !tools.isEmpty {
                        payload["tools"] = tools
                        payload["tool_choice"] = "auto"
                    }
                    if !endpoint.isDeepSeek {
                        payload["web_search_options"] = ["search_context_size": "low"]
                    }
                    OpenAIRelayClient.applyReasoningOptions(
                        to: &payload,
                        effort: effectiveEffort,
                        isDeepSeek: endpoint.isDeepSeek
                    )
                    let body = try JSONSerialization.data(withJSONObject: payload)
                    var pendingDelta = ""
                    var lastFlushTime = CFAbsoluteTimeGetCurrent()
                    let flushPending: @MainActor () -> Void = { [weak self] in
                        guard let self, self.temporaryBranch?.id == branchID, !pendingDelta.isEmpty else { return }
                        let chunk = pendingDelta
                        pendingDelta = ""
                        lastFlushTime = CFAbsoluteTimeGetCurrent()
                        self.temporaryBranch?.statusNote = nil
                        self.mutateTempBranchMessage(branchID: branchID, messageID: assistantID) { m in
                            if !contentBeforeRound.isEmpty && m.content == contentBeforeRound {
                                if !contentBeforeRound.hasSuffix("\n\n") && !chunk.hasPrefix("\n\n") {
                                    m.content += (contentBeforeRound.hasSuffix("\n") || chunk.hasPrefix("\n")) ? "\n" : "\n\n"
                                }
                            }
                            m.content += chunk
                        }
                    }
                    let res = try await OpenAIRelayClient.shared.streamChatCompletion(
                        baseURL: endpoint.baseURL,
                        apiKey: endpoint.apiKey,
                        requestBody: body,
                        onReasoning: { [weak self] in
                            await MainActor.run {
                                guard let self, self.temporaryBranch?.id == branchID else { return }
                                self.temporaryBranch?.statusNote = "正在深度思考…"
                            }
                        }
                    ) { delta in
                        await MainActor.run {
                            guard !delta.isEmpty else { return }
                            pendingDelta += delta
                            if CFAbsoluteTimeGetCurrent() - lastFlushTime >= 0.05 {
                                flushPending()
                            }
                        }
                    }
                    flushPending()
                    guard !Task.isCancelled, self.temporaryBranch?.id == branchID else { return }
                    if firstTtft == nil { firstTtft = res.ttftMs }

                    if res.toolCalls.isEmpty {
                        let elapsed = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
                        self.mutateTempBranchMessage(branchID: branchID, messageID: assistantID) { m in
                            m.ttftMs = firstTtft
                            m.totalMs = elapsed
                        }
                        WorkspacePilotHaptics.shared.success()
                        return
                    }

                    let callsWire: [[String: Any]] = res.toolCalls.map { tc in
                        let safeArgs = tc.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : tc.arguments
                        return [
                            "id": tc.id.isEmpty ? "btw_\(UUID().uuidString.prefix(8))" : tc.id,
                            "type": "function",
                            "function": ["name": tc.name, "arguments": safeArgs],
                        ]
                    }
                    var assistantWire: [String: Any] = [
                        "role": "assistant",
                        "content": res.text,
                        "tool_calls": callsWire,
                    ]
                    if endpoint.isDeepSeek && !res.reasoningContent.isEmpty {
                        assistantWire["reasoning_content"] = res.reasoningContent
                    }
                    apiMessages.append(assistantWire)

                    for (idx, tc) in res.toolCalls.enumerated() {
                        guard !Task.isCancelled, self.temporaryBranch?.id == branchID else { return }
                        let callID = (callsWire[idx]["id"] as? String) ?? "btw_\(idx)"
                        guard Self.tempBranchReadOnlyTools.contains(tc.name) else {
                            apiMessages.append(["role": "tool", "tool_call_id": callID, "content": "臨時分支對話僅支援唯讀檢索工具。"])
                            continue
                        }
                        let out = await self.executeNativeTool(
                            name: tc.name,
                            argumentsJSON: tc.arguments,
                            sessionID: parentSessionID,
                            assistantID: assistantID,
                            track: .chat
                        )
                        apiMessages.append(["role": "tool", "tool_call_id": callID, "content": out.text])
                        if let imgURL = out.imageDataURL {
                            apiMessages.append([
                                "role": "user",
                                "content": [
                                    ["type": "text", "text": "原件頁面截圖："],
                                    ["type": "image_url", "image_url": ["url": imgURL]],
                                ],
                            ])
                        }
                    }
                } catch {
                    guard !Task.isCancelled, self.temporaryBranch?.id == branchID else { return }
                    self.mutateTempBranchMessage(branchID: branchID, messageID: assistantID) { m in
                        m.errorText = error.localizedDescription
                    }
                    return
                }
            }
            let elapsed = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
            self.mutateTempBranchMessage(branchID: branchID, messageID: assistantID) { m in
                m.ttftMs = firstTtft
                m.totalMs = elapsed
                if m.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && m.errorText == nil {
                    m.content = "（臨時分支查詢步驟已達上限，請縮小問題範圍再試。）"
                }
            }
        }
    }

    private func mutateTempBranchMessage(branchID: UUID, messageID: UUID, _ update: (inout ChatMessage) -> Void) {
        guard var branch = temporaryBranch, branch.id == branchID,
              let idx = branch.messages.firstIndex(where: { $0.id == messageID }) else { return }
        update(&branch.messages[idx])
        temporaryBranch = branch
    }
}

private final class WorkspacePilotNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        if let rawID = userInfo[LocalScheduleStore.userInfoTaskIDKey] as? String,
           let taskID = UUID(uuidString: rawID) {
            await MainActor.run {
                AppController.shared.runScheduledTask(id: taskID)
            }
        }
    }
}
