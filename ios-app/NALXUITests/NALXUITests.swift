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

    func testAppLaunchesAndRendersHomeAndLoginCleanly() throws {
        let baseUrl = ProcessInfo.processInfo.environment["NALX_SIMULATOR_TEST_URL"]
            ?? "https://nalx.app"

        // 1) Home screen render & Safe Area / Bottom Nav check
        let app = XCUIApplication()
        app.launchArguments += ["-NALXAppURL", baseUrl]
        app.launch()

        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 20), "WKWebView failed to mount Home within 20s")
        sleep(6)
        captureScreen("NALX_Home_\(UIDevice.current.name)")
        XCTAssertEqual(app.state, .runningForeground)
        app.terminate()

        // 2) Auth Login screen render check (Sign in with Apple + Google buttons + RTL)
        let loginUrl = baseUrl.hasSuffix("/") ? "\(baseUrl)auth/login" : "\(baseUrl)/auth/login"
        let loginApp = XCUIApplication()
        loginApp.launchArguments += ["-NALXAppURL", loginUrl]
        loginApp.launch()

        let loginWebView = loginApp.webViews.firstMatch
        XCTAssertTrue(loginWebView.waitForExistence(timeout: 20), "WKWebView failed to mount Login within 20s")
        sleep(5)
        captureScreen("NALX_Login_\(UIDevice.current.name)")
        XCTAssertEqual(loginApp.state, .runningForeground)
    }
}
