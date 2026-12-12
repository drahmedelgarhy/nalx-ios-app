import AppTrackingTransparency
import Foundation
import UIKit
import WebKit
@preconcurrency import YandexMobileAds

/// Native iOS Yandex Easy Monetization Manager (`YandexMobileAdsMediation 8.8.0`).
///
/// Mirrors the Android `OLXFreeAdMobBridge` event contract so the live `https://nalx.app`
/// web layer automatically renders and monetizes all 5 iOS formats:
/// 1. Banner (`BannerAdView` + `BannerAdSize.sticky`)
/// 2. Native In-Feed (`NativeAdLoader` + `NalxNativeAdCardView`)
/// 3. Interstitial (`InterstitialAdLoader` + `InterstitialAd`)
/// 4. App Open (`AppOpenAdLoader` + `AppOpenAd`, cold start + warm resume)
/// 5. Rewarded Video (`RewardedAdLoader` + `RewardedAd`)
///
/// App Store & Revenue Safety:
/// - Requests App Tracking Transparency (ATT) strictly after app UI is active.
/// - Propagates ATT authorization to `YandexAds.setUserConsent(...)`.
/// - Clips inline Banner & Native overlays strictly between `safeTopCss` and `safeBottomCss`
///   so native views never overlap sticky headers, modals, or bottom navigation.
/// - Rejects Android `20597338` unit IDs; stays dormant in Release until all `20638090` IDs
///   and the real iOS `GADApplicationIdentifier` are configured.
@MainActor
final class YandexIosAdsManager: NSObject {

    private final class BannerSlotHolder: NSObject, BannerAdViewDelegate {
        let slotId: String
        let requestSeq: String
        let unitId: String
        let containerView: UIView
        let bannerView: BannerAdView
        var isDarkTheme: Bool
        var widthCss: CGFloat
        var heightCss: CGFloat
        var loaded = false
        weak var owner: YandexIosAdsManager?

        init(
            slotId: String,
            requestSeq: String,
            unitId: String,
            widthCss: CGFloat,
            isDarkTheme: Bool,
            owner: YandexIosAdsManager
        ) {
            self.slotId = slotId
            self.requestSeq = requestSeq
            self.unitId = unitId
            self.widthCss = max(280, widthCss)
            self.isDarkTheme = isDarkTheme
            self.owner = owner

            let adSize = BannerAdSize.sticky(containerWidth: self.widthCss)
            self.heightCss = max(50, min(90, ceil(self.widthCss * 0.16)))
            self.bannerView = BannerAdView(adSize: adSize)
            self.containerView = UIView(frame: .zero)
            super.init()

            containerView.backgroundColor = .clear
            containerView.clipsToBounds = true
            containerView.isHidden = true

            bannerView.translatesAutoresizingMaskIntoConstraints = false
            bannerView.delegate = self
            containerView.addSubview(bannerView)
            NSLayoutConstraint.activate([
                bannerView.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
                bannerView.topAnchor.constraint(equalTo: containerView.topAnchor),
            ])
        }

        func load() {
            bannerView.loadAd(with: AdRequest(adUnitID: unitId))
        }

        func tearDown() {
            bannerView.delegate = nil
            bannerView.removeFromSuperview()
            containerView.removeFromSuperview()
        }

        nonisolated func bannerAdViewDidLoad(_ bannerAdView: BannerAdView) {
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                self.loaded = true
                let intrinsicH = bannerAdView.intrinsicContentSize.height
                if intrinsicH >= 50 && intrinsicH <= 180 {
                    self.heightCss = ceil(intrinsicH)
                }
                owner.bannerLoadedCount += 1
                owner.lastBannerLoadedAtMs = owner.nowMs()
                owner.syncStateMirrorToWeb()
                owner.dispatchBannerLoaded(slotId: self.slotId, heightCss: Int(self.heightCss), widthCss: Int(self.widthCss))
            }
        }

