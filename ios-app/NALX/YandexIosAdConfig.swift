import Foundation

/// Format identifiers supported by NALX iOS Yandex Easy Monetization (App ID 20638090).
enum YandexIosAdFormat: String, CaseIterable {
    case banner
    case native
    case interstitial
    case appOpen
    case rewarded

    var demoUnitId: String {
        switch self {
        case .banner: return "demo-banner-yandex"
        case .native: return "demo-native-content-yandex"
        case .interstitial: return "demo-interstitial-yandex"
        case .appOpen: return "demo-appopenad-yandex"
        case .rewarded: return "demo-rewarded-yandex"
        }
    }
}

/// Authoritative iOS Easy Monetization configuration loaded from Info.plist.
///
/// Guarantees:
/// - Strictly scoped to Apple App Store bundle `app.nalx.ios` (Yandex App ID `20638090`).
/// - Rejects Android `R-M-20597338-*` unit IDs so iOS never sends cross-platform ad requests.
/// - Never serves Yandex demo IDs or Google's sample AdMob App ID in Release builds.
struct YandexIosAdConfig: Equatable {
    static let officialIosAppId = "20638090"
    static let yandexSdkVersion = "8.8.0"
    static let googleSampleAdMobAppId = "ca-app-pub-3940256099942544~1458002511"

    let appId: String
    let admobAppId: String
    let bannerUnitId: String
    let nativeUnitId: String
    let interstitialUnitId: String
    let appOpenUnitId: String
    let rewardedUnitId: String
    let isDebugBuild: Bool

    static func loadFromBundle(
        _ bundle: Bundle = .main,
        isDebugBuild: Bool = Self.defaultIsDebugBuild
    ) -> YandexIosAdConfig {
        let info = bundle.infoDictionary ?? [:]
        func readString(_ key: String, fallback: String = "") -> String {
            ((info[key] as? String) ?? fallback).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let appId = readString("NALXYandexAppId", fallback: Self.officialIosAppId)
        return YandexIosAdConfig(
            appId: appId.isEmpty ? Self.officialIosAppId : appId,
            admobAppId: readString("GADApplicationIdentifier"),
            bannerUnitId: readString("NALXYandexBannerUnitId"),
            nativeUnitId: readString("NALXYandexNativeUnitId"),
            interstitialUnitId: readString("NALXYandexInterstitialUnitId"),
            appOpenUnitId: readString("NALXYandexAppOpenUnitId"),
            rewardedUnitId: readString("NALXYandexRewardedUnitId"),
            isDebugBuild: isDebugBuild
        )
    }

    private static var defaultIsDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// Validates that a Yandex production Ad Unit ID belongs exclusively to iOS App `20638090`
    /// (`R-M-20638090-1` .. `R-M-20638090-99999`), rejecting Android `20597338` and demo IDs.
    static func isValidIosProductionUnitId(_ raw: String, appId: String = officialIosAppId) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("demo-") else { return false }
        let pattern = "^R-M-\(NSRegularExpression.escapedPattern(for: appId))-\\d{1,5}$"
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    /// Validates that `GADApplicationIdentifier` is a real production Google AdMob App ID
    /// and NOT Google's sample test App ID.
    static func isValidProductionAdMobAppId(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != googleSampleAdMobAppId else { return false }
        return trimmed.range(
            of: "^ca-app-pub-\\d{16}~\\d{10}$",
            options: .regularExpression
        ) != nil
    }

    /// True only when all 5 Easy Monetization iOS Ad Unit IDs (`20638090`) and the production
    /// iOS AdMob App ID from Yandex onboarding are present and valid.
    var isProductionMonetizationReady: Bool {
        Self.isValidProductionAdMobAppId(admobAppId)
            && Self.isValidIosProductionUnitId(bannerUnitId, appId: appId)
            && Self.isValidIosProductionUnitId(nativeUnitId, appId: appId)
            && Self.isValidIosProductionUnitId(interstitialUnitId, appId: appId)
            && Self.isValidIosProductionUnitId(appOpenUnitId, appId: appId)
            && Self.isValidIosProductionUnitId(rewardedUnitId, appId: appId)
    }

    /// Controls whether the native iOS ad bridge (`window.OLXFreeAdMobBridge`) should be exposed.
    /// In Debug/Simulator builds it activates with official Yandex demo units for QA;
    /// in Release builds it stays safely dormant until all production IDs are populated.
    var isAdsBridgeActive: Bool {
        isDebugBuild || isProductionMonetizationReady
    }

    /// Resolves the authoritative iOS Ad Unit ID for a given format.
    /// Accepts an optional remote override ONLY if it is a verified iOS `20638090` unit ID;
    /// automatically ignores Android `20597338` unit IDs passed by the shared web layer.
    func resolveUnitId(for format: YandexIosAdFormat, remoteOverride: String? = nil) -> String? {
        if isDebugBuild {
            return format.demoUnitId
        }
        guard Self.isValidProductionAdMobAppId(admobAppId) else {
            return nil
        }
        if let override = remoteOverride,
           Self.isValidIosProductionUnitId(override, appId: appId) {
            return override.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let configured: String
        switch format {
        case .banner: configured = bannerUnitId
        case .native: configured = nativeUnitId
        case .interstitial: configured = interstitialUnitId
        case .appOpen: configured = appOpenUnitId
        case .rewarded: configured = rewardedUnitId
        }
        return Self.isValidIosProductionUnitId(configured, appId: appId) ? configured : nil
    }
}
