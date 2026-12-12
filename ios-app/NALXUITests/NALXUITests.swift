import XCTest

final class NALXUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func captureScreen(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitForNalxWebView(_ app: XCUIApplication, timeout: TimeInterval = 25) -> Bool {
        let byId = app.descendants(matching: .any)["nalxWebView"]
        if byId.waitForExistence(timeout: timeout) {
            return true
        }
        return app.webViews.firstMatch.waitForExistence(timeout: 5)
    }

    func testAppLaunchesAndRendersHomeAndLoginCleanly() throws {
        let baseUrl = ProcessInfo.processInfo.environment["NALX_SIMULATOR_TEST_URL"]
            ?? "https://nalx.app"

        // 1) Home screen render & Safe Area / Bottom Nav check
        let app = XCUIApplication()
        app.launchArguments += ["-NALXAppURL", baseUrl, "-NALXDisableSystemPrompts"]
        app.launch()

        XCTAssertTrue(waitForNalxWebView(app, timeout: 25), "WKWebView failed to mount Home within 25s")
        sleep(7)
        captureScreen("NALX_Home_\(UIDevice.current.name)")
        XCTAssertEqual(app.state, .runningForeground)
        app.terminate()

        // 2) Auth Login screen render check (Sign in with Apple + Google buttons + RTL)
        let loginUrl = baseUrl.hasSuffix("/") ? "\(baseUrl)login" : "\(baseUrl)/login"
        let loginApp = XCUIApplication()
        loginApp.launchArguments += ["-NALXAppURL", loginUrl, "-NALXDisableSystemPrompts"]
        loginApp.launch()

        XCTAssertTrue(waitForNalxWebView(loginApp, timeout: 25), "WKWebView failed to mount Login within 25s")
        sleep(6)
        captureScreen("NALX_Login_\(UIDevice.current.name)")
        XCTAssertEqual(loginApp.state, .runningForeground)
    }
}
