import SwiftUI

@main
struct WorkspacePilotApp: App {
    @State private var controller = AppController.shared

    init() {
        // Register BGTaskScheduler handlers synchronously before launch completes.
        AppController.shared.registerLaunchHandlers()
    }

    var body: some Scene {
        WindowGroup {
            RootShellView(controller: controller)
                .preferredColorScheme(controller.appearanceMode.colorScheme)
                // Global root URL interception: 100% of HTTP/HTTPS links open inside
                // Workspace Pilot's built-in WKWebView browser instead of escaping to Safari.
                .environment(\.openURL, OpenURLAction { url in
                    if InAppBrowserEngine.shouldOpenInApp(url) {
                        controller.browser.openUserPreview(url: url)
                        return .handled
                    }
                    return .systemAction
                })
                .onOpenURL { url in
                    guard (url.scheme == "workspacepilot" || url.scheme == "dshgo"), url.host == "live",
                          let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                            .queryItems?.first(where: { $0.name == "sessionId" })?.value,
                          let id = UUID(uuidString: value) else { return }
                    Task {
                        await controller.bootstrap()
                        if controller.sessions.contains(where: { $0.id == id }) {
                            controller.selectSession(id)
                        }
                    }
                }
                .task {
                    await controller.bootstrap()
                }
        }
        .commands {
            WorkspacePilotAppCommands(controller: controller)
        }
    }
}
