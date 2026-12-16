import Foundation
import GoogleMobileAds
import UIKit
@preconcurrency import YandexMobileAds

/// Shared parameter extraction & version metadata for NALX Yandex-in-AdMob iOS Custom Events.
enum NALXYandexCustomEventHelper {
    static let errorDomain = "app.nalx.ios.yandex_admob_custom_event"

    static func extractBlockId(from settings: [String: Any]) -> String? {
        guard let raw = (settings["parameter"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("{"),
           let data = raw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["blockID", "block_id", "adUnitId", "ad_unit_id"] {
                if let val = (json[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty {
                    return val
                }
            }
            return nil
        }
        return raw
    }

    static func makeError(_ code: Int, _ message: String) -> NSError {
        NSError(domain: errorDomain, code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func versionNumber() -> VersionNumber {
        VersionNumber(majorVersion: 8, minorVersion: 8, patchVersion: 0)
    }

    static func setUpYandex(completionHandler: @escaping GADMediationAdapterSetUpCompletionBlock) {
        Task { @MainActor in
            await YandexAds.initializeSDK()
            completionHandler(nil)
        }
    }
}

// MARK: - 1. App Open Custom Event (`NALXYandexAppOpenCustomEvent`)

@objc(NALXYandexAppOpenCustomEvent)
final class NALXYandexAppOpenCustomEvent: NSObject, MediationAdapter {
    private var appOpenAdAdapter: NALXYandexMediatedAppOpenAd?

    static func adSDKVersion() -> VersionNumber { NALXYandexCustomEventHelper.versionNumber() }
    static func adapterVersion() -> VersionNumber { NALXYandexCustomEventHelper.versionNumber() }
    static func networkExtrasClass() -> AdNetworkExtras.Type? { nil }

    static func setUpWith(
        _ configuration: MediationServerConfiguration,
        completionHandler: @escaping GADMediationAdapterSetUpCompletionBlock
    ) {
        NALXYandexCustomEventHelper.setUpYandex(completionHandler: completionHandler)
    }

    required override init() { super.init() }

    func loadAppOpen(
        for adConfiguration: MediationAppOpenAdConfiguration,
        completionHandler: @escaping GADMediationAppOpenLoadCompletionHandler
    ) {
        Task { @MainActor in
            let adapter = NALXYandexMediatedAppOpenAd()
            self.appOpenAdAdapter = adapter
            adapter.load(for: adConfiguration, completionHandler: completionHandler)
        }
    }
}

private final class NALXYandexMediatedAppOpenAd: NSObject, MediationAppOpenAd, YandexMobileAds.AppOpenAdDelegate {
    private let loader = YandexMobileAds.AppOpenAdLoader()
    private var yandexAd: YandexMobileAds.AppOpenAd?
    private weak var eventDelegate: MediationAppOpenAdEventDelegate?
    private var loadCompletion: GADMediationAppOpenLoadCompletionHandler?

    func load(
        for config: MediationAppOpenAdConfiguration,
        completionHandler: @escaping GADMediationAppOpenLoadCompletionHandler
    ) {
        guard let blockId = NALXYandexCustomEventHelper.extractBlockId(from: config.credentials.settings) else {
            _ = completionHandler(nil, NALXYandexCustomEventHelper.makeError(100, "Missing Yandex App Open blockID"))
            return
        }
        self.loadCompletion = completionHandler
        let unitId = config.isTestRequest ? "demo-appopenad-yandex" : blockId
        Task { @MainActor in
            self.loader.loadAd(with: YandexMobileAds.AdRequest(adUnitID: unitId)) { [weak self] result in
                guard let self else { return }
                let completion = self.loadCompletion
                self.loadCompletion = nil
                switch result {
                case .success(let ad):
                    self.yandexAd = ad
                    ad.delegate = self
                    self.eventDelegate = completion?(self, nil)
                case .failure(let err):
                    _ = completion?(nil, err)
                }
            }
        }
    }

    func present(from viewController: UIViewController) {
        guard let ad = yandexAd else {
            eventDelegate?.didFailToPresentWithError(NALXYandexCustomEventHelper.makeError(101, "Yandex App Open ad not loaded"))
            return
        }
        Task { @MainActor in
            ad.show(from: viewController)
        }
    }

    func appOpenAdDidShow(_ appOpenAd: YandexMobileAds.AppOpenAd) {
        eventDelegate?.willPresentFullScreenView()
    }

    func appOpenAd(_ appOpenAd: YandexMobileAds.AppOpenAd, didFailToShow error: Error) {
        eventDelegate?.didFailToPresentWithError(error)
    }

    func appOpenAdDidDismiss(_ appOpenAd: YandexMobileAds.AppOpenAd) {
        eventDelegate?.didDismissFullScreenView()
    }

    func appOpenAdDidClick(_ appOpenAd: YandexMobileAds.AppOpenAd) {
        eventDelegate?.reportClick()
    }

    func appOpenAd(_ appOpenAd: YandexMobileAds.AppOpenAd, didTrackImpression impressionData: ImpressionData?) {
        eventDelegate?.reportImpression()
    }
}

// MARK: - 2. Banner Custom Event (`NALXYandexBannerCustomEvent`)

@objc(NALXYandexBannerCustomEvent)
final class NALXYandexBannerCustomEvent: NSObject, MediationAdapter {
    private var bannerAdapter: NALXYandexMediatedBannerAd?

    static func adSDKVersion() -> VersionNumber { NALXYandexCustomEventHelper.versionNumber() }
    static func adapterVersion() -> VersionNumber { NALXYandexCustomEventHelper.versionNumber() }
    static func networkExtrasClass() -> AdNetworkExtras.Type? { nil }

    static func setUpWith(
        _ configuration: MediationServerConfiguration,
        completionHandler: @escaping GADMediationAdapterSetUpCompletionBlock
    ) {
        NALXYandexCustomEventHelper.setUpYandex(completionHandler: completionHandler)
    }

    required override init() { super.init() }

    func loadBanner(
        for adConfiguration: MediationBannerAdConfiguration,
        completionHandler: @escaping GADMediationBannerLoadCompletionHandler
    ) {
        Task { @MainActor in
            let adapter = NALXYandexMediatedBannerAd()
            self.bannerAdapter = adapter
            adapter.load(for: adConfiguration, completionHandler: completionHandler)
        }
    }
}

private final class NALXYandexMediatedBannerAd: NSObject, MediationBannerAd, YandexMobileAds.BannerAdViewDelegate {
    private var bannerView: YandexMobileAds.BannerAdView?
    private weak var eventDelegate: MediationBannerAdEventDelegate?
    private var loadCompletion: GADMediationBannerLoadCompletionHandler?

    var view: UIView {
        bannerView ?? UIView()
    }

    func load(
        for config: MediationBannerAdConfiguration,
        completionHandler: @escaping GADMediationBannerLoadCompletionHandler
    ) {
        guard let blockId = NALXYandexCustomEventHelper.extractBlockId(from: config.credentials.settings) else {
            _ = completionHandler(nil, NALXYandexCustomEventHelper.makeError(200, "Missing Yandex Banner blockID"))
            return
        }
        self.loadCompletion = completionHandler
        let unitId = config.isTestRequest ? "demo-banner-yandex" : blockId
        let reqWidth = max(280, config.adSize.size.width)
        Task { @MainActor in
            let size = YandexMobileAds.BannerAdSize.sticky(containerWidth: reqWidth)
            let bv = YandexMobileAds.BannerAdView(adSize: size)
            bv.delegate = self
            self.bannerView = bv
            bv.loadAd(with: YandexMobileAds.AdRequest(adUnitID: unitId))
        }
    }

    func bannerAdViewDidLoad(_ bannerAdView: YandexMobileAds.BannerAdView) {
        let completion = loadCompletion
        loadCompletion = nil
        eventDelegate = completion?(self, nil)
    }

    func bannerAdViewDidFailLoading(_ bannerAdView: YandexMobileAds.BannerAdView, error: Error) {
        let completion = loadCompletion
        loadCompletion = nil
        _ = completion?(nil, error)
    }

    func bannerAdViewDidClick(_ bannerAdView: YandexMobileAds.BannerAdView) {
        eventDelegate?.reportClick()
    }

    func bannerAdView(_ bannerAdView: YandexMobileAds.BannerAdView, didTrackImpression impressionData: ImpressionData?) {
        eventDelegate?.reportImpression()
    }
}

// MARK: - 3. Interstitial Custom Event (`NALXYandexInterstitialCustomEvent`)

@objc(NALXYandexInterstitialCustomEvent)
final class NALXYandexInterstitialCustomEvent: NSObject, MediationAdapter {
    private var interstitialAdapter: NALXYandexMediatedInterstitialAd?

    static func adSDKVersion() -> VersionNumber { NALXYandexCustomEventHelper.versionNumber() }
    static func adapterVersion() -> VersionNumber { NALXYandexCustomEventHelper.versionNumber() }
    static func networkExtrasClass() -> AdNetworkExtras.Type? { nil }

    static func setUpWith(
        _ configuration: MediationServerConfiguration,
        completionHandler: @escaping GADMediationAdapterSetUpCompletionBlock
    ) {
        NALXYandexCustomEventHelper.setUpYandex(completionHandler: completionHandler)
    }

    required override init() { super.init() }

    func loadInterstitial(
        for adConfiguration: MediationInterstitialAdConfiguration,
        completionHandler: @escaping GADMediationInterstitialLoadCompletionHandler
    ) {
        Task { @MainActor in
            let adapter = NALXYandexMediatedInterstitialAd()
            self.interstitialAdapter = adapter
            adapter.load(for: adConfiguration, completionHandler: completionHandler)
        }
    }
}

private final class NALXYandexMediatedInterstitialAd: NSObject, MediationInterstitialAd, YandexMobileAds.InterstitialAdDelegate {
    private let loader = YandexMobileAds.InterstitialAdLoader()
    private var yandexAd: YandexMobileAds.InterstitialAd?
    private weak var eventDelegate: MediationInterstitialAdEventDelegate?
    private var loadCompletion: GADMediationInterstitialLoadCompletionHandler?

    func load(
        for config: MediationInterstitialAdConfiguration,
        completionHandler: @escaping GADMediationInterstitialLoadCompletionHandler
    ) {
        guard let blockId = NALXYandexCustomEventHelper.extractBlockId(from: config.credentials.settings) else {
            _ = completionHandler(nil, NALXYandexCustomEventHelper.makeError(300, "Missing Yandex Interstitial blockID"))
            return
        }
        self.loadCompletion = completionHandler
        let unitId = config.isTestRequest ? "demo-interstitial-yandex" : blockId
        Task { @MainActor in
            self.loader.loadAd(with: YandexMobileAds.AdRequest(adUnitID: unitId)) { [weak self] result in
                guard let self else { return }
                let completion = self.loadCompletion
                self.loadCompletion = nil
                switch result {
                case .success(let ad):
                    self.yandexAd = ad
                    ad.delegate = self
                    self.eventDelegate = completion?(self, nil)
                case .failure(let err):
                    _ = completion?(nil, err)
                }
            }
        }
    }

    func present(from viewController: UIViewController) {
        guard let ad = yandexAd else {
            eventDelegate?.didFailToPresentWithError(NALXYandexCustomEventHelper.makeError(301, "Yandex Interstitial not loaded"))
            return
        }
        Task { @MainActor in
            ad.show(from: viewController)
        }
    }

    func interstitialAdDidShow(_ interstitialAd: YandexMobileAds.InterstitialAd) {
        eventDelegate?.willPresentFullScreenView()
    }

    func interstitialAd(_ interstitialAd: YandexMobileAds.InterstitialAd, didFailToShow error: Error) {
        eventDelegate?.didFailToPresentWithError(error)
    }

    func interstitialAdDidDismiss(_ interstitialAd: YandexMobileAds.InterstitialAd) {
        eventDelegate?.didDismissFullScreenView()
    }

    func interstitialAdDidClick(_ interstitialAd: YandexMobileAds.InterstitialAd) {
        eventDelegate?.reportClick()
    }

    func interstitialAd(_ interstitialAd: YandexMobileAds.InterstitialAd, didTrackImpression impressionData: ImpressionData?) {
        eventDelegate?.reportImpression()
    }
}

// MARK: - 4. Rewarded Custom Event (`NALXYandexRewardedCustomEvent`)

@objc(NALXYandexRewardedCustomEvent)
final class NALXYandexRewardedCustomEvent: NSObject, MediationAdapter {
    private var rewardedAdapter: NALXYandexMediatedRewardedAd?

    static func adSDKVersion() -> VersionNumber { NALXYandexCustomEventHelper.versionNumber() }
    static func adapterVersion() -> VersionNumber { NALXYandexCustomEventHelper.versionNumber() }
    static func networkExtrasClass() -> AdNetworkExtras.Type? { nil }

    static func setUpWith(
        _ configuration: MediationServerConfiguration,
        completionHandler: @escaping GADMediationAdapterSetUpCompletionBlock
    ) {
        NALXYandexCustomEventHelper.setUpYandex(completionHandler: completionHandler)
    }

    required override init() { super.init() }

    func loadRewardedAd(
        for adConfiguration: MediationRewardedAdConfiguration,
        completionHandler: @escaping GADMediationRewardedLoadCompletionHandler
    ) {
        Task { @MainActor in
            let adapter = NALXYandexMediatedRewardedAd()
            self.rewardedAdapter = adapter
            adapter.load(for: adConfiguration, completionHandler: completionHandler)
        }
    }
}

private final class NALXYandexMediatedRewardedAd: NSObject, MediationRewardedAd, YandexMobileAds.RewardedAdDelegate {
    private let loader = YandexMobileAds.RewardedAdLoader()
    private var yandexAd: YandexMobileAds.RewardedAd?
    private weak var eventDelegate: MediationRewardedAdEventDelegate?
    private var loadCompletion: GADMediationRewardedLoadCompletionHandler?

    func load(
        for config: MediationRewardedAdConfiguration,
        completionHandler: @escaping GADMediationRewardedLoadCompletionHandler
    ) {
        guard let blockId = NALXYandexCustomEventHelper.extractBlockId(from: config.credentials.settings) else {
            _ = completionHandler(nil, NALXYandexCustomEventHelper.makeError(400, "Missing Yandex Rewarded blockID"))
            return
        }
        self.loadCompletion = completionHandler
        let unitId = config.isTestRequest ? "demo-rewarded-yandex" : blockId
        Task { @MainActor in
            self.loader.loadAd(with: YandexMobileAds.AdRequest(adUnitID: unitId)) { [weak self] result in
                guard let self else { return }
                let completion = self.loadCompletion
                self.loadCompletion = nil
                switch result {
                case .success(let ad):
                    self.yandexAd = ad
                    ad.delegate = self
                    self.eventDelegate = completion?(self, nil)
                case .failure(let err):
                    _ = completion?(nil, err)
                }
            }
        }
    }

    func present(from viewController: UIViewController) {
        guard let ad = yandexAd else {
            eventDelegate?.didFailToPresentWithError(NALXYandexCustomEventHelper.makeError(401, "Yandex Rewarded not loaded"))
            return
        }
        Task { @MainActor in
            ad.show(from: viewController)
        }
    }

    func rewardedAdDidShow(_ rewardedAd: YandexMobileAds.RewardedAd) {
        eventDelegate?.willPresentFullScreenView()
        eventDelegate?.didStartVideo()
    }

    func rewardedAd(_ rewardedAd: YandexMobileAds.RewardedAd, didFailToShow error: Error) {
        eventDelegate?.didFailToPresentWithError(error)
    }

    func rewardedAd(_ rewardedAd: YandexMobileAds.RewardedAd, didReward reward: YandexMobileAds.Reward) {
        eventDelegate?.didEndVideo()
        eventDelegate?.didRewardUser()
    }

    func rewardedAdDidDismiss(_ rewardedAd: YandexMobileAds.RewardedAd) {
        eventDelegate?.didDismissFullScreenView()
    }

    func rewardedAdDidClick(_ rewardedAd: YandexMobileAds.RewardedAd) {
        eventDelegate?.reportClick()
    }

    func rewardedAd(_ rewardedAd: YandexMobileAds.RewardedAd, didTrackImpression impressionData: ImpressionData?) {
        eventDelegate?.reportImpression()
    }
}

// MARK: - 5. Native Custom Event (`NALXYandexNativeCustomEvent`)

@objc(NALXYandexNativeCustomEvent)
final class NALXYandexNativeCustomEvent: NSObject, MediationAdapter {
    private var nativeAdapter: NALXYandexMediatedNativeAd?

    static func adSDKVersion() -> VersionNumber { NALXYandexCustomEventHelper.versionNumber() }
    static func adapterVersion() -> VersionNumber { NALXYandexCustomEventHelper.versionNumber() }
    static func networkExtrasClass() -> AdNetworkExtras.Type? { nil }

    static func setUpWith(
        _ configuration: MediationServerConfiguration,
        completionHandler: @escaping GADMediationAdapterSetUpCompletionBlock
    ) {
        NALXYandexCustomEventHelper.setUpYandex(completionHandler: completionHandler)
    }

    required override init() { super.init() }

    func loadNativeAd(
        for adConfiguration: MediationNativeAdConfiguration,
        completionHandler: @escaping GADMediationNativeLoadCompletionHandler
    ) {
        Task { @MainActor in
            let adapter = NALXYandexMediatedNativeAd()
            self.nativeAdapter = adapter
            adapter.load(for: adConfiguration, completionHandler: completionHandler)
        }
    }
}

private final class NALXYandexMediatedNativeAd: NSObject, MediationNativeAd, YandexMobileAds.NativeAdDelegate {
    private let loader = YandexMobileAds.NativeAdLoader()
    private var yandexNativeAd: YandexMobileAds.NativeAd?
    private weak var eventDelegate: MediationNativeAdEventDelegate?
    private var loadCompletion: GADMediationNativeLoadCompletionHandler?
    private var yandexCardView: NalxNativeAdCardView?

    var headline: String? { yandexNativeAd?.adAssets().title }
    var body: String? { yandexNativeAd?.adAssets().body }
    var callToAction: String? { yandexNativeAd?.adAssets().callToAction }
    var advertiser: String? { yandexNativeAd?.adAssets().domain ?? yandexNativeAd?.adAssets().sponsored }
    var price: String? { yandexNativeAd?.adAssets().price }
    var store: String? { nil }
    var starRating: NSDecimalNumber? {
        if let rating = yandexNativeAd?.adAssets().rating {
            return NSDecimalNumber(value: rating.doubleValue)
        }
        return nil
    }
    var images: [GoogleMobileAds.NativeAdImage]?
    var icon: GoogleMobileAds.NativeAdImage?
    var extraAssets: [String: Any]? { nil }
    var mediaView: UIView? { yandexCardView }
    var adChoicesView: UIView? { nil }

    func handlesUserClicks() -> Bool { true }
    func handlesUserImpressions() -> Bool { true }

    func load(
        for config: MediationNativeAdConfiguration,
        completionHandler: @escaping GADMediationNativeLoadCompletionHandler
    ) {
        guard let blockId = NALXYandexCustomEventHelper.extractBlockId(from: config.credentials.settings) else {
            _ = completionHandler(nil, NALXYandexCustomEventHelper.makeError(500, "Missing Yandex Native blockID"))
            return
        }
        self.loadCompletion = completionHandler
        let unitId = config.isTestRequest ? "demo-native-content-yandex" : blockId
        Task { @MainActor in
            self.loader.loadAd(with: YandexMobileAds.AdRequest(adUnitID: unitId)) { [weak self] result in
                guard let self else { return }
                let completion = self.loadCompletion
                self.loadCompletion = nil
                switch result {
                case .success(let ad):
                    self.yandexNativeAd = ad
                    ad.delegate = self
                    let assets = ad.adAssets()
                    if let imgVal = assets.image?.imageValue {
                        self.images = [GoogleMobileAds.NativeAdImage(image: imgVal)]
                    }
                    if let iconVal = assets.icon?.imageValue {
                        self.icon = GoogleMobileAds.NativeAdImage(image: iconVal)
                    }
                    let card = NalxNativeAdCardView(frame: .zero)
                    let hasMedia = assets.media != nil || assets.image != nil
                    card.updateMediaVisibility(hasMedia: hasMedia)
                    try? ad.bind(with: card)
                    self.yandexCardView = card
                    self.eventDelegate = completion?(self, nil)
                case .failure(let err):
                    _ = completion?(nil, err)
                }
            }
        }
    }

    func nativeAdDidClick(_ ad: YandexMobileAds.NativeAd) {
        eventDelegate?.reportClick()
    }

    func nativeAd(_ ad: YandexMobileAds.NativeAd, didTrackImpression impressionData: ImpressionData?) {
        eventDelegate?.reportImpression()
    }
}
