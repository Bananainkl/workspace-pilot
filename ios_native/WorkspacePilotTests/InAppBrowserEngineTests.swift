import XCTest
@testable import WorkspacePilot

final class InAppBrowserEngineTests: XCTestCase {
    func testHttpAndHttpsAlwaysStayInApp() {
        XCTAssertTrue(InAppBrowserEngine.shouldOpenInApp(URL(string: "https://example.com")!))
        XCTAssertTrue(InAppBrowserEngine.shouldOpenInApp(URL(string: "http://example.com/path")!))
        XCTAssertFalse(InAppBrowserEngine.shouldOpenInApp(URL(string: "tel:+85212345678")!))
        XCTAssertFalse(InAppBrowserEngine.shouldOpenInApp(URL(string: "mailto:hello@example.com")!))
        XCTAssertFalse(InAppBrowserEngine.shouldOpenInApp(URL(string: "workspacepilot://open/chat")!))
    }

    func testAgentSSRFGuardBlocksLocalAndPrivateHosts() {
        XCTAssertNotNil(InAppBrowserEngine.isAllowedPublicAgentURL("https://example.com/zh-hk/"))
        XCTAssertNotNil(InAppBrowserEngine.isAllowedPublicAgentURL("http://example.com"))
        XCTAssertNil(InAppBrowserEngine.isAllowedPublicAgentURL("http://127.0.0.1:8080/"))
        XCTAssertNil(InAppBrowserEngine.isAllowedPublicAgentURL("http://localhost:3000/"))
        XCTAssertNil(InAppBrowserEngine.isAllowedPublicAgentURL("http://192.168.1.1/"))
        XCTAssertNil(InAppBrowserEngine.isAllowedPublicAgentURL("http://10.0.0.5/"))
        XCTAssertNil(InAppBrowserEngine.isAllowedPublicAgentURL("http://172.16.0.1/"))
        XCTAssertNil(InAppBrowserEngine.isAllowedPublicAgentURL("file:///etc/passwd"))
    }

    @MainActor
    func testBlockingUserHandoffResumesImmediatelyOnComplete() async {
        let engine = InAppBrowserEngine.shared
        let task = Task {
            await engine.agentRequestUser(reason: "请登录测试网站")
        }
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(engine.isAgentTakeoverPresented)
        XCTAssertEqual(engine.takeoverReason, "请登录测试网站")
        engine.completeUserHandoff()
        let result = await task.value
        XCTAssertFalse(engine.isAgentTakeoverPresented)
        XCTAssertTrue(result.contains("用戶已完成協助操作"))
    }
}