        nonisolated func bannerAdViewDidFailLoading(_ bannerAdView: BannerAdView, error: Error) {
            let nsErr = error as NSError
            let desc = error.localizedDescription
            let noFill = desc.lowercased().contains("no fill") || nsErr.code == 3 || nsErr.code == 4
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                self.loaded = false
                self.containerView.isHidden = true
                if noFill {
                    owner.bannerNoFillCount += 1
                } else {
                    owner.bannerFailedCount += 1
                }
                owner.syncStateMirrorToWeb()
                owner.dispatchBannerFailed(slotId: self.slotId, code: nsErr.code, message: desc, noFill: noFill)
            }
        }

        nonisolated func bannerAdViewDidClick(_ bannerAdView: BannerAdView) {
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                owner.bannerClicksCount += 1
                owner.sdkClicksCount += 1
                owner.syncStateMirrorToWeb()
                owner.dispatchBannerSdkEvent(slotId: self.slotId, type: "click", impId: nil)
            }
        }

        nonisolated func bannerAdView(_ bannerAdView: BannerAdView, didTrackImpression impressionData: ImpressionData?) {
            let impId = UUID().uuidString
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                owner.bannerImpressionsCount += 1
                owner.sdkImpressionsCount += 1
                owner.syncStateMirrorToWeb()
                owner.dispatchBannerSdkEvent(slotId: self.slotId, type: "impression", impId: impId)
            }
        }
    }

    private final class NativeSlotHolder: NSObject, NativeAdDelegate {
        let slotId: String
        let logicalKey: String
        let requestSeq: String
        let unitId: String
        let loader = NativeAdLoader()
        let containerView = UIView(frame: .zero)
        let cardView = NalxNativeAdCardView(frame: .zero)
        var nativeAd: NativeAd?
        var isDarkTheme: Bool
        var widthCss: CGFloat = 340
        var heightCss: CGFloat = 240
        var loaded = false
        weak var owner: YandexIosAdsManager?

        init(
            slotId: String,
            logicalKey: String,
            requestSeq: String,
            unitId: String,
            isDarkTheme: Bool,
            owner: YandexIosAdsManager
        ) {
            self.slotId = slotId
            self.logicalKey = logicalKey
            self.requestSeq = requestSeq
            self.unitId = unitId
            self.isDarkTheme = isDarkTheme
            self.owner = owner
            super.init()

            containerView.backgroundColor = .clear
            containerView.clipsToBounds = true
            containerView.isHidden = true

            cardView.translatesAutoresizingMaskIntoConstraints = false
            cardView.applyTheme(isDark: isDarkTheme)
            containerView.addSubview(cardView)
            NSLayoutConstraint.activate([
                cardView.topAnchor.constraint(equalTo: containerView.topAnchor),
                cardView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
                cardView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
                cardView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            ])
        }

        func load() {
            let request = AdRequest(adUnitID: unitId)
            loader.loadAd(with: request) { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self, let owner = self.owner else { return }
                    guard owner.nativeSlots[self.slotId] === self else { return }
                    switch result {
                    case .success(let ad):
                        self.nativeAd = ad
                        ad.delegate = self
                        do {
                            let hasMedia = ad.adAssets().media != nil || ad.adAssets().image != nil
                            self.cardView.updateMediaVisibility(hasMedia: hasMedia)
                            self.cardView.applyTheme(isDark: self.isDarkTheme)
                            try ad.bind(with: self.cardView)
                            self.loaded = true
                            self.heightCss = self.cardView.measureFittedHeight(forWidth: self.widthCss)
                            owner.lastNativeLoadedAtMs = owner.nowMs()
                            owner.syncStateMirrorToWeb()
                            let headline = ad.adAssets().title ?? "Sponsored"
                            owner.dispatchNativeLoaded(slotId: self.slotId, heightCss: Int(self.heightCss), headline: headline)
                        } catch {
                            self.loaded = false
                            owner.nativeFailedCount += 1
                            owner.syncStateMirrorToWeb()
                            owner.dispatchNativeFailed(
                                slotId: self.slotId,
                                code: -2,
                                message: error.localizedDescription,
                                noFill: false
                            )
                        }
                    case .failure(let error):
                        let nsErr = error as NSError
                        let desc = error.localizedDescription
                        let noFill = desc.lowercased().contains("no fill") || nsErr.code == 3 || nsErr.code == 4
                        self.loaded = false
                        if noFill {
                            owner.nativeNoFillCount += 1
                        } else {
                            owner.nativeFailedCount += 1
                        }
                        owner.syncStateMirrorToWeb()
                        owner.dispatchNativeFailed(slotId: self.slotId, code: nsErr.code, message: desc, noFill: noFill)
                    }
                }
            }
        }

        func tearDown() {
            nativeAd?.delegate = nil
            nativeAd = nil
            cardView.removeFromSuperview()
            containerView.removeFromSuperview()
        }

        nonisolated func nativeAdDidClick(_ ad: NativeAd) {
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                owner.sdkClicksCount += 1
                owner.syncStateMirrorToWeb()
                owner.dispatchNativeSdkEvent(slotId: self.slotId, type: "click", impId: nil)
            }
        }

        nonisolated func nativeAd(_ ad: NativeAd, didTrackImpression impressionData: ImpressionData?) {
            let impId = UUID().uuidString
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                owner.sdkImpressionsCount += 1
                owner.syncStateMirrorToWeb()
                owner.dispatchNativeSdkEvent(slotId: self.slotId, type: "impression", impId: impId)
            }
        }
    }

    // MARK: - Dependencies & State

    let config: YandexIosAdConfig
    private weak var hostViewController: UIViewController?
    private weak var webView: WKWebView?

    private var consentReady = false
    private var canRequestAdsFlag = false
    private var sdkInitialized = false
    private var activeProvider = "yandex"
    private var lastBridgeEvent = "iOS Yandex Easy Monetization Standby"

    // Inline overlay slots anchored to WKWebView.scrollView
    private var bannerSlots: [String: BannerSlotHolder] = [:]
    private var nativeSlots: [String: NativeSlotHolder] = [:]

    // Fullscreen loaders & active ads
    private let interstitialLoader = InterstitialAdLoader()
    private var cachedInterstitial: InterstitialAd?
    private var isInterstitialLoading = false
    private var isInterstitialShowing = false
    private var interstitialActiveUnitId = ""
    private var interstitialActivePlacement = ""
    private var interstitialActiveImpId = ""
    private var lastInterstitialShownMs: Int64 = 0
    private var interstitialCooldownSeconds: Int = 60
    private var interstitialMaxPerSession: Int = 4
    private var interstitialShownCountSession: Int = 0

    private let appOpenLoader = AppOpenAdLoader()
    private var cachedAppOpen: AppOpenAd?
    private var isAppOpenLoading = false
    private var isAppOpenShowing = false
    private var appOpenEnabled = true
    private var appOpenRouteEligible = true
    private var appOpenCooldownMinutes = 1
    private var appOpenActiveUnitId = ""
    private var appOpenActivePlacement = "cold_start"
    private var appOpenActiveImpId = ""
    private var hasEnteredBackgroundAtMs: Int64 = 0
    private var hasCompletedInitialColdStart = false
    private var suppressNextAppOpenArmedAtMs: Int64 = 0

    private let rewardedLoader = RewardedAdLoader()
    private var cachedRewarded: RewardedAd?
    private var isRewardedLoading = false
    private var isRewardedShowing = false
    private var rewardedActiveUnitId = ""
    private var rewardedActiveImpId = ""
    private var rewardedEarnedFlag = false
    private var pendingRewardedShowAfterLoad = false
    private var rewardedRequestsCount = 0
    private var rewardedLoadedCount = 0
    private var rewardedCompletedCount = 0
    private var lastRewardedLoadedAtMs: Int64 = 0
    private var lastRewardedErrorCode = 0
    private var lastRewardedErrorMessage = ""

    // Telemetry counters
    private var bannerRequestsCount = 0
    private var bannerLoadedCount = 0
    private var bannerNoFillCount = 0
    private var bannerFailedCount = 0
    private var bannerImpressionsCount = 0
    private var bannerClicksCount = 0
    private var lastBannerLoadedAtMs: Int64 = 0
    private var requestedNativeSlotsCount = 0
    private var nativeNoFillCount = 0
    private var nativeFailedCount = 0
    private var lastNativeLoadedAtMs: Int64 = 0
    private var sdkImpressionsCount = 0
    private var sdkClicksCount = 0

    private static let lastAppOpenShownPrefKey = "nalx_ios_yandex_last_app_open_ms"
    private static let minBackgroundDwellMs: Int64 = 4_000
    private static let suppressAppOpenTtlMs: Int64 = 20_000

    init(config: YandexIosAdConfig = .loadFromBundle()) {
        self.config = config
        super.init()
        setupLifecycleObservers()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func attach(hostViewController: UIViewController, webView: WKWebView) {
        self.hostViewController = hostViewController
        self.webView = webView
    }

    /// Starts ATT consent flow + Yandex SDK initialization once the app window is active.
    func startConsentAndSdkBootstrap() {
        // Skip system ATT popup & mediation network boot only during automated XCUITest runs
        // so simulator quiescence checks never stall; real Debug/TestFlight/Release launches run in full.
        if ProcessInfo.processInfo.arguments.contains("-NALXDisableSystemPrompts") {
            return
        }
        guard config.isAdsBridgeActive else {
            lastBridgeEvent = "iOS Yandex Ads Standby (awaiting App 20638090 unit IDs)"
            return
        }
        guard !consentReady else {
            notifyConsentReadyToWeb()
            return
        }

        // Apple App Store Guideline 5.1.2: request ATT strictly when UI is active after brief paint settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            self.requestTrackingAuthorizationIfNeeded { [weak self] trackingAuthorized in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    YandexAds.setUserConsent(trackingAuthorized)
                    await YandexAds.initializeSDK()
                    self.sdkInitialized = true
                    self.consentReady = true
                    self.canRequestAdsFlag = true
                    self.lastBridgeEvent = "Yandex Mobile Ads iOS \(YandexIosAdConfig.yandexSdkVersion) Ready"
                    self.syncStateMirrorToWeb()
                    self.notifyConsentReadyToWeb()
                    self.preloadFullscreenAdsOnBoot()
                }
            }
        }
    }

    func armSuppressNextAppOpen() {
        suppressNextAppOpenArmedAtMs = nowMs()
    }

    func destroyAllInlineSlotsForNavigation() {
        for (_, holder) in bannerSlots {
            holder.tearDown()
        }
        bannerSlots.removeAll()
        for (_, holder) in nativeSlots {
            holder.tearDown()
        }
        nativeSlots.removeAll()
        syncStateMirrorToWeb()
    }

    func handleWebMessage(action: String, body: [String: Any]) {
        guard config.isAdsBridgeActive else { return }

        switch action {
        case "adConfigureProvider":
            if let json = body["configJson"] as? String {
                configureAdProviderRuntime(configJson: json)
            }

        case "adRequestBanner":
            let slotId = (body["slotId"] as? String) ?? ""
            let reqSeq = (body["requestSeqStr"] as? String) ?? "0"
            let requestedUnit = (body["adUnitId"] as? String) ?? ""
            let widthCss = CGFloat((body["widthCss"] as? Double) ?? 320)
            let isDark = (body["isDarkTheme"] as? Bool) ?? false
            requestBannerAdSlot(
                slotId: slotId,
                requestSeq: reqSeq,
                requestedUnitId: requestedUnit,
                widthCss: widthCss,
                isDarkTheme: isDark
            )

        case "adUpdateBannerLayout":
            let slotId = (body["slotId"] as? String) ?? ""
            updateBannerAdSlotLayout(
                slotId: slotId,
                docLeftCss: CGFloat((body["docLeftCss"] as? Double) ?? 0),
                docTopCss: CGFloat((body["docTopCss"] as? Double) ?? 0),
                widthCss: CGFloat((body["widthCss"] as? Double) ?? 320),
                safeTopCss: CGFloat((body["safeTopCss"] as? Double) ?? 0),
                safeBottomCss: CGFloat((body["safeBottomCss"] as? Double) ?? 0),
                visible: (body["visible"] as? Bool) ?? false
            )

        case "adSetBannerVisible":
            if let slotId = body["slotId"] as? String, let visible = body["visible"] as? Bool {
                bannerSlots[slotId]?.containerView.isHidden = !(visible && (bannerSlots[slotId]?.loaded ?? false))
            }

        case "adDestroyBanner":
            if let slotId = body["slotId"] as? String {
                bannerSlots.removeValue(forKey: slotId)?.tearDown()
                syncStateMirrorToWeb()
            }

        case "adRequestNative":
            let slotId = (body["slotId"] as? String) ?? ""
            let logicalKey = (body["logicalKey"] as? String) ?? slotId
            let reqSeq = (body["requestSeqStr"] as? String) ?? "0"
            let requestedUnit = (body["adUnitId"] as? String) ?? ""
            let isDark = (body["isDarkTheme"] as? Bool) ?? false
            requestNativeAdSlot(
                slotId: slotId,
                logicalKey: logicalKey,
                requestSeq: reqSeq,
                requestedUnitId: requestedUnit,
                isDarkTheme: isDark
            )

        case "adUpdateNativeLayout":
            let slotId = (body["slotId"] as? String) ?? ""
            updateNativeAdSlotLayout(
                slotId: slotId,
                docLeftCss: CGFloat((body["docLeftCss"] as? Double) ?? 0),
                docTopCss: CGFloat((body["docTopCss"] as? Double) ?? 0),
                widthCss: CGFloat((body["widthCss"] as? Double) ?? 340),
                safeTopCss: CGFloat((body["safeTopCss"] as? Double) ?? 0),
                safeBottomCss: CGFloat((body["safeBottomCss"] as? Double) ?? 0),
                isDarkTheme: (body["isDarkTheme"] as? Bool) ?? false,
                visible: (body["visible"] as? Bool) ?? false
            )

        case "adSetNativeVisible":
            if let slotId = body["slotId"] as? String, let visible = body["visible"] as? Bool {
                nativeSlots[slotId]?.containerView.isHidden = !(visible && (nativeSlots[slotId]?.loaded ?? false))
            }

        case "adDestroyNative":
            if let slotId = body["slotId"] as? String {
                nativeSlots.removeValue(forKey: slotId)?.tearDown()
                syncStateMirrorToWeb()
            }

        case "adPreloadInterstitial":
            let requestedUnit = (body["requestedUnitId"] as? String) ?? ""
            preloadInterstitialAd(requestedUnitId: requestedUnit)

        case "adShowInterstitial":
            let placement = (body["placement"] as? String) ?? "natural_transition"
            let requestedUnit = (body["requestedUnitId"] as? String) ?? ""
            showInterstitialAd(placement: placement, requestedUnitId: requestedUnit)

        case "adConfigureAppOpen":
            let enabled = (body["enabled"] as? Bool) ?? true
            let cooldown = (body["cooldownMinutes"] as? Int) ?? 1
            appOpenEnabled = enabled
            appOpenCooldownMinutes = max(1, min(1440, cooldown))
            if enabled && sdkInitialized && cachedAppOpen == nil && !isAppOpenLoading {
                preloadAppOpenAd()
            }
            syncStateMirrorToWeb()

        case "adSetAppOpenRouteEligible":
            appOpenRouteEligible = (body["eligible"] as? Bool) ?? true

        case "adPreloadRewarded":
            let requestedUnit = (body["requestedUnitId"] as? String) ?? ""
            preloadRewardedAd(requestedUnitId: requestedUnit)

        case "adShowRewarded":
            let requestedUnit = (body["requestedUnitId"] as? String) ?? ""
            showRewardedAd(requestedUnitId: requestedUnit)

        default:
            break
        }
    }

    // MARK: - Provider Runtime Config

    private func configureAdProviderRuntime(configJson: String) {
        guard let data = configJson.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        if let provider = (json["activeProvider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !provider.isEmpty {
            activeProvider = provider == "none" ? "none" : "yandex"
        }
        if let yandex = json["yandex"] as? [String: Any] {
            if let cd = yandex["interstitialCooldownSeconds"] as? Int {
                interstitialCooldownSeconds = max(30, min(3600, cd))
            }
            if let maxSess = yandex["interstitialMaxPerSession"] as? Int {
                interstitialMaxPerSession = max(1, min(8, maxSess))
            }
            if let aoEnabled = yandex["appOpenEnabled"] as? Bool {
                appOpenEnabled = aoEnabled
            }
            if let aoCd = yandex["appOpenCooldownMinutes"] as? Int {
                appOpenCooldownMinutes = max(1, min(1440, aoCd))
            }
        }
        if activeProvider == "none" {
            destroyAllInlineSlotsForNavigation()
        }
        syncStateMirrorToWeb()
    }

    // MARK: - 1. Banner Ads

    private func requestBannerAdSlot(
        slotId: String,
        requestSeq: String,
        requestedUnitId: String,
        widthCss: CGFloat,
        isDarkTheme: Bool
    ) {
        guard !slotId.isEmpty, activeProvider != "none", consentReady, canRequestAdsFlag,
              let webView,
              let unitId = config.resolveUnitId(for: .banner, remoteOverride: requestedUnitId) else {
            dispatchBannerFailed(slotId: slotId, code: -1, message: "Yandex iOS banner unavailable", noFill: false)
            return
        }

        bannerSlots.removeValue(forKey: slotId)?.tearDown()
        let holder = BannerSlotHolder(
            slotId: slotId,
            requestSeq: requestSeq,
            unitId: unitId,
            widthCss: widthCss,
            isDarkTheme: isDarkTheme,
            owner: self
        )
        webView.scrollView.addSubview(holder.containerView)
        bannerSlots[slotId] = holder
        bannerRequestsCount += 1
        syncStateMirrorToWeb()
        holder.load()
    }

    private func updateBannerAdSlotLayout(
        slotId: String,
        docLeftCss: CGFloat,
        docTopCss: CGFloat,
        widthCss: CGFloat,
        safeTopCss: CGFloat,
        safeBottomCss: CGFloat,
        visible: Bool
    ) {
        guard let holder = bannerSlots[slotId], let webView else { return }
        let w = max(280, widthCss)
        let h = holder.heightCss
        holder.containerView.frame = CGRect(x: docLeftCss, y: docTopCss, width: w, height: h)
        let shouldShow = visible && holder.loaded && activeProvider != "none"
        holder.containerView.isHidden = !shouldShow
        applyViewportSafeMask(
            to: holder.containerView,
            webView: webView,
            safeTopCss: safeTopCss,
            safeBottomCss: safeBottomCss
        )
    }

    // MARK: - 2. Native Ads

    private func requestNativeAdSlot(
        slotId: String,
        logicalKey: String,
        requestSeq: String,
        requestedUnitId: String,
        isDarkTheme: Bool
    ) {
        guard !slotId.isEmpty, activeProvider != "none", consentReady, canRequestAdsFlag,
              let webView,
              let unitId = config.resolveUnitId(for: .native, remoteOverride: requestedUnitId) else {
            dispatchNativeFailed(slotId: slotId, code: -1, message: "Yandex iOS native unavailable", noFill: false)
            return
        }

        nativeSlots.removeValue(forKey: slotId)?.tearDown()
        let holder = NativeSlotHolder(
            slotId: slotId,
            logicalKey: logicalKey,
            requestSeq: requestSeq,
            unitId: unitId,
            isDarkTheme: isDarkTheme,
            owner: self
        )
        webView.scrollView.addSubview(holder.containerView)
        nativeSlots[slotId] = holder
        requestedNativeSlotsCount += 1
        syncStateMirrorToWeb()
        holder.load()
    }

    private func updateNativeAdSlotLayout(
        slotId: String,
        docLeftCss: CGFloat,
        docTopCss: CGFloat,
        widthCss: CGFloat,
        safeTopCss: CGFloat,
        safeBottomCss: CGFloat,
        isDarkTheme: Bool,
        visible: Bool
    ) {
        guard let holder = nativeSlots[slotId], let webView else { return }
        let w = max(240, widthCss)
        if holder.isDarkTheme != isDarkTheme {
            holder.isDarkTheme = isDarkTheme
            holder.cardView.applyTheme(isDark: isDarkTheme)
        }
        if abs(holder.widthCss - w) > 8, holder.loaded {
            holder.widthCss = w
            let newH = holder.cardView.measureFittedHeight(forWidth: w)
            if abs(newH - holder.heightCss) >= 4 {
                holder.heightCss = newH
                dispatchNativeResized(slotId: slotId, heightCss: Int(newH))
            }
        } else {
            holder.widthCss = w
        }

        holder.containerView.frame = CGRect(x: docLeftCss, y: docTopCss, width: w, height: holder.heightCss)
        let shouldShow = visible && holder.loaded && activeProvider != "none"
        holder.containerView.isHidden = !shouldShow
        applyViewportSafeMask(
            to: holder.containerView,
            webView: webView,
            safeTopCss: safeTopCss,
            safeBottomCss: safeBottomCss
        )
    }

    /// Masks an inline scrollView overlay so it never renders over fixed header (`safeTopCss`)
    /// or fixed bottom navigation (`viewportHeight - safeBottomCss`).
    private func applyViewportSafeMask(
        to containerView: UIView,
        webView: WKWebView,
        safeTopCss: CGFloat,
        safeBottomCss: CGFloat
    ) {
        guard !containerView.isHidden else {
            containerView.layer.mask = nil
            return
        }
        let scrollOffsetY = webView.scrollView.contentOffset.y
        let viewportHeight = webView.bounds.height
        let safeMinY = scrollOffsetY + max(0, safeTopCss)
        let safeMaxY = scrollOffsetY + max(safeTopCss, viewportHeight - max(0, safeBottomCss))
        let visibleTopInLocal = max(0, safeMinY - containerView.frame.minY)
        let visibleBottomInLocal = min(containerView.bounds.height, safeMaxY - containerView.frame.minY)
        if visibleBottomInLocal <= visibleTopInLocal {
            containerView.isHidden = true
            containerView.layer.mask = nil
            return
        }
        if visibleTopInLocal <= 0 && visibleBottomInLocal >= containerView.bounds.height {
            containerView.layer.mask = nil
            return
        }
        let maskLayer = CAShapeLayer()
        maskLayer.path = UIBezierPath(
            rect: CGRect(
                x: 0,
                y: visibleTopInLocal,
                width: containerView.bounds.width,
                height: visibleBottomInLocal - visibleTopInLocal
            )
        ).cgPath
        containerView.layer.mask = maskLayer
    }

    // MARK: - 3. Interstitial Ads

    private func preloadInterstitialAd(requestedUnitId: String) {
        guard activeProvider != "none", sdkInitialized, consentReady, canRequestAdsFlag,
              cachedInterstitial == nil, !isInterstitialLoading,
              let unitId = config.resolveUnitId(for: .interstitial, remoteOverride: requestedUnitId) else {
            return
        }
        isInterstitialLoading = true
        interstitialActiveUnitId = unitId
        syncStateMirrorToWeb()
        dispatchFullScreenEvent("olxfree:interstitial-request", unitId: unitId, impId: "", placement: "natural_transition_preload")

        interstitialLoader.loadAd(with: AdRequest(adUnitID: unitId)) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isInterstitialLoading = false
                switch result {
                case .success(let ad):
                    self.cachedInterstitial = ad
                    ad.delegate = self
                    self.syncStateMirrorToWeb()
                    self.dispatchFullScreenEvent("olxfree:interstitial-loaded", unitId: unitId, impId: "", placement: "natural_transition_preload")
                case .failure(let error):
                    let nsErr = error as NSError
                    self.syncStateMirrorToWeb()
                    self.dispatchSimpleErrorEvent("olxfree:interstitial-failed", unitId: unitId, code: nsErr.code, message: error.localizedDescription)
                }
            }
        }
    }

    private func showInterstitialAd(placement: String, requestedUnitId: String) {
        guard activeProvider != "none", sdkInitialized,
              !isInterstitialShowing, !isAppOpenShowing, !isRewardedShowing,
              interstitialShownCountSession < interstitialMaxPerSession,
              let hostVC = topPresentingViewController() else {
            return
        }
        let elapsedSec = (nowMs() - lastInterstitialShownMs) / 1000
        guard lastInterstitialShownMs == 0 || elapsedSec >= Int64(interstitialCooldownSeconds) else {
            return
        }
        guard let ad = cachedInterstitial else {
            preloadInterstitialAd(requestedUnitId: requestedUnitId)
            return
        }
        cachedInterstitial = nil
        isInterstitialShowing = true
        interstitialActivePlacement = placement
        interstitialActiveImpId = UUID().uuidString
        lastInterstitialShownMs = nowMs()
        interstitialShownCountSession += 1
        syncStateMirrorToWeb()
        ad.show(from: hostVC)
    }

    // MARK: - 4. App Open Ads

    private func preloadFullscreenAdsOnBoot() {
        if appOpenEnabled {
            preloadAppOpenAd()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            self?.preloadInterstitialAd(requestedUnitId: "")
        }
    }

    private func preloadAppOpenAd() {
        guard activeProvider != "none", appOpenEnabled, sdkInitialized, consentReady, canRequestAdsFlag,
              cachedAppOpen == nil, !isAppOpenLoading,
              let unitId = config.resolveUnitId(for: .appOpen) else {
            return
        }
        isAppOpenLoading = true
        appOpenActiveUnitId = unitId
        syncStateMirrorToWeb()
        dispatchFullScreenEvent("olxfree:appopen-request", unitId: unitId, impId: "", placement: "preload")

        appOpenLoader.loadAd(with: AdRequest(adUnitID: unitId)) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppOpenLoading = false
                switch result {
                case .success(let ad):
                    self.cachedAppOpen = ad
                    ad.delegate = self
                    self.syncStateMirrorToWeb()
                    self.dispatchFullScreenEvent("olxfree:appopen-loaded", unitId: unitId, impId: "", placement: "preload")
                    if !self.hasCompletedInitialColdStart {
                        self.hasCompletedInitialColdStart = true
                        self.tryShowAppOpen(placement: "cold_start")
                    }
                case .failure(let error):
                    let nsErr = error as NSError
                    let desc = error.localizedDescription
                    let noFill = desc.lowercased().contains("no fill") || nsErr.code == 3 || nsErr.code == 4
                    self.syncStateMirrorToWeb()
                    self.dispatchAppOpenFailed(unitId: unitId, placement: "preload", code: nsErr.code, message: desc, noFill: noFill)
                }
            }
        }
    }

    private func tryShowAppOpen(placement: String) {
        guard activeProvider != "none", appOpenEnabled, appOpenRouteEligible,
              !isAppOpenShowing, !isInterstitialShowing, !isRewardedShowing,
              let hostVC = topPresentingViewController() else {
            return
        }
        if consumeSuppressNextAppOpenIfFresh() {
            return
        }
        let lastShown = Int64(UserDefaults.standard.double(forKey: Self.lastAppOpenShownPrefKey))
        let cooldownMs = Int64(appOpenCooldownMinutes) * 60_000
        if lastShown > 0 && (nowMs() - lastShown) < cooldownMs {
            return
        }
        guard let ad = cachedAppOpen else {
            preloadAppOpenAd()
            return
        }
        cachedAppOpen = nil
        isAppOpenShowing = true
        appOpenActivePlacement = placement
        appOpenActiveImpId = UUID().uuidString
        UserDefaults.standard.set(Double(nowMs()), forKey: Self.lastAppOpenShownPrefKey)
        syncStateMirrorToWeb()
        ad.show(from: hostVC)
    }

    // MARK: - 5. Rewarded Video Ads

    private func preloadRewardedAd(requestedUnitId: String) {
        guard activeProvider != "none", sdkInitialized, consentReady, canRequestAdsFlag,
              cachedRewarded == nil, !isRewardedLoading,
              let unitId = config.resolveUnitId(for: .rewarded, remoteOverride: requestedUnitId) else {
            return
        }
        isRewardedLoading = true
        rewardedActiveUnitId = unitId
        rewardedRequestsCount += 1
        syncStateMirrorToWeb()
        dispatchFullScreenEvent("olxfree:rewarded-request", unitId: unitId, impId: "", placement: "member_rewards_wallet")

        rewardedLoader.loadAd(with: AdRequest(adUnitID: unitId)) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isRewardedLoading = false
                switch result {
                case .success(let ad):
                    self.cachedRewarded = ad
                    ad.delegate = self
                    self.rewardedLoadedCount += 1
                    self.lastRewardedLoadedAtMs = self.nowMs()
                    self.lastRewardedErrorCode = 0
                    self.lastRewardedErrorMessage = ""
                    self.syncStateMirrorToWeb()
                    self.dispatchFullScreenEvent("olxfree:rewarded-loaded", unitId: unitId, impId: "", placement: "member_rewards_wallet")
                    if self.pendingRewardedShowAfterLoad {
                        self.pendingRewardedShowAfterLoad = false
                        self.showRewardedAd(requestedUnitId: requestedUnitId)
                    }
                case .failure(let error):
                    let nsErr = error as NSError
                    let desc = error.localizedDescription
                    let noFill = desc.lowercased().contains("no fill") || nsErr.code == 3 || nsErr.code == 4
                    self.pendingRewardedShowAfterLoad = false
                    self.lastRewardedErrorCode = nsErr.code
                    self.lastRewardedErrorMessage = desc
                    self.syncStateMirrorToWeb()
                    self.dispatchRewardedFailed(unitId: unitId, code: nsErr.code, message: desc, noFill: noFill)
                }
            }
        }
    }

    private func showRewardedAd(requestedUnitId: String) {
        guard activeProvider != "none", sdkInitialized,
              !isRewardedShowing, !isInterstitialShowing, !isAppOpenShowing,
              let hostVC = topPresentingViewController() else {
            dispatchRewardedFailed(unitId: rewardedActiveUnitId, code: -1, message: "Rewarded ad unavailable", noFill: false)
            return
        }
        guard let ad = cachedRewarded else {
            pendingRewardedShowAfterLoad = true
            preloadRewardedAd(requestedUnitId: requestedUnitId)
            return
        }
        cachedRewarded = nil
        isRewardedShowing = true
        rewardedEarnedFlag = false
        rewardedActiveImpId = UUID().uuidString
        syncStateMirrorToWeb()
        ad.show(from: hostVC)
    }

    // MARK: - App Lifecycle & ATT

    private func setupLifecycleObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
    }

    @objc private func handleDidEnterBackground() {
        hasEnteredBackgroundAtMs = nowMs()
        dispatchWebEvent("olxfree:app-paused", payload: [:])
    }

    @objc private func handleWillEnterForeground() {
        dispatchWebEvent("olxfree:app-resumed", payload: [:])
        guard hasEnteredBackgroundAtMs > 0 else { return }
        let dwell = nowMs() - hasEnteredBackgroundAtMs
        hasEnteredBackgroundAtMs = 0
        if dwell >= Self.minBackgroundDwellMs {
            tryShowAppOpen(placement: "warm_resume")
        }
    }

    private func consumeSuppressNextAppOpenIfFresh() -> Bool {
        guard suppressNextAppOpenArmedAtMs > 0 else { return false }
        let age = nowMs() - suppressNextAppOpenArmedAtMs
        suppressNextAppOpenArmedAtMs = 0
        return age >= 0 && age <= Self.suppressAppOpenTtlMs
    }

    private func requestTrackingAuthorizationIfNeeded(completion: @escaping (Bool) -> Void) {
        if #available(iOS 14.5, *) {
            let current = ATTrackingManager.trackingAuthorizationStatus
            if current != .notDetermined {
                completion(current == .authorized)
                return
            }
            ATTrackingManager.requestTrackingAuthorization { status in
                completion(status == .authorized)
            }
        } else {
            completion(true)
        }
    }

    private func topPresentingViewController() -> UIViewController? {
        guard var top = hostViewController else { return nil }
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }

    private func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    // MARK: - JS Bridge & Event Dispatch

    func buildDocumentStartBridgeScript(handlerName: String, appVersion: String, buildNumber: String) -> String {
        guard config.isAdsBridgeActive else { return "" }
        let debugLit = config.isDebugBuild ? "true" : "false"
        let sdkVer = YandexIosAdConfig.yandexSdkVersion
        let appId = config.appId

        return """
        window.__NALX_IOS_AD_STATE__ = {
          consentReady: false,
          canRequestAds: false,
          sdkInitialized: false,
          activeProvider: 'yandex',
          bannerRequestsCount: 0,
          bannerLoadedCount: 0,
          bannerNoFillCount: 0,
          bannerFailedCount: 0,
          bannerImpressionsCount: 0,
          bannerClicksCount: 0,
          activeBannerAdsCount: 0,
          lastBannerLoadedAtMs: 0,
          requestedNativeSlotsCount: 0,
          activeNativeAdsCount: 0,
          nativeNoFillCount: 0,
          nativeFailedCount: 0,
          lastNativeLoadedAtMs: 0,
          sdkImpressionsCount: 0,
          sdkClicksCount: 0,
          interstitialReady: false,
          interstitialLoading: false,
          interstitialShowing: false,
          appOpenReady: false,
          appOpenLoading: false,
          appOpenShowing: false,
          rewardedReady: false,
          rewardedLoading: false,
          rewardedShowing: false,
          rewardedRequestsCount: 0,
          rewardedLoadedCount: 0,
          rewardedCompletedCount: 0,
          lastRewardedLoadedAtMs: 0,
          lastRewardedErrorCode: 0,
          lastRewardedErrorMessage: '',
          lastBridgeEvent: 'iOS Yandex Easy Monetization Ready'
        };

        function __nalxPostAd(action, payload) {
          try {
            window.webkit.messageHandlers.\(handlerName).postMessage(
              Object.assign({ action: action }, payload || {})
            );
          } catch (e) {}
        }

        window.OLXFreeAdMobBridge = {
          isAvailable: function() { return true; },
          isDebugBuild: function() { return \(debugLit); },
          getAppId: function() { return '\(appId)'; },
          getVersionName: function() { return '\(appVersion)'; },
          getVersionCode: function() { return parseInt('\(buildNumber)', 10) || 1; },
          getActiveAdProvider: function() { return window.__NALX_IOS_AD_STATE__.activeProvider || 'yandex'; },
          getYandexSdkVersion: function() { return '\(sdkVer)'; },
          getMobileAdsSdkVersion: function() { return '\(sdkVer)'; },
          isConsentReady: function() { return Boolean(window.__NALX_IOS_AD_STATE__.consentReady); },
          canRequestAds: function() { return Boolean(window.__NALX_IOS_AD_STATE__.canRequestAds); },
          isPrivacyOptionsRequired: function() { return false; },
          showPrivacyOptionsForm: function() {},
          isMobileAdsInitialized: function() { return Boolean(window.__NALX_IOS_AD_STATE__.sdkInitialized); },
          getLastBridgeEvent: function() { return window.__NALX_IOS_AD_STATE__.lastBridgeEvent || ''; },
          configureAdProviderRuntime: function(configJson) { __nalxPostAd('adConfigureProvider', { configJson: String(configJson || '{}') }); },
          setUserCountryCode: function() {},

          getAdaptiveBannerHeightCss: function(widthCss) {
            var w = Number(widthCss) || 360;
            return Math.max(50, Math.min(90, Math.round(w * 0.16)));
          },
          getActiveBannerAdsCount: function() { return window.__NALX_IOS_AD_STATE__.activeBannerAdsCount || 0; },
          getBannerRequestsCount: function() { return window.__NALX_IOS_AD_STATE__.bannerRequestsCount || 0; },
          getBannerLoadedCount: function() { return window.__NALX_IOS_AD_STATE__.bannerLoadedCount || 0; },
          getBannerNoFillCount: function() { return window.__NALX_IOS_AD_STATE__.bannerNoFillCount || 0; },
          getBannerFailedCount: function() { return window.__NALX_IOS_AD_STATE__.bannerFailedCount || 0; },
          getBannerImpressionsCount: function() { return window.__NALX_IOS_AD_STATE__.bannerImpressionsCount || 0; },
          getBannerClicksCount: function() { return window.__NALX_IOS_AD_STATE__.bannerClicksCount || 0; },
          getLastBannerLoadedAtMs: function() { return window.__NALX_IOS_AD_STATE__.lastBannerLoadedAtMs || 0; },
          requestBannerAdSlot: function(slotId, requestSeqStr, adUnitId, widthCss, viewportWidthCss, isDarkTheme) {
            __nalxPostAd('adRequestBanner', {
              slotId: String(slotId || ''),
              requestSeqStr: String(requestSeqStr || '0'),
              adUnitId: String(adUnitId || ''),
              widthCss: Number(widthCss) || 320,
              viewportWidthCss: Number(viewportWidthCss) || 390,
              isDarkTheme: Boolean(isDarkTheme)
            });
          },
          updateBannerAdSlotLayout: function(slotId, docLeftCss, docTopCss, widthCss, viewportWidthCss, safeTopCss, safeBottomCss, isDarkTheme, visible) {
            __nalxPostAd('adUpdateBannerLayout', {
              slotId: String(slotId || ''),
              docLeftCss: Number(docLeftCss) || 0,
              docTopCss: Number(docTopCss) || 0,
              widthCss: Number(widthCss) || 320,
              viewportWidthCss: Number(viewportWidthCss) || 390,
              safeTopCss: Number(safeTopCss) || 0,
              safeBottomCss: Number(safeBottomCss) || 0,
              isDarkTheme: Boolean(isDarkTheme),
              visible: Boolean(visible)
            });
          },
          setBannerAdSlotVisible: function(slotId, visible) {
            __nalxPostAd('adSetBannerVisible', { slotId: String(slotId || ''), visible: Boolean(visible) });
          },
          destroyBannerAd: function(slotId) {
            __nalxPostAd('adDestroyBanner', { slotId: String(slotId || '') });
          },
          destroyBannerAdSeq: function(slotId) {
            __nalxPostAd('adDestroyBanner', { slotId: String(slotId || '') });
          },

          getRequestedNativeSlotsCount: function() { return window.__NALX_IOS_AD_STATE__.requestedNativeSlotsCount || 0; },
          getActiveNativeAdsCount: function() { return window.__NALX_IOS_AD_STATE__.activeNativeAdsCount || 0; },
          getNativeNoFillCount: function() { return window.__NALX_IOS_AD_STATE__.nativeNoFillCount || 0; },
          getNativeFailedCount: function() { return window.__NALX_IOS_AD_STATE__.nativeFailedCount || 0; },
          getSdkImpressionsCount: function() { return window.__NALX_IOS_AD_STATE__.sdkImpressionsCount || 0; },
          getSdkClicksCount: function() { return window.__NALX_IOS_AD_STATE__.sdkClicksCount || 0; },
          getLastNativeLoadedAtMs: function() { return window.__NALX_IOS_AD_STATE__.lastNativeLoadedAtMs || 0; },
          requestNativeAdSlot: function(slotId, logicalKey, adUnitId, isDarkTheme) {
            __nalxPostAd('adRequestNative', {
              slotId: String(slotId || ''),
              logicalKey: String(logicalKey || ''),
              requestSeqStr: '0',
              adUnitId: String(adUnitId || ''),
              isDarkTheme: Boolean(isDarkTheme)
            });
          },
          requestNativeAdSlotSeq: function(slotId, logicalKey, requestSeqStr, adUnitId, isDarkTheme) {
            __nalxPostAd('adRequestNative', {
              slotId: String(slotId || ''),
              logicalKey: String(logicalKey || ''),
              requestSeqStr: String(requestSeqStr || '0'),
              adUnitId: String(adUnitId || ''),
              isDarkTheme: Boolean(isDarkTheme)
            });
          },
          updateNativeAdSlotLayout: function(slotId, docLeftCss, docTopCss, widthCss, viewportWidthCss, safeTopCss, safeBottomCss, isDarkTheme, visible) {
            __nalxPostAd('adUpdateNativeLayout', {
              slotId: String(slotId || ''),
              docLeftCss: Number(docLeftCss) || 0,
              docTopCss: Number(docTopCss) || 0,
              widthCss: Number(widthCss) || 340,
              viewportWidthCss: Number(viewportWidthCss) || 390,
              safeTopCss: Number(safeTopCss) || 0,
              safeBottomCss: Number(safeBottomCss) || 0,
              isDarkTheme: Boolean(isDarkTheme),
              visible: Boolean(visible)
            });
          },
          setNativeAdSlotVisible: function(slotId, visible) {
            __nalxPostAd('adSetNativeVisible', { slotId: String(slotId || ''), visible: Boolean(visible) });
          },
          destroyNativeAd: function(slotId) {
            __nalxPostAd('adDestroyNative', { slotId: String(slotId || '') });
          },
          destroyNativeAdSeq: function(slotId) {
            __nalxPostAd('adDestroyNative', { slotId: String(slotId || '') });
          },

          isInterstitialAdConfigured: function() { return true; },
          isInterstitialAdReady: function() { return Boolean(window.__NALX_IOS_AD_STATE__.interstitialReady); },
          isInterstitialAdLoading: function() { return Boolean(window.__NALX_IOS_AD_STATE__.interstitialLoading); },
          isInterstitialAdShowing: function() { return Boolean(window.__NALX_IOS_AD_STATE__.interstitialShowing); },
          preloadInterstitialAd: function(requestedUnitId) {
            __nalxPostAd('adPreloadInterstitial', { requestedUnitId: String(requestedUnitId || '') });
          },
          showInterstitialAd: function(placement, requestedUnitId) {
            var ready = Boolean(window.__NALX_IOS_AD_STATE__.interstitialReady);
            __nalxPostAd('adShowInterstitial', { placement: String(placement || ''), requestedUnitId: String(requestedUnitId || '') });
            return ready;
          },

          configureAppOpenAds: function(enabled, requestedUnitId, cooldownMinutes) {
            __nalxPostAd('adConfigureAppOpen', {
              enabled: Boolean(enabled),
              requestedUnitId: String(requestedUnitId || ''),
              cooldownMinutes: Number(cooldownMinutes) || 1
            });
          },
          setAppOpenRouteEligible: function(eligible) {
            __nalxPostAd('adSetAppOpenRouteEligible', { eligible: Boolean(eligible) });
          },
          isAppOpenAdConfigured: function() { return true; },
          isAppOpenAdReady: function() { return Boolean(window.__NALX_IOS_AD_STATE__.appOpenReady); },
          isAppOpenAdLoading: function() { return Boolean(window.__NALX_IOS_AD_STATE__.appOpenLoading); },
          isAppOpenAdShowing: function() { return Boolean(window.__NALX_IOS_AD_STATE__.appOpenShowing); },

          isRewardedAdConfigured: function() { return true; },
          isRewardedAdReady: function() { return Boolean(window.__NALX_IOS_AD_STATE__.rewardedReady); },
          isRewardedAdLoading: function() { return Boolean(window.__NALX_IOS_AD_STATE__.rewardedLoading); },
          isRewardedAdShowing: function() { return Boolean(window.__NALX_IOS_AD_STATE__.rewardedShowing); },
          getRewardedRequestsCount: function() { return window.__NALX_IOS_AD_STATE__.rewardedRequestsCount || 0; },
          getRewardedLoadedCount: function() { return window.__NALX_IOS_AD_STATE__.rewardedLoadedCount || 0; },
          getRewardedCompletedCount: function() { return window.__NALX_IOS_AD_STATE__.rewardedCompletedCount || 0; },
          getLastRewardedLoadedAtMs: function() { return window.__NALX_IOS_AD_STATE__.lastRewardedLoadedAtMs || 0; },
          getLastRewardedErrorCode: function() { return window.__NALX_IOS_AD_STATE__.lastRewardedErrorCode || 0; },
          getLastRewardedErrorMessage: function() { return window.__NALX_IOS_AD_STATE__.lastRewardedErrorMessage || ''; },
          preloadRewardedAd: function(requestedUnitId) {
            __nalxPostAd('adPreloadRewarded', { requestedUnitId: String(requestedUnitId || '') });
          },
          showRewardedAd: function(userId, customDataJson, requestedUnitId) {
            __nalxPostAd('adShowRewarded', {
              userId: String(userId || ''),
              customDataJson: String(customDataJson || '{}'),
              requestedUnitId: String(requestedUnitId || '')
            });
          }
        };
        """
    }

    func syncStateMirrorToWeb() {
        guard config.isAdsBridgeActive, let webView else { return }
        let state: [String: Any] = [
            "consentReady": consentReady,
            "canRequestAds": canRequestAdsFlag,
            "sdkInitialized": sdkInitialized,
            "activeProvider": activeProvider,
            "bannerRequestsCount": bannerRequestsCount,
            "bannerLoadedCount": bannerLoadedCount,
            "bannerNoFillCount": bannerNoFillCount,
            "bannerFailedCount": bannerFailedCount,
            "bannerImpressionsCount": bannerImpressionsCount,
            "bannerClicksCount": bannerClicksCount,
            "activeBannerAdsCount": bannerSlots.values.filter { $0.loaded }.count,
            "lastBannerLoadedAtMs": lastBannerLoadedAtMs,
            "requestedNativeSlotsCount": requestedNativeSlotsCount,
            "activeNativeAdsCount": nativeSlots.values.filter { $0.loaded }.count,
            "nativeNoFillCount": nativeNoFillCount,
            "nativeFailedCount": nativeFailedCount,
            "lastNativeLoadedAtMs": lastNativeLoadedAtMs,
            "sdkImpressionsCount": sdkImpressionsCount,
            "sdkClicksCount": sdkClicksCount,
            "interstitialReady": cachedInterstitial != nil,
            "interstitialLoading": isInterstitialLoading,
            "interstitialShowing": isInterstitialShowing,
            "appOpenReady": cachedAppOpen != nil,
            "appOpenLoading": isAppOpenLoading,
            "appOpenShowing": isAppOpenShowing,
            "rewardedReady": cachedRewarded != nil,
            "rewardedLoading": isRewardedLoading,
            "rewardedShowing": isRewardedShowing,
            "rewardedRequestsCount": rewardedRequestsCount,
            "rewardedLoadedCount": rewardedLoadedCount,
            "rewardedCompletedCount": rewardedCompletedCount,
            "lastRewardedLoadedAtMs": lastRewardedLoadedAtMs,
            "lastRewardedErrorCode": lastRewardedErrorCode,
            "lastRewardedErrorMessage": lastRewardedErrorMessage,
            "lastBridgeEvent": lastBridgeEvent,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: state),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__NALX_IOS_AD_STATE__ = Object.assign(window.__NALX_IOS_AD_STATE__ || {}, \(json));", completionHandler: nil)
    }

    func notifyConsentReadyToWeb() {
        syncStateMirrorToWeb()
        dispatchWebEvent("olxfree:admob-ump-ready", payload: [
            "finished": consentReady,
            "canRequestAds": canRequestAdsFlag,
        ])
    }

    private func dispatchWebEvent(_ name: String, payload: [String: Any]) {
        guard let webView,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.dispatchEvent(new CustomEvent('\(name)', { detail: \(json) }));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func dispatchBannerLoaded(slotId: String, heightCss: Int, widthCss: Int) {
        dispatchWebEvent("olxfree:admob-banner-loaded", payload: [
            "slotId": slotId,
            "heightCss": heightCss,
            "widthCss": widthCss,
            "network": "yandex",
            "adapterClassName": "YandexMobileAds.iOS",
            "isDebug": config.isDebugBuild,
        ])
    }

    private func dispatchBannerFailed(slotId: String, code: Int, message: String, noFill: Bool) {
        dispatchWebEvent("olxfree:admob-banner-failed", payload: [
            "slotId": slotId,
            "errorCode": code,
            "error": message,
            "noFill": noFill,
            "network": "yandex",
            "isDebug": config.isDebugBuild,
        ])
    }

    private func dispatchBannerSdkEvent(slotId: String, type: String, impId: String?) {
        var p: [String: Any] = [
            "slotId": slotId,
            "type": type,
            "network": "yandex",
            "adapterClassName": "YandexMobileAds.iOS",
            "isDebug": config.isDebugBuild,
        ]
        if let impId, !impId.isEmpty { p["impressionId"] = impId }
        dispatchWebEvent("olxfree:admob-banner-event", payload: p)
    }

    private func dispatchNativeLoaded(slotId: String, heightCss: Int, headline: String) {
        dispatchWebEvent("olxfree:admob-native-loaded", payload: [
            "slotId": slotId,
            "heightCss": heightCss,
            "headline": headline,
            "network": "yandex",
            "adFormat": "native",
            "adapterClassName": "YandexMobileAds.iOS",
            "isDebug": config.isDebugBuild,
        ])
    }

    private func dispatchNativeResized(slotId: String, heightCss: Int) {
        dispatchWebEvent("olxfree:admob-native-resized", payload: [
            "slotId": slotId,
            "heightCss": heightCss,
        ])
    }

    private func dispatchNativeFailed(slotId: String, code: Int, message: String, noFill: Bool) {
        dispatchWebEvent("olxfree:admob-native-failed", payload: [
            "slotId": slotId,
            "errorCode": code,
            "error": message,
            "noFill": noFill,
            "network": "yandex",
            "isDebug": config.isDebugBuild,
        ])
    }

    private func dispatchNativeSdkEvent(slotId: String, type: String, impId: String?) {
        var p: [String: Any] = [
            "slotId": slotId,
            "type": type,
            "network": "yandex",
            "adFormat": "native",
            "adapterClassName": "YandexMobileAds.iOS",
            "isDebug": config.isDebugBuild,
        ]
        if let impId, !impId.isEmpty { p["impressionId"] = impId }
        dispatchWebEvent("olxfree:admob-sdk-event", payload: p)
    }

    private func dispatchFullScreenEvent(_ name: String, unitId: String, impId: String, placement: String) {
        var p: [String: Any] = [
            "network": "yandex",
            "adUnitId": unitId,
            "placement": placement,
            "adapterClassName": "YandexMobileAds.iOS",
            "isDebug": config.isDebugBuild,
        ]
        if !impId.isEmpty { p["impressionId"] = impId }
        dispatchWebEvent(name, payload: p)
    }

    private func dispatchSimpleErrorEvent(_ name: String, unitId: String, code: Int, message: String) {
        dispatchWebEvent(name, payload: [
            "network": "yandex",
            "adUnitId": unitId,
            "errorCode": code,
            "error": message,
            "isDebug": config.isDebugBuild,
        ])
    }

    private func dispatchAppOpenFailed(unitId: String, placement: String, code: Int, message: String, noFill: Bool) {
        dispatchWebEvent("olxfree:appopen-failed", payload: [
            "network": "yandex",
            "adUnitId": unitId,
            "placement": placement,
            "errorCode": code,
            "error": message,
            "noFill": noFill,
            "isDebug": config.isDebugBuild,
        ])
    }

    private func dispatchRewardedFailed(unitId: String, code: Int, message: String, noFill: Bool) {
        dispatchWebEvent("olxfree:rewarded-failed", payload: [
            "network": "yandex",
            "adUnitId": unitId,
            "errorCode": code,
            "error": message,
            "noFill": noFill,
            "isDebug": config.isDebugBuild,
        ])
    }
}

