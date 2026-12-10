import XCTest
@testable import NALX

final class NALXTests: XCTestCase {
    func testPkceS256MatchesRfc7636Vector() {
        // RFC 7636 Appendix B test vector
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let expected = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        XCTAssertEqual(NativeAuthManager.pkceS256Challenge(verifier: verifier), expected)
    }

    func testAppleSha256HexNonceLengthAndDeterminism() {
        let raw = "nalx-test-nonce-2026"
        let h1 = NativeAuthManager.sha256Hex(raw)
        let h2 = NativeAuthManager.sha256Hex(raw)
        XCTAssertEqual(h1.count, 64)
        XCTAssertEqual(h1, h2)
    }

    func testSafeAreaSyncScriptSetsAllCssVarsAndIosClasses() {
        let js = NalxWebViewController.buildSafeAreaSyncJS(
            insets: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        )
        XCTAssertTrue(js.contains("--safe-area-inset-top', '59px'"))
        XCTAssertTrue(js.contains("--safe-area-inset-bottom', '34px'"))
        XCTAssertTrue(js.contains("nalx-ios-app"))
    }

    func testFirebaseConfigLoaderProducesValidJson() {
        let cfg = NalxFirebasePlistConfig.loadFromBundle()
        XCTAssertFalse(cfg.apiKey.isEmpty)
        XCTAssertEqual(cfg.projectId, "olxfree-beb5e")
        XCTAssertTrue(cfg.toJSONString().contains("olxfree-beb5e"))
    }

    func testInfoPlistPreservesSceneManifestAndPermissions() {
        let info = Bundle.main.infoDictionary
        XCTAssertNotNil(info?["UIApplicationSceneManifest"], "UIApplicationSceneManifest must not be wiped by XcodeGen")
        XCTAssertNotNil(info?["NSCameraUsageDescription"], "NSCameraUsageDescription missing from Info.plist")
        XCTAssertEqual(info?["NALXAppURL"] as? String, "https://nalx.app")
        XCTAssertEqual(info?["ITSAppUsesNonExemptEncryption"] as? Bool, false)
        XCTAssertEqual(info?["UIDeviceFamily"] as? [Int], [1], "Must target iPhone-only (UIDeviceFamily = [1])")
    }
}
