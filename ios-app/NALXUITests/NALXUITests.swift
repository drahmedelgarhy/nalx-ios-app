import XCTest

final class NALXUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testAppLaunchesAndRendersWebViewCleanly() throws {
        let app = XCUIApplication()
        if let testUrl = ProcessInfo.processInfo.environment["NALX_SIMULATOR_TEST_URL"], !testUrl.isEmpty {
            app.launchArguments += ["-NALXAppURL", testUrl]
        }
        app.launch()

        // Wait for WKWebView to appear and render live/staging marketplace content
        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 20), "WKWebView failed to mount within 20s")

        // Give the page time to hydrate and settle Safe Area CSS sync
        sleep(5)

        // Capture full-screen simulator screenshot as XCTest attachment for visual QA across iPhone sizes
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "NALX_Home_\(UIDevice.current.name)"
        attachment.lifetime = .keepAlways
        add(attachment)

        // Verify app remains foregrounded & responsive (zero crash)
        XCTAssertEqual(app.state, .runningForeground)
    }
}