// MARK: - InterstitialAdDelegate

extension YandexIosAdsManager: InterstitialAdDelegate {
    nonisolated func interstitialAdDidShow(_ interstitialAd: InterstitialAd) {
        Task { @MainActor [weak self] in
            self?.syncStateMirrorToWeb()
        }
    }

    nonisolated func interstitialAdDidDismiss(_ interstitialAd: InterstitialAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isInterstitialShowing = false
            self.lastInterstitialShownMs = self.nowMs()
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent(
                "olxfree:interstitial-dismissed",
                unitId: self.interstitialActiveUnitId,
                impId: self.interstitialActiveImpId,
                placement: self.interstitialActivePlacement
            )
            self.preloadInterstitialAd(requestedUnitId: "")
        }
    }

    nonisolated func interstitialAdDidClick(_ interstitialAd: InterstitialAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sdkClicksCount += 1
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent(
                "olxfree:interstitial-click",
                unitId: self.interstitialActiveUnitId,
                impId: self.interstitialActiveImpId,
                placement: self.interstitialActivePlacement
            )
        }
    }

    nonisolated func interstitialAd(_ interstitialAd: InterstitialAd, didTrackImpression impressionData: ImpressionData?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sdkImpressionsCount += 1
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent(
                "olxfree:interstitial-impression",
                unitId: self.interstitialActiveUnitId,
                impId: self.interstitialActiveImpId,
                placement: self.interstitialActivePlacement
            )
        }
    }

    nonisolated func interstitialAd(_ interstitialAd: InterstitialAd, didFailToShow error: Error) {
        let nsErr = error as NSError
        let desc = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isInterstitialShowing = false
            self.syncStateMirrorToWeb()
            self.dispatchSimpleErrorEvent(
                "olxfree:interstitial-failed",
                unitId: self.interstitialActiveUnitId,
                code: nsErr.code,
                message: desc
            )
        }
    }
}

