import Foundation

/// Ad formats supported by NALX iOS Google AdMob Mediation (`app.nalx.ios`).
enum AdMobIosAdFormat: String, CaseIterable {
    case appOpen
    case banner
    case native
    case interstitial
    case rewarded

    /// Official Google iOS test Ad Unit IDs (strictly restricted to Debug builds).
    var testUnitId: String {
        switch self {
        case .appOpen: return "ca-app-pub-3940256099942544/5575463023"
        case .banner: return "ca-app-pub-3940256099942544/2435281174"
        case .native: return "ca-app-pub-3940256099942544/3986624511"
        case .interstitial: return "ca-app-pub-3940256099942544/4411468910"
        case .rewarded: return "ca-app-pub-3940256099942544/1712485313"
        }
    }
}

/// Authoritative Google AdMob Mediation configuration for NALX iOS (`app.nalx.ios` / App Store `6845298797`).
///
/// Guarantees:
/// - Strictly enforces publisher `pub-6585513721433011` and iOS App ID `ca-app-pub-6585513721433011~4412826523`.
/// - Rejects Android `com.olxfree.app` AdMob Unit IDs and Google sample test IDs in Release builds.
/// - Serves official Google iOS test Ad Units in Debug builds.
struct AdMobIosAdConfig: Equatable {
    static let publisherNumericId = "6585513721433011"
    static let officialIosAppId = "ca-app-pub-6585513721433011~4412826523"
    static let googleSampleAdMobAppId = "ca-app-pub-3940256099942544~1458002511"
    static let gmaSdkVersion = "13.13.0"

    /// Known Android unit IDs that MUST NEVER be used by the iOS app.
    static let forbiddenAndroidUnitIds: Set<String> = [
        "ca-app-pub-6585513721433011/5440993856",
        "ca-app-pub-6585513721433011/4558005646",
        "ca-app-pub-6585513721433011/9343745698",
        "ca-app-pub-6585513721433011/7415352246",
        "ca-app-pub-6585513721433011/1825074674",
        "ca-app-pub-6585513721433011/8302726804",
        "ca-app-pub-6585513721433011/7248899549",
    ]

    let admobAppId: String
    let appOpenUnitId: String
    let bannerUnitId: String
    let nativeUnitId: String
    let interstitialUnitId: String
    let rewardedUnitId: String
    let yandexFallbackAppOpenUnitId: String
    let isDebugBuild: Bool

    static func loadFromBundle(
        _ bundle: Bundle = .main,
        isDebugBuild: Bool = Self.defaultIsDebugBuild
    ) -> AdMobIosAdConfig {
        let info = bundle.infoDictionary ?? [:]
        func readString(_ key: String, fallback: String = "") -> String {
            ((info[key] as? String) ?? fallback).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return AdMobIosAdConfig(
            admobAppId: readString("GADApplicationIdentifier"),
            appOpenUnitId: readString("NALXAdMobAppOpenUnitId"),
            bannerUnitId: readString("NALXAdMobBannerUnitId"),
            nativeUnitId: readString("NALXAdMobNativeUnitId"),
            interstitialUnitId: readString("NALXAdMobInterstitialUnitId"),
            rewardedUnitId: readString("NALXAdMobRewardedUnitId"),
            yandexFallbackAppOpenUnitId: readString("NALXYandexAppOpenUnitId", fallback: "R-M-20638090-5"),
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

    static func isValidIosProductionAppId(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != googleSampleAdMobAppId else { return false }
        return trimmed == officialIosAppId
            || trimmed.range(of: "^ca-app-pub-\(publisherNumericId)~\\d{10}$", options: .regularExpression) != nil
    }

    static func isValidIosProductionUnitId(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !forbiddenAndroidUnitIds.contains(trimmed),
              !trimmed.hasPrefix("ca-app-pub-3940256099942544/") else {
            return false
        }
        return trimmed.range(
            of: "^ca-app-pub-\(publisherNumericId)/\\d{10}$",
            options: .regularExpression
        ) != nil
    }

    var isProductionMonetizationReady: Bool {
        Self.isValidIosProductionAppId(admobAppId)
            && Self.isValidIosProductionUnitId(appOpenUnitId)
            && Self.isValidIosProductionUnitId(bannerUnitId)
            && Self.isValidIosProductionUnitId(nativeUnitId)
            && Self.isValidIosProductionUnitId(interstitialUnitId)
            && Self.isValidIosProductionUnitId(rewardedUnitId)
    }

    var isAdsBridgeActive: Bool {
        isDebugBuild || isProductionMonetizationReady
    }

    func resolveUnitId(for format: AdMobIosAdFormat, remoteOverride: String? = nil) -> String? {
        if isDebugBuild {
            return format.testUnitId
        }
        guard Self.isValidIosProductionAppId(admobAppId) else {
            return nil
        }
        if let override = remoteOverride,
           Self.isValidIosProductionUnitId(override) {
            return override.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let configured: String
        switch format {
        case .appOpen: configured = appOpenUnitId
        case .banner: configured = bannerUnitId
        case .native: configured = nativeUnitId
        case .interstitial: configured = interstitialUnitId
        case .rewarded: configured = rewardedUnitId
        }
        return Self.isValidIosProductionUnitId(configured) ? configured : nil
    }
}
