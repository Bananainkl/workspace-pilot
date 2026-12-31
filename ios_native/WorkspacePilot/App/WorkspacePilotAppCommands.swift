import SwiftUI

/// iPadOS 27 menu bar & external hardware keyboard shortcuts.
struct WorkspacePilotAppCommands: Commands {
    let controller: AppController

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建對話") {
                controller.createNewSession()
            }
            .keyboardShortcut("n", modifiers: .command)
        }

        CommandMenu("導航與對話") {
            Button("切換側邊欄") {
                controller.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])

            Button("查看 AI 內置瀏覽器") {
                controller.browser.isAgentTakeoverPresented = true
            }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(!controller.browser.isAgentBrowsing && controller.browser.currentURL == nil)

            Button("開啟項目工作區") {
                controller.workspacePresented = true
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])

            Button("加入檔案") { controller.showFiles = true }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(controller.importing || controller.workspacePresented)

            Button("偏好設定") {
                controller.isSettingsPresented = true
            }
            .keyboardShortcut(",", modifiers: .command)

            Divider()

            Button("停止生成") {
                controller.stopStreaming(sessionID: controller.activeSessionID)
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!controller.isActiveSessionStreaming)
        }
    }
}