// MARK: - AppOpenAdDelegate

extension YandexIosAdsManager: AppOpenAdDelegate {
    nonisolated func appOpenAdDidShow(_ appOpenAd: AppOpenAd) {
        Task { @MainActor [weak self] in
            self?.syncStateMirrorToWeb()
        }
    }

    nonisolated func appOpenAdDidDismiss(_ appOpenAd: AppOpenAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isAppOpenShowing = false
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent(
                "olxfree:appopen-dismissed",
                unitId: self.appOpenActiveUnitId,
                impId: self.appOpenActiveImpId,
                placement: self.appOpenActivePlacement
            )
            self.preloadAppOpenAd()
        }
    }

    nonisolated func appOpenAd(_ appOpenAd: AppOpenAd, didFailToShow error: Error) {
        let nsErr = error as NSError
        let desc = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isAppOpenShowing = false
            self.syncStateMirrorToWeb()
            self.dispatchAppOpenFailed(
                unitId: self.appOpenActiveUnitId,
                placement: self.appOpenActivePlacement,
                code: nsErr.code,
                message: desc,
                noFill: false
            )
        }
    }

    nonisolated func appOpenAdDidClick(_ appOpenAd: AppOpenAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sdkClicksCount += 1
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent(
                "olxfree:appopen-click",
                unitId: self.appOpenActiveUnitId,
                impId: self.appOpenActiveImpId,
                placement: self.appOpenActivePlacement
            )
        }
    }

    nonisolated func appOpenAd(_ appOpenAd: AppOpenAd, didTrackImpression impressionData: ImpressionData?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sdkImpressionsCount += 1
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent(
                "olxfree:appopen-impression",
                unitId: self.appOpenActiveUnitId,
                impId: self.appOpenActiveImpId,
                placement: self.appOpenActivePlacement
            )
        }
    }
}

