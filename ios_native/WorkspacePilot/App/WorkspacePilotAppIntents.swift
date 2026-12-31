import AppIntents
import Foundation

struct AskWorkspacePilotIntent: AppIntent {
    static let title: LocalizedStringResource = "向 Workspace Pilot 提問"
    static let description = IntentDescription("開啟 Workspace Pilot 並直接傳送問題，或請 AI 瀏覽網頁。")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "問題")
    var prompt: String

    @MainActor
    func perform() async throws -> some IntentResult {
        await AppController.shared.bootstrap()
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }
        AppController.shared.createNewSession(focusComposer: false)
        AppController.shared.send(prompt: trimmed)
        return .result()
    }
}

struct OpenWorkspacePilotWorkspace: AppIntent {
    static let title: LocalizedStringResource = "開啟工作區"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        AppController.shared.workspacePresented = true
        return .result()
    }
}

struct WorkspacePilotShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenWorkspacePilotWorkspace(), phrases: ["開啟 \(.applicationName) 工作區"],
                    shortTitle: "開啟工作區", systemImageName: "folder")
        AppShortcut(
            intent: AskWorkspacePilotIntent(),
            phrases: ["用 \(.applicationName) 提問", "開啟 \(.applicationName)"],
            shortTitle: "向 Workspace Pilot 提問",
            systemImageName: "sparkles"
        )
    }
}
