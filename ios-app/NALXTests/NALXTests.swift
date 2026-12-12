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
        XCTAssertNotNil(info?["NSUserTrackingUsageDescription"], "ATT usage description required for Yandex Easy Monetization")
        XCTAssertNotNil(info?["GADApplicationIdentifier"], "GADApplicationIdentifier required by YandexMobileAdsMediation")
        let skItems = info?["SKAdNetworkItems"] as? [[String: String]] ?? []
        let skIds = Set(skItems.compactMap { $0["SKAdNetworkIdentifier"] })
        XCTAssertGreaterThanOrEqual(skIds.count, 200, "Must include full Yandex 8.8.0 SKAdNetworkItems list")
        XCTAssertTrue(skIds.contains("zq492l623r.skadnetwork"), "Yandex SKAdNetworkIdentifier missing")
        XCTAssertTrue(skIds.contains("cstr6suwn9.skadnetwork"), "Google AdMob SKAdNetworkIdentifier missing")
    }

    func testYandexIosAdConfigRejectsAndroidUnitsAndSampleAdMobIdInRelease() {
        let pendingRelease = YandexIosAdConfig(
            appId: "20638090",
            admobAppId: YandexIosAdConfig.googleSampleAdMobAppId,
            bannerUnitId: "R-M-20597338-1",
            nativeUnitId: "R-M-20597338-2",
            interstitialUnitId: "R-M-20597338-3",
            appOpenUnitId: "R-M-20597338-5",
            rewardedUnitId: "R-M-20597338-6",
            isDebugBuild: false
        )
        XCTAssertFalse(pendingRelease.isProductionMonetizationReady)
        XCTAssertFalse(pendingRelease.isAdsBridgeActive)
        XCTAssertNil(pendingRelease.resolveUnitId(for: .banner, remoteOverride: "R-M-20597338-1"))
    }

    func testYandexIosAdConfigAcceptsValidIos20638090ProductionConfig() {
        let readyRelease = YandexIosAdConfig(
            appId: "20638090",
            admobAppId: "ca-app-pub-7412758971890594~1234567890",
            bannerUnitId: "R-M-20638090-1",
            nativeUnitId: "R-M-20638090-2",
            interstitialUnitId: "R-M-20638090-3",
            appOpenUnitId: "R-M-20638090-4",
            rewardedUnitId: "R-M-20638090-5",
            isDebugBuild: false
        )
        XCTAssertTrue(readyRelease.isProductionMonetizationReady)
        XCTAssertTrue(readyRelease.isAdsBridgeActive)
        // Must ignore Android remote overrides and return authoritative iOS 20638090 unit ID
        XCTAssertEqual(
            readyRelease.resolveUnitId(for: .banner, remoteOverride: "R-M-20597338-1"),
            "R-M-20638090-1"
        )
        XCTAssertEqual(
            readyRelease.resolveUnitId(for: .rewarded, remoteOverride: "R-M-20638090-9"),
            "R-M-20638090-9"
        )
    }

    func testYandexIosAdConfigLoadsOfficialOlga20638090IdsFromBundle() {
        let releaseCfg = YandexIosAdConfig.loadFromBundle(.main, isDebugBuild: false)
        XCTAssertTrue(releaseCfg.isProductionMonetizationReady, "Info.plist must contain all 6 official Yandex iOS 20638090 IDs")
        XCTAssertTrue(releaseCfg.isAdsBridgeActive)
        XCTAssertEqual(releaseCfg.appId, "20638090")
        XCTAssertEqual(releaseCfg.admobAppId, "ca-app-pub-7412758971890594~6689859280")
        XCTAssertEqual(releaseCfg.interstitialUnitId, "R-M-20638090-1")
        XCTAssertEqual(releaseCfg.rewardedUnitId, "R-M-20638090-2")
        XCTAssertEqual(releaseCfg.bannerUnitId, "R-M-20638090-3")
        XCTAssertEqual(releaseCfg.nativeUnitId, "R-M-20638090-4")
        XCTAssertEqual(releaseCfg.appOpenUnitId, "R-M-20638090-5")
        // Verify Android 20597338 remote overrides are still rejected in favor of iOS 20638090 IDs
        XCTAssertEqual(releaseCfg.resolveUnitId(for: .banner, remoteOverride: "R-M-20597338-1"), "R-M-20638090-3")
        XCTAssertEqual(releaseCfg.resolveUnitId(for: .appOpen, remoteOverride: "R-M-20597338-5"), "R-M-20638090-5")
    }

    func testYandexIosAdConfigUsesDemoUnitsInDebugBuilds() {
        let debugCfg = YandexIosAdConfig(
            appId: "20638090",
            admobAppId: YandexIosAdConfig.googleSampleAdMobAppId,
            bannerUnitId: "",
            nativeUnitId: "",
            interstitialUnitId: "",
            appOpenUnitId: "",
            rewardedUnitId: "",
            isDebugBuild: true
        )
        XCTAssertTrue(debugCfg.isAdsBridgeActive)
        XCTAssertEqual(debugCfg.resolveUnitId(for: .banner), "demo-banner-yandex")
        XCTAssertEqual(debugCfg.resolveUnitId(for: .appOpen), "demo-appopenad-yandex")
    }

    func testPrivacyManifestHasNoItms91064TrackingContradiction() throws {
        let url = try XCTUnwrap(
            Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"),
            "PrivacyInfo.xcprivacy must be bundled in NALX.app"
        )
        let data = try Data(contentsOf: url)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            "PrivacyInfo.xcprivacy must parse as a plist dictionary"
        )

        let tracking = try XCTUnwrap(plist["NSPrivacyTracking"] as? Bool, "NSPrivacyTracking must be a Bool")
        let domains = plist["NSPrivacyTrackingDomains"] as? [String] ?? []
        let collectedTypes = plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]] ?? []
        let accessedApis = plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []

        if tracking {
            XCTAssertFalse(
                domains.isEmpty,
                "ITMS-91064: NSPrivacyTracking=true requires non-empty NSPrivacyTrackingDomains"
            )
        } else {
            XCTAssertTrue(
                domains.isEmpty,
                "ITMS-91064: NSPrivacyTracking=false requires empty NSPrivacyTrackingDomains"
            )
            for item in collectedTypes {
                let itemTracking = item["NSPrivacyCollectedDataTypeTracking"] as? Bool ?? false
                XCTAssertFalse(
                    itemTracking,
                    "Host app PrivacyInfo.xcprivacy with NSPrivacyTracking=false must not set NSPrivacyCollectedDataTypeTracking=true"
                )
            }
        }

        XCTAssertFalse(collectedTypes.isEmpty, "First-party NSPrivacyCollectedDataTypes must be declared")
        XCTAssertGreaterThanOrEqual(accessedApis.count, 4, "Required-reason API categories must remain declared")
    }
}