// MARK: - RewardedAdDelegate

extension YandexIosAdsManager: RewardedAdDelegate {
    nonisolated func rewardedAdDidShow(_ rewardedAd: RewardedAd) {
        Task { @MainActor [weak self] in
            self?.syncStateMirrorToWeb()
        }
    }

    nonisolated func rewardedAd(_ rewardedAd: RewardedAd, didReward reward: Reward) {
        let amount = reward.amount
        let type = reward.type
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.rewardedEarnedFlag = true
            self.rewardedCompletedCount += 1
            self.syncStateMirrorToWeb()
            self.dispatchWebEvent("olxfree:rewarded-earned-client", payload: [
                "network": "yandex",
                "adUnitId": self.rewardedActiveUnitId,
                "impressionId": self.rewardedActiveImpId,
                "rewardAmount": amount,
                "rewardType": type.isEmpty ? "Reward" : type,
                "isDebug": self.config.isDebugBuild,
            ])
        }
    }

    nonisolated func rewardedAdDidDismiss(_ rewardedAd: RewardedAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isRewardedShowing = false
            self.syncStateMirrorToWeb()
            self.dispatchWebEvent("olxfree:rewarded-dismissed", payload: [
                "network": "yandex",
                "adUnitId": self.rewardedActiveUnitId,
                "impressionId": self.rewardedActiveImpId,
                "completedClientCallback": self.rewardedEarnedFlag,
                "isDebug": self.config.isDebugBuild,
            ])
            self.preloadRewardedAd(requestedUnitId: "")
        }
    }

    nonisolated func rewardedAdDidClick(_ rewardedAd: RewardedAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sdkClicksCount += 1
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent(
                "olxfree:rewarded-clicked",
                unitId: self.rewardedActiveUnitId,
                impId: self.rewardedActiveImpId,
                placement: "member_rewards_wallet"
            )
        }
    }

    nonisolated func rewardedAd(_ rewardedAd: RewardedAd, didTrackImpression impressionData: ImpressionData?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sdkImpressionsCount += 1
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent(
                "olxfree:rewarded-impression",
                unitId: self.rewardedActiveUnitId,
                impId: self.rewardedActiveImpId,
                placement: "member_rewards_wallet"
            )
        }
    }

    nonisolated func rewardedAd(_ rewardedAd: RewardedAd, didFailToShow error: Error) {
        let nsErr = error as NSError
        let desc = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isRewardedShowing = false
            self.syncStateMirrorToWeb()
            self.dispatchRewardedFailed(
                unitId: self.rewardedActiveUnitId,
                code: nsErr.code,
                message: desc,
                noFill: false
            )
        }
    }
}
