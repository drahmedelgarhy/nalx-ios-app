import AppTrackingTransparency
import FBAudienceNetwork
import Foundation
import GoogleMobileAds
import UIKit
import WebKit
@preconcurrency import YandexMobileAds

/// Primary Native iOS Google AdMob Mediation Manager (`GoogleMobileAds 13.13.0`) for NALX (`app.nalx.ios`).
///
/// Orchestrates all 5 iOS formats through verified AdMob App ID `ca-app-pub-6585513721433011~4412826523`:
/// 1. App Open (`4820020631`) — Cold Start + Warm Resume + Yandex App Open (`R-M-20638090-5`) fallback
/// 2. Adaptive Banner (`9166459750`) — `currentOrientationAnchoredAdaptiveBanner` + safe viewport clipping
/// 3. Native In-Feed (`7853378085`) — RTL `NalxAdMobNativeAdCardView`
/// 4. Interstitial (`4628448943`) — 60s cooldown, max 4/session
/// 5. Rewarded Video (`4240456194`) — Official Google SSV `ServerSideVerificationOptions`
///
/// Mediates:
/// - Unity Ads (`UnityAdapterTarget 4.22.000` — Bidding)
/// - Meta Audience Network (`MetaAdapterTarget 6.22.100` / `FBAudienceNetwork 6.22.1` — Bidding)
/// - Yandex Mobile Ads (`8.8.0` via `NALXYandex*CustomEvent` — Waterfall)
@MainActor
final class AdMobIosAdsManager: NSObject {

    // MARK: - Banner Slot Holder

    private final class BannerSlotHolder: NSObject, BannerViewDelegate {
        let slotId: String
        let requestSeq: String
        let unitId: String
        let containerView: UIView
        let bannerView: BannerView
        var isDarkTheme: Bool
        var widthCss: CGFloat
        var heightCss: CGFloat
        var loaded = false
        var loadedNetwork = "admob"
        var loadedAdapterClass = ""
        weak var owner: AdMobIosAdsManager?

        init(
            slotId: String,
            requestSeq: String,
            unitId: String,
            widthCss: CGFloat,
            isDarkTheme: Bool,
            rootViewController: UIViewController?,
            owner: AdMobIosAdsManager
        ) {
            self.slotId = slotId
            self.requestSeq = requestSeq
            self.unitId = unitId
            self.widthCss = max(280, widthCss)
            self.isDarkTheme = isDarkTheme
            self.owner = owner

            let adSize = currentOrientationAnchoredAdaptiveBanner(width: self.widthCss)
            self.heightCss = max(50, min(110, ceil(adSize.size.height)))
            self.bannerView = BannerView(adSize: adSize)
            self.containerView = UIView(frame: .zero)
            super.init()

            containerView.backgroundColor = .clear
            containerView.clipsToBounds = true
            containerView.isHidden = true

            bannerView.adUnitID = unitId
            bannerView.rootViewController = rootViewController
            bannerView.delegate = self
            bannerView.translatesAutoresizingMaskIntoConstraints = false
            containerView.addSubview(bannerView)
            NSLayoutConstraint.activate([
                bannerView.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
                bannerView.topAnchor.constraint(equalTo: containerView.topAnchor),
            ])
        }

        func load() {
            bannerView.load(Request())
        }

        func tearDown() {
            bannerView.delegate = nil
            bannerView.removeFromSuperview()
            containerView.removeFromSuperview()
        }

        nonisolated func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                self.loaded = true
                let ri = bannerView.responseInfo
                self.loadedNetwork = AdMobIosAdsManager.classifyAdapterNetwork(ri)
                self.loadedAdapterClass = ri?.loadedAdNetworkResponseInfo?.adNetworkClassName ?? ""
                let measuredH = bannerView.adSize.size.height
                if measuredH >= 50 && measuredH <= 140 {
                    self.heightCss = ceil(measuredH)
                }
                owner.bannerLoadedCount += 1
                owner.lastBannerLoadedAtMs = owner.nowMs()
                owner.syncStateMirrorToWeb()
                owner.dispatchBannerLoaded(
                    slotId: self.slotId,
                    heightCss: Int(self.heightCss),
                    widthCss: Int(self.widthCss),
                    network: self.loadedNetwork,
                    adapterClassName: self.loadedAdapterClass
                )
            }
        }

        nonisolated func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            let nsErr = error as NSError
            let desc = error.localizedDescription
            let noFill = desc.lowercased().contains("no fill") || nsErr.code == 1 || nsErr.code == 9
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

        nonisolated func bannerViewDidRecordImpression(_ bannerView: BannerView) {
            let impId = UUID().uuidString
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                owner.bannerImpressionsCount += 1
                owner.sdkImpressionsCount += 1
                owner.syncStateMirrorToWeb()
                owner.dispatchBannerSdkEvent(
                    slotId: self.slotId,
                    type: "impression",
                    impId: impId,
                    network: self.loadedNetwork,
                    adapterClassName: self.loadedAdapterClass
                )
            }
        }

        nonisolated func bannerViewDidRecordClick(_ bannerView: BannerView) {
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                owner.bannerClicksCount += 1
                owner.sdkClicksCount += 1
                owner.syncStateMirrorToWeb()
                owner.dispatchBannerSdkEvent(
                    slotId: self.slotId,
                    type: "click",
                    impId: nil,
                    network: self.loadedNetwork,
                    adapterClassName: self.loadedAdapterClass
                )
            }
        }
    }

    // MARK: - Native Slot Holder

    private final class NativeSlotHolder: NSObject, NativeAdLoaderDelegate, GoogleMobileAds.NativeAdDelegate {
        let slotId: String
        let logicalKey: String
        let requestSeq: String
        let unitId: String
        let adLoader: AdLoader
        let containerView = UIView(frame: .zero)
        let cardView = NalxAdMobNativeAdCardView(frame: .zero)
        var nativeAd: GoogleMobileAds.NativeAd?
        var isDarkTheme: Bool
        var widthCss: CGFloat = 340
        var heightCss: CGFloat = 240
        var loaded = false
        var loadedNetwork = "admob"
        var loadedAdapterClass = ""
        weak var owner: AdMobIosAdsManager?

        init(
            slotId: String,
            logicalKey: String,
            requestSeq: String,
            unitId: String,
            isDarkTheme: Bool,
            rootViewController: UIViewController?,
            owner: AdMobIosAdsManager
        ) {
            self.slotId = slotId
            self.logicalKey = logicalKey
            self.requestSeq = requestSeq
            self.unitId = unitId
            self.isDarkTheme = isDarkTheme
            self.owner = owner

            let choicesOpt = NativeAdViewAdOptions()
            choicesOpt.preferredAdChoicesPosition = .topLeftCorner
            self.adLoader = AdLoader(
                adUnitID: unitId,
                rootViewController: rootViewController,
                adTypes: [.native],
                options: [choicesOpt]
            )
            super.init()

            adLoader.delegate = self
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
            adLoader.load(Request())
        }

        func tearDown() {
            adLoader.delegate = nil
            nativeAd?.delegate = nil
            nativeAd = nil
            cardView.removeFromSuperview()
            containerView.removeFromSuperview()
        }

        nonisolated func adLoader(_ adLoader: AdLoader, didReceive nativeAd: GoogleMobileAds.NativeAd) {
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                guard owner.nativeSlots[self.slotId] === self else { return }
                self.nativeAd = nativeAd
                nativeAd.delegate = self
                let ri = nativeAd.responseInfo
                self.loadedNetwork = AdMobIosAdsManager.classifyAdapterNetwork(ri)
                self.loadedAdapterClass = ri.loadedAdNetworkResponseInfo?.adNetworkClassName ?? ""

                self.cardView.populate(with: nativeAd, isDark: self.isDarkTheme)
                self.loaded = true
                self.heightCss = self.cardView.measureFittedHeight(forWidth: self.widthCss)
                owner.lastNativeLoadedAtMs = owner.nowMs()
                owner.syncStateMirrorToWeb()
                owner.dispatchNativeLoaded(
                    slotId: self.slotId,
                    heightCss: Int(self.heightCss),
                    headline: nativeAd.headline ?? "Sponsored",
                    network: self.loadedNetwork,
                    adapterClassName: self.loadedAdapterClass
                )
            }
        }

        nonisolated func adLoader(_ adLoader: AdLoader, didFailToReceiveAdWithError error: Error) {
            let nsErr = error as NSError
            let desc = error.localizedDescription
            let noFill = desc.lowercased().contains("no fill") || nsErr.code == 1 || nsErr.code == 9
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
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

        nonisolated func nativeAdDidRecordImpression(_ nativeAd: GoogleMobileAds.NativeAd) {
            let impId = UUID().uuidString
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                owner.sdkImpressionsCount += 1
                owner.syncStateMirrorToWeb()
                owner.dispatchNativeSdkEvent(
                    slotId: self.slotId,
                    type: "impression",
                    impId: impId,
                    network: self.loadedNetwork,
                    adapterClassName: self.loadedAdapterClass
                )
            }
        }

        nonisolated func nativeAdDidRecordClick(_ nativeAd: GoogleMobileAds.NativeAd) {
            Task { @MainActor [weak self] in
                guard let self, let owner = self.owner else { return }
                owner.sdkClicksCount += 1
                owner.syncStateMirrorToWeb()
                owner.dispatchNativeSdkEvent(
                    slotId: self.slotId,
                    type: "click",
                    impId: nil,
                    network: self.loadedNetwork,
                    adapterClassName: self.loadedAdapterClass
                )
            }
        }
    }

    // MARK: - Dependencies & State

    let config: AdMobIosAdConfig
    private weak var hostViewController: UIViewController?
    private weak var webView: WKWebView?

    private var consentReady = false
    private var canRequestAdsFlag = false
    private var sdkInitialized = false
    private var activeProvider = "admob"
    private var lastBridgeEvent = "iOS Google AdMob Mediation (Unity + Meta + Yandex) Standby"

    private var bannerSlots: [String: BannerSlotHolder] = [:]
    private var nativeSlots: [String: NativeSlotHolder] = [:]

    // App Open state (AdMob primary + Yandex App Open fallback)
    private var cachedAppOpen: GoogleMobileAds.AppOpenAd?
    private var appOpenLoadedAtMs: Int64 = 0
    private var isAppOpenLoading = false
    private var isAppOpenShowing = false
    private var appOpenEnabled = true
    private var appOpenRouteEligible = true
    private var appOpenCooldownMinutes = 1
    private var appOpenActiveUnitId = ""
    private var appOpenActivePlacement = "cold_start"
    private var appOpenActiveImpId = ""
    private var appOpenActiveNetwork = "admob"
    private var appOpenActiveAdapterClass = ""
    private var hasEnteredBackgroundAtMs: Int64 = 0
    private var pendingWarmResumeAppOpen = false
    private var hasCompletedInitialColdStart = false
    private var suppressNextAppOpenArmedAtMs: Int64 = 0

    // Yandex direct App Open fallback when AdMob returns No Fill
    private let yandexFallbackAppOpenLoader = YandexMobileAds.AppOpenAdLoader()
    private var yandexFallbackAppOpenAd: YandexMobileAds.AppOpenAd?
    private var isYandexFallbackAppOpenLoading = false

    // Interstitial state
    private var cachedInterstitial: GoogleMobileAds.InterstitialAd?
    private var isInterstitialLoading = false
    private var isInterstitialShowing = false
    private var interstitialActiveUnitId = ""
    private var interstitialActivePlacement = ""
    private var interstitialActiveImpId = ""
    private var interstitialActiveNetwork = "admob"
    private var interstitialActiveAdapterClass = ""
    private var lastInterstitialShownMs: Int64 = 0
    private var interstitialCooldownSeconds = 60
    private var interstitialMaxPerSession = 4
    private var interstitialShownCountSession = 0

    // Rewarded state (Google SSV ready)
    private var cachedRewarded: GoogleMobileAds.RewardedAd?
    private var isRewardedLoading = false
    private var isRewardedShowing = false
    private var rewardedActiveUnitId = ""
    private var rewardedActiveImpId = ""
    private var rewardedActiveNetwork = "admob"
    private var rewardedActiveAdapterClass = ""
    private var rewardedEarnedFlag = false
    private var pendingRewardedShowAfterLoad = false
    private var pendingRewardedUserId = ""
    private var pendingRewardedCustomData = ""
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

    private static let lastAppOpenShownPrefKey = "nalx_ios_admob_last_app_open_ms"
    private static let appOpenMaxAgeMs: Int64 = 4 * 60 * 60 * 1000
    private static let minBackgroundDwellMs: Int64 = 2_500
    private static let suppressAppOpenTtlMs: Int64 = 20_000

    init(config: AdMobIosAdConfig = .loadFromBundle()) {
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

    func startConsentAndSdkBootstrap() {
        if ProcessInfo.processInfo.arguments.contains("-NALXDisableSystemPrompts") {
            return
        }
        guard config.isAdsBridgeActive else {
            lastBridgeEvent = "iOS AdMob Standby (awaiting verified iOS unit IDs)"
            return
        }
        guard !consentReady else {
            notifyConsentReadyToWeb()
            return
        }

        // Apple App Store Guideline 5.1.2: request ATT strictly when UI is active
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.requestTrackingAuthorizationIfNeeded { [weak self] trackingAuthorized in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    YandexAds.setUserConsent(trackingAuthorized)
                    FBAdSettings.setAdvertiserTrackingEnabled(trackingAuthorized)
                    FBAdSettings.setDataProcessingOptions(["LDU"], country: 0, state: 0)
                    async let yandexInit: Void = YandexAds.initializeSDK()
                    async let admobInit = MobileAds.shared.start()
                    _ = await (yandexInit, admobInit)
                    self.sdkInitialized = true
                    self.consentReady = true
                    self.canRequestAdsFlag = true
                    self.lastBridgeEvent = "Google AdMob Mediation iOS \(AdMobIosAdConfig.gmaSdkVersion) (Unity + Meta + Yandex) Ready"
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
        for (_, holder) in bannerSlots { holder.tearDown() }
        bannerSlots.removeAll()
        for (_, holder) in nativeSlots { holder.tearDown() }
        nativeSlots.removeAll()
        syncStateMirrorToWeb()
    }

    static func classifyAdapterNetwork(_ info: ResponseInfo?) -> String {
        let cls = (info?.loadedAdNetworkResponseInfo?.adNetworkClassName ?? "").lowercased()
        if cls.contains("unity") { return "unity" }
        if cls.contains("facebook") || cls.contains("meta") || cls.contains("audiencenetwork") { return "meta" }
        if cls.contains("yandex") { return "yandex" }
        return "admob"
    }

    func handleWebMessage(action: String, body: [String: Any]) {
        guard config.isAdsBridgeActive else { return }

        switch action {
        case "adConfigureProvider":
            if let json = body["configJson"] as? String {
                configureAdProviderRuntime(configJson: json)
            }

        case "adRequestBanner":
            requestBannerAdSlot(
                slotId: (body["slotId"] as? String) ?? "",
                requestSeq: (body["requestSeqStr"] as? String) ?? "0",
                requestedUnitId: (body["adUnitId"] as? String) ?? "",
                widthCss: CGFloat((body["widthCss"] as? Double) ?? 320),
                isDarkTheme: (body["isDarkTheme"] as? Bool) ?? false
            )

        case "adUpdateBannerLayout":
            updateBannerAdSlotLayout(
                slotId: (body["slotId"] as? String) ?? "",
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
            requestNativeAdSlot(
                slotId: (body["slotId"] as? String) ?? "",
                logicalKey: (body["logicalKey"] as? String) ?? "",
                requestSeq: (body["requestSeqStr"] as? String) ?? "0",
                requestedUnitId: (body["adUnitId"] as? String) ?? "",
                isDarkTheme: (body["isDarkTheme"] as? Bool) ?? false
            )

        case "adUpdateNativeLayout":
            updateNativeAdSlotLayout(
                slotId: (body["slotId"] as? String) ?? "",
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
            preloadInterstitialAd(requestedUnitId: (body["requestedUnitId"] as? String) ?? "")

        case "adShowInterstitial":
            showInterstitialAd(
                placement: (body["placement"] as? String) ?? "natural_transition",
                requestedUnitId: (body["requestedUnitId"] as? String) ?? ""
            )

        case "adConfigureAppOpen":
            appOpenEnabled = (body["enabled"] as? Bool) ?? true
            let cd = (body["cooldownMinutes"] as? Int) ?? 1
            appOpenCooldownMinutes = max(1, min(1440, cd))
            if appOpenEnabled && sdkInitialized {
                if isCachedAppOpenFresh() && !hasCompletedInitialColdStart {
                    hasCompletedInitialColdStart = true
                    tryShowAppOpen(placement: "cold_start")
                } else if cachedAppOpen == nil && !isAppOpenLoading {
                    preloadAppOpenAd()
                }
            }
            syncStateMirrorToWeb()

        case "adSetAppOpenRouteEligible":
            appOpenRouteEligible = (body["eligible"] as? Bool) ?? true

        case "adPreloadRewarded":
            preloadRewardedAd(requestedUnitId: (body["requestedUnitId"] as? String) ?? "")

        case "adShowRewarded":
            showRewardedAd(
                userId: (body["userId"] as? String) ?? "",
                customDataJson: (body["customDataJson"] as? String) ?? "",
                requestedUnitId: (body["requestedUnitId"] as? String) ?? ""
            )

        default:
            break
        }
    }

    private func configureAdProviderRuntime(configJson: String) {
        guard let data = configJson.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        if let provider = (json["activeProvider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !provider.isEmpty {
            activeProvider = provider == "none" ? "none" : "admob"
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
            dispatchBannerFailed(slotId: slotId, code: -1, message: "AdMob iOS banner unavailable", noFill: false)
            return
        }
        bannerSlots.removeValue(forKey: slotId)?.tearDown()
        let holder = BannerSlotHolder(
            slotId: slotId,
            requestSeq: requestSeq,
            unitId: unitId,
            widthCss: widthCss,
            isDarkTheme: isDarkTheme,
            rootViewController: hostViewController,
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
        holder.containerView.frame = CGRect(x: docLeftCss, y: docTopCss, width: w, height: holder.heightCss)
        holder.containerView.isHidden = !(visible && holder.loaded && activeProvider != "none")
        applyViewportSafeMask(to: holder.containerView, webView: webView, safeTopCss: safeTopCss, safeBottomCss: safeBottomCss)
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
            dispatchNativeFailed(slotId: slotId, code: -1, message: "AdMob iOS native unavailable", noFill: false)
            return
        }
        nativeSlots.removeValue(forKey: slotId)?.tearDown()
        let holder = NativeSlotHolder(
            slotId: slotId,
            logicalKey: logicalKey,
            requestSeq: requestSeq,
            unitId: unitId,
            isDarkTheme: isDarkTheme,
            rootViewController: hostViewController,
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
        holder.containerView.isHidden = !(visible && holder.loaded && activeProvider != "none")
        applyViewportSafeMask(to: holder.containerView, webView: webView, safeTopCss: safeTopCss, safeBottomCss: safeBottomCss)
    }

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

    // MARK: - 3. App Open Ads (Cold Start + Warm Resume + Yandex Fallback)

    private func preloadFullscreenAdsOnBoot() {
        if appOpenEnabled {
            preloadAppOpenAd()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
            self?.preloadInterstitialAd(requestedUnitId: "")
        }
    }

    private func isCachedAppOpenFresh() -> Bool {
        guard cachedAppOpen != nil else { return false }
        return (nowMs() - appOpenLoadedAtMs) < Self.appOpenMaxAgeMs
    }

    private func preloadAppOpenAd() {
        guard activeProvider != "none", appOpenEnabled, sdkInitialized, consentReady, canRequestAdsFlag,
              !isCachedAppOpenFresh(), !isAppOpenLoading,
              let unitId = config.resolveUnitId(for: .appOpen) else {
            return
        }
        isAppOpenLoading = true
        appOpenActiveUnitId = unitId
        syncStateMirrorToWeb()
        dispatchFullScreenEvent("olxfree:appopen-request", unitId: unitId, impId: "", placement: "preload", network: "admob", adapterClassName: "")

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ad = try await GoogleMobileAds.AppOpenAd.load(with: unitId, request: Request())
                self.isAppOpenLoading = false
                self.cachedAppOpen = ad
                self.appOpenLoadedAtMs = self.nowMs()
                ad.fullScreenContentDelegate = self
                let net = Self.classifyAdapterNetwork(ad.responseInfo)
                let cls = ad.responseInfo.loadedAdNetworkResponseInfo?.adNetworkClassName ?? ""
                self.appOpenActiveNetwork = net
                self.appOpenActiveAdapterClass = cls
                self.syncStateMirrorToWeb()
                self.dispatchFullScreenEvent("olxfree:appopen-loaded", unitId: unitId, impId: "", placement: "preload", network: net, adapterClassName: cls)
                if !self.hasCompletedInitialColdStart {
                    self.hasCompletedInitialColdStart = true
                    self.tryShowAppOpen(placement: "cold_start")
                }
            } catch {
                self.isAppOpenLoading = false
                self.cachedAppOpen = nil
                let nsErr = error as NSError
                let desc = error.localizedDescription
                let noFill = desc.lowercased().contains("no fill") || nsErr.code == 1 || nsErr.code == 9
                self.syncStateMirrorToWeb()
                self.dispatchAppOpenFailed(unitId: unitId, placement: "preload", code: nsErr.code, message: desc, noFill: noFill)
                // Direct Yandex App Open fallback on Cold Start No Fill
                if !self.hasCompletedInitialColdStart {
                    self.hasCompletedInitialColdStart = true
                    self.tryYandexFallbackAppOpen(placement: "cold_start")
                }
            }
        }
    }

    private func tryShowAppOpen(placement: String) {
        guard activeProvider != "none", appOpenEnabled, appOpenRouteEligible,
              !isAppOpenShowing, !isInterstitialShowing, !isRewardedShowing,
              UIApplication.shared.applicationState == .active,
              let hostVC = topPresentingViewController() else {
            return
        }
        if consumeSuppressNextAppOpenIfFresh() { return }
        let lastShown = Int64(UserDefaults.standard.double(forKey: Self.lastAppOpenShownPrefKey))
        let cooldownMs = Int64(appOpenCooldownMinutes) * 60_000
        if placement != "cold_start", lastShown > 0 && (nowMs() - lastShown) < cooldownMs { return }

        guard isCachedAppOpenFresh(), let ad = cachedAppOpen else {
            preloadAppOpenAd()
            if placement == "warm_resume" {
                tryYandexFallbackAppOpen(placement: placement)
            }
            return
        }
        cachedAppOpen = nil
        isAppOpenShowing = true
        appOpenActivePlacement = placement
        appOpenActiveImpId = UUID().uuidString
        syncStateMirrorToWeb()
        ad.present(from: hostVC)
    }

    private func tryYandexFallbackAppOpen(placement: String) {
        guard activeProvider != "none", appOpenEnabled, appOpenRouteEligible,
              !isAppOpenShowing, !isInterstitialShowing, !isRewardedShowing,
              !isYandexFallbackAppOpenLoading else { return }
        let fallbackUnit = config.isDebugBuild ? "demo-appopenad-yandex" : config.yandexFallbackAppOpenUnitId
        guard !fallbackUnit.isEmpty else { return }
        isYandexFallbackAppOpenLoading = true
        dispatchFullScreenEvent(
            "olxfree:appopen-request",
            unitId: fallbackUnit,
            impId: "",
            placement: placement,
            network: "yandex",
            adapterClassName: "YandexMobileAds.Fallback"
        )
        yandexFallbackAppOpenLoader.loadAd(with: YandexMobileAds.AdRequest(adUnitID: fallbackUnit)) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isYandexFallbackAppOpenLoading = false
                switch result {
                case .success(let yAd):
                    self.dispatchFullScreenEvent(
                        "olxfree:appopen-loaded",
                        unitId: fallbackUnit,
                        impId: "",
                        placement: placement,
                        network: "yandex",
                        adapterClassName: "YandexMobileAds.Fallback"
                    )
                    guard !self.isAppOpenShowing, !self.isInterstitialShowing, !self.isRewardedShowing,
                          UIApplication.shared.applicationState == .active,
                          self.appOpenRouteEligible,
                          let hostVC = self.topPresentingViewController() else {
                        return
                    }
                    self.yandexFallbackAppOpenAd = yAd
                    yAd.delegate = self
                    self.isAppOpenShowing = true
                    self.appOpenActivePlacement = placement
                    self.appOpenActiveUnitId = fallbackUnit
                    self.appOpenActiveNetwork = "yandex"
                    self.appOpenActiveAdapterClass = "YandexMobileAds.Fallback"
                    self.appOpenActiveImpId = UUID().uuidString
                    self.syncStateMirrorToWeb()
                    yAd.show(from: hostVC)
                case .failure(let error):
                    let nsErr = error as NSError
                    let desc = error.localizedDescription
                    let noFill = desc.lowercased().contains("no fill") || nsErr.code == 3 || nsErr.code == 4
                    self.dispatchWebEvent("olxfree:appopen-failed", payload: [
                        "network": "yandex",
                        "adUnitId": fallbackUnit,
                        "placement": placement,
                        "errorCode": nsErr.code,
                        "error": desc,
                        "noFill": noFill,
                        "isDebug": self.config.isDebugBuild,
                    ])
                }
            }
        }
    }

    // MARK: - 4. Interstitial Ads

    private func preloadInterstitialAd(requestedUnitId: String) {
        guard activeProvider != "none", sdkInitialized, consentReady, canRequestAdsFlag,
              cachedInterstitial == nil, !isInterstitialLoading,
              let unitId = config.resolveUnitId(for: .interstitial, remoteOverride: requestedUnitId) else {
            return
        }
        isInterstitialLoading = true
        interstitialActiveUnitId = unitId
        syncStateMirrorToWeb()
        dispatchFullScreenEvent("olxfree:interstitial-request", unitId: unitId, impId: "", placement: "natural_transition_preload", network: "admob", adapterClassName: "")

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ad = try await GoogleMobileAds.InterstitialAd.load(with: unitId, request: Request())
                self.isInterstitialLoading = false
                self.cachedInterstitial = ad
                ad.fullScreenContentDelegate = self
                let net = Self.classifyAdapterNetwork(ad.responseInfo)
                let cls = ad.responseInfo.loadedAdNetworkResponseInfo?.adNetworkClassName ?? ""
                self.interstitialActiveNetwork = net
                self.interstitialActiveAdapterClass = cls
                self.syncStateMirrorToWeb()
                self.dispatchFullScreenEvent("olxfree:interstitial-loaded", unitId: unitId, impId: "", placement: "natural_transition_preload", network: net, adapterClassName: cls)
            } catch {
                self.isInterstitialLoading = false
                self.cachedInterstitial = nil
                let nsErr = error as NSError
                self.syncStateMirrorToWeb()
                self.dispatchSimpleErrorEvent("olxfree:interstitial-failed", unitId: unitId, code: nsErr.code, message: error.localizedDescription)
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
        guard lastInterstitialShownMs == 0 || elapsedSec >= Int64(interstitialCooldownSeconds) else { return }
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
        ad.present(from: hostVC)
    }

    // MARK: - 5. Rewarded Video Ads (Google SSV Ready)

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
        dispatchFullScreenEvent("olxfree:rewarded-request", unitId: unitId, impId: "", placement: "member_rewards_wallet", network: "admob", adapterClassName: "")

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ad = try await GoogleMobileAds.RewardedAd.load(with: unitId, request: Request())
                self.isRewardedLoading = false
                self.cachedRewarded = ad
                ad.fullScreenContentDelegate = self
                let net = Self.classifyAdapterNetwork(ad.responseInfo)
                let cls = ad.responseInfo.loadedAdNetworkResponseInfo?.adNetworkClassName ?? ""
                self.rewardedActiveNetwork = net
                self.rewardedActiveAdapterClass = cls
                self.rewardedLoadedCount += 1
                self.lastRewardedLoadedAtMs = self.nowMs()
                self.lastRewardedErrorCode = 0
                self.lastRewardedErrorMessage = ""
                self.syncStateMirrorToWeb()
                self.dispatchFullScreenEvent("olxfree:rewarded-loaded", unitId: unitId, impId: "", placement: "member_rewards_wallet", network: net, adapterClassName: cls)
                if self.pendingRewardedShowAfterLoad {
                    self.pendingRewardedShowAfterLoad = false
                    self.showRewardedAd(
                        userId: self.pendingRewardedUserId,
                        customDataJson: self.pendingRewardedCustomData,
                        requestedUnitId: unitId
                    )
                }
            } catch {
                self.isRewardedLoading = false
                self.cachedRewarded = nil
                self.pendingRewardedShowAfterLoad = false
                let nsErr = error as NSError
                let desc = error.localizedDescription
                let noFill = desc.lowercased().contains("no fill") || nsErr.code == 1 || nsErr.code == 9
                self.lastRewardedErrorCode = nsErr.code
                self.lastRewardedErrorMessage = desc
                self.syncStateMirrorToWeb()
                self.dispatchRewardedFailed(unitId: unitId, code: nsErr.code, message: desc, noFill: noFill)
            }
        }
    }

    private func showRewardedAd(userId: String, customDataJson: String, requestedUnitId: String) {
        guard activeProvider != "none", sdkInitialized,
              !isRewardedShowing, !isInterstitialShowing, !isAppOpenShowing,
              let hostVC = topPresentingViewController() else {
            dispatchRewardedFailed(unitId: rewardedActiveUnitId, code: -1, message: "Rewarded ad unavailable", noFill: false)
            return
        }
        let cleanUid = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCustom = customDataJson.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ad = cachedRewarded else {
            pendingRewardedUserId = cleanUid
            pendingRewardedCustomData = cleanCustom
            pendingRewardedShowAfterLoad = true
            preloadRewardedAd(requestedUnitId: requestedUnitId)
            return
        }
        cachedRewarded = nil
        isRewardedShowing = true
        rewardedEarnedFlag = false
        rewardedActiveImpId = UUID().uuidString

        if !cleanUid.isEmpty {
            let ssv = ServerSideVerificationOptions()
            ssv.userIdentifier = cleanUid
            if !cleanCustom.isEmpty {
                ssv.customRewardText = cleanCustom
            }
            ad.serverSideVerificationOptions = ssv
        }

        syncStateMirrorToWeb()
        ad.present(from: hostVC) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let reward = ad.adReward
                self.rewardedEarnedFlag = true
                self.rewardedCompletedCount += 1
                self.syncStateMirrorToWeb()
                self.dispatchWebEvent("olxfree:rewarded-earned-client", payload: [
                    "network": self.rewardedActiveNetwork,
                    "adapterClassName": self.rewardedActiveAdapterClass,
                    "adUnitId": self.rewardedActiveUnitId,
                    "impressionId": self.rewardedActiveImpId,
                    "rewardAmount": reward.amount.intValue,
                    "rewardType": reward.type.isEmpty ? "Reward" : reward.type,
                    "isDebug": self.config.isDebugBuild,
                ])
            }
        }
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
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func handleDidEnterBackground() {
        hasEnteredBackgroundAtMs = nowMs()
        pendingWarmResumeAppOpen = false
        dispatchWebEvent("olxfree:app-paused", payload: [:])
    }

    @objc private func handleWillEnterForeground() {
        dispatchWebEvent("olxfree:app-resumed", payload: [:])
        guard hasEnteredBackgroundAtMs > 0 else { return }
        let dwell = nowMs() - hasEnteredBackgroundAtMs
        hasEnteredBackgroundAtMs = 0
        if dwell >= Self.minBackgroundDwellMs {
            pendingWarmResumeAppOpen = true
        }
    }

    @objc private func handleDidBecomeActive() {
        guard pendingWarmResumeAppOpen else { return }
        pendingWarmResumeAppOpen = false
        // Brief 150ms settle so UIKit window scene is fully active before presenting full-screen App Open ad
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.tryShowAppOpen(placement: "warm_resume")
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
        let sdkVer = AdMobIosAdConfig.gmaSdkVersion
        let appId = config.admobAppId

        return """
        window.__NALX_IOS_AD_STATE__ = {
          consentReady: false,
          canRequestAds: false,
          sdkInitialized: false,
          activeProvider: 'admob',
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
          lastBridgeEvent: 'iOS Google AdMob Mediation Ready'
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
          getActiveAdProvider: function() { return window.__NALX_IOS_AD_STATE__.activeProvider || 'admob'; },
          getYandexSdkVersion: function() { return '8.8.0'; },
          getMobileAdsSdkVersion: function() { return 'admob-mediation-\(sdkVer)'; },
          isConsentReady: function() { return Boolean(window.__NALX_IOS_AD_STATE__.consentReady); },
          canRequestAds: function() { return Boolean(window.__NALX_IOS_AD_STATE__.canRequestAds); },
          isPrivacyOptionsRequired: function() { return false; },
          showPrivacyOptionsForm: function() {},
          isMobileAdsInitialized: function() { return Boolean(window.__NALX_IOS_AD_STATE__.sdkInitialized); },
          getLastBridgeEvent: function() { return window.__NALX_IOS_AD_STATE__.lastBridgeEvent || ''; },
          configureAdProviderRuntime: function(configJson) { __nalxPostAd('adConfigureProvider', { configJson: String(configJson || '{}') }); },
          configureMediationRuntime: function() {},
          setUserCountryCode: function() {},

          getAdaptiveBannerHeightCss: function(widthCss) {
            var w = Number(widthCss) || 360;
            return Math.max(50, Math.min(100, Math.round(w * 0.16)));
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
            "appOpenReady": isCachedAppOpenFresh(),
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

    private func dispatchBannerLoaded(slotId: String, heightCss: Int, widthCss: Int, network: String, adapterClassName: String) {
        dispatchWebEvent("olxfree:admob-banner-loaded", payload: [
            "slotId": slotId,
            "heightCss": heightCss,
            "widthCss": widthCss,
            "network": network,
            "adapterClassName": adapterClassName,
            "isDebug": config.isDebugBuild,
        ])
    }

    private func dispatchBannerFailed(slotId: String, code: Int, message: String, noFill: Bool) {
        dispatchWebEvent("olxfree:admob-banner-failed", payload: [
            "slotId": slotId,
            "errorCode": code,
            "error": message,
            "noFill": noFill,
            "network": "admob",
            "isDebug": config.isDebugBuild,
        ])
    }

    private func dispatchBannerSdkEvent(slotId: String, type: String, impId: String?, network: String, adapterClassName: String) {
        var p: [String: Any] = [
            "slotId": slotId,
            "type": type,
            "network": network,
            "adapterClassName": adapterClassName,
            "isDebug": config.isDebugBuild,
        ]
        if let impId, !impId.isEmpty { p["impressionId"] = impId }
        dispatchWebEvent("olxfree:admob-banner-event", payload: p)
    }

    private func dispatchNativeLoaded(slotId: String, heightCss: Int, headline: String, network: String, adapterClassName: String) {
        dispatchWebEvent("olxfree:admob-native-loaded", payload: [
            "slotId": slotId,
            "heightCss": heightCss,
            "headline": headline,
            "network": network,
            "adFormat": "native",
            "adapterClassName": adapterClassName,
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
            "network": "admob",
            "isDebug": config.isDebugBuild,
        ])
    }

    private func dispatchNativeSdkEvent(slotId: String, type: String, impId: String?, network: String, adapterClassName: String) {
        var p: [String: Any] = [
            "slotId": slotId,
            "type": type,
            "network": network,
            "adFormat": "native",
            "adapterClassName": adapterClassName,
            "isDebug": config.isDebugBuild,
        ]
        if let impId, !impId.isEmpty { p["impressionId"] = impId }
        dispatchWebEvent("olxfree:admob-sdk-event", payload: p)
    }

    private func dispatchFullScreenEvent(_ name: String, unitId: String, impId: String, placement: String, network: String, adapterClassName: String) {
        var p: [String: Any] = [
            "network": network,
            "adUnitId": unitId,
            "placement": placement,
            "adapterClassName": adapterClassName,
            "isDebug": config.isDebugBuild,
        ]
        if !impId.isEmpty { p["impressionId"] = impId }
        dispatchWebEvent(name, payload: p)
    }

    private func dispatchSimpleErrorEvent(_ name: String, unitId: String, code: Int, message: String) {
        dispatchWebEvent(name, payload: [
            "network": "admob",
            "adUnitId": unitId,
            "errorCode": code,
            "error": message,
            "isDebug": config.isDebugBuild,
        ])
    }

    private func dispatchAppOpenFailed(unitId: String, placement: String, code: Int, message: String, noFill: Bool) {
        dispatchWebEvent("olxfree:appopen-failed", payload: [
            "network": "admob",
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
            "network": "admob",
            "adUnitId": unitId,
            "errorCode": code,
            "error": message,
            "noFill": noFill,
            "isDebug": config.isDebugBuild,
        ])
    }
}

// MARK: - GoogleMobileAds FullScreenContentDelegate

extension AdMobIosAdsManager: FullScreenContentDelegate {
    nonisolated func adWillPresentFullScreenContent(_ ad: FullScreenPresentingAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if ad is GoogleMobileAds.AppOpenAd {
                UserDefaults.standard.set(Double(self.nowMs()), forKey: Self.lastAppOpenShownPrefKey)
                self.dispatchFullScreenEvent("olxfree:appopen-shown", unitId: self.appOpenActiveUnitId, impId: self.appOpenActiveImpId, placement: self.appOpenActivePlacement, network: self.appOpenActiveNetwork, adapterClassName: self.appOpenActiveAdapterClass)
            } else if ad is GoogleMobileAds.RewardedAd {
                self.dispatchFullScreenEvent("olxfree:rewarded-opened", unitId: self.rewardedActiveUnitId, impId: self.rewardedActiveImpId, placement: "member_rewards_wallet", network: self.rewardedActiveNetwork, adapterClassName: self.rewardedActiveAdapterClass)
            }
            self.syncStateMirrorToWeb()
        }
    }

    nonisolated func adDidRecordImpression(_ ad: FullScreenPresentingAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sdkImpressionsCount += 1
            if ad is GoogleMobileAds.AppOpenAd {
                self.dispatchFullScreenEvent("olxfree:appopen-impression", unitId: self.appOpenActiveUnitId, impId: self.appOpenActiveImpId, placement: self.appOpenActivePlacement, network: self.appOpenActiveNetwork, adapterClassName: self.appOpenActiveAdapterClass)
            } else if ad is GoogleMobileAds.InterstitialAd {
                self.dispatchFullScreenEvent("olxfree:interstitial-impression", unitId: self.interstitialActiveUnitId, impId: self.interstitialActiveImpId, placement: self.interstitialActivePlacement, network: self.interstitialActiveNetwork, adapterClassName: self.interstitialActiveAdapterClass)
            } else if ad is GoogleMobileAds.RewardedAd {
                self.dispatchFullScreenEvent("olxfree:rewarded-impression", unitId: self.rewardedActiveUnitId, impId: self.rewardedActiveImpId, placement: "member_rewards_wallet", network: self.rewardedActiveNetwork, adapterClassName: self.rewardedActiveAdapterClass)
            }
            self.syncStateMirrorToWeb()
        }
    }

    nonisolated func adDidRecordClick(_ ad: FullScreenPresentingAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sdkClicksCount += 1
            if ad is GoogleMobileAds.AppOpenAd {
                self.dispatchFullScreenEvent("olxfree:appopen-click", unitId: self.appOpenActiveUnitId, impId: self.appOpenActiveImpId, placement: self.appOpenActivePlacement, network: self.appOpenActiveNetwork, adapterClassName: self.appOpenActiveAdapterClass)
            } else if ad is GoogleMobileAds.InterstitialAd {
                self.dispatchFullScreenEvent("olxfree:interstitial-click", unitId: self.interstitialActiveUnitId, impId: self.interstitialActiveImpId, placement: self.interstitialActivePlacement, network: self.interstitialActiveNetwork, adapterClassName: self.interstitialActiveAdapterClass)
            } else if ad is GoogleMobileAds.RewardedAd {
                self.dispatchFullScreenEvent("olxfree:rewarded-clicked", unitId: self.rewardedActiveUnitId, impId: self.rewardedActiveImpId, placement: "member_rewards_wallet", network: self.rewardedActiveNetwork, adapterClassName: self.rewardedActiveAdapterClass)
            }
            self.syncStateMirrorToWeb()
        }
    }

    nonisolated func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if ad is GoogleMobileAds.AppOpenAd {
                self.isAppOpenShowing = false
                self.syncStateMirrorToWeb()
                self.dispatchFullScreenEvent("olxfree:appopen-dismissed", unitId: self.appOpenActiveUnitId, impId: self.appOpenActiveImpId, placement: self.appOpenActivePlacement, network: self.appOpenActiveNetwork, adapterClassName: self.appOpenActiveAdapterClass)
                self.preloadAppOpenAd()
            } else if ad is GoogleMobileAds.InterstitialAd {
                self.isInterstitialShowing = false
                self.lastInterstitialShownMs = self.nowMs()
                self.syncStateMirrorToWeb()
                self.dispatchFullScreenEvent("olxfree:interstitial-dismissed", unitId: self.interstitialActiveUnitId, impId: self.interstitialActiveImpId, placement: self.interstitialActivePlacement, network: self.interstitialActiveNetwork, adapterClassName: self.interstitialActiveAdapterClass)
                self.preloadInterstitialAd(requestedUnitId: "")
            } else if ad is GoogleMobileAds.RewardedAd {
                self.isRewardedShowing = false
                self.syncStateMirrorToWeb()
                self.dispatchWebEvent("olxfree:rewarded-dismissed", payload: [
                    "network": self.rewardedActiveNetwork,
                    "adapterClassName": self.rewardedActiveAdapterClass,
                    "adUnitId": self.rewardedActiveUnitId,
                    "impressionId": self.rewardedActiveImpId,
                    "completedClientCallback": self.rewardedEarnedFlag,
                    "isDebug": self.config.isDebugBuild,
                ])
                self.preloadRewardedAd(requestedUnitId: "")
            }
        }
    }

    nonisolated func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        let nsErr = error as NSError
        let desc = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if ad is GoogleMobileAds.AppOpenAd {
                self.isAppOpenShowing = false
                self.dispatchAppOpenFailed(unitId: self.appOpenActiveUnitId, placement: self.appOpenActivePlacement, code: nsErr.code, message: desc, noFill: false)
                self.preloadAppOpenAd()
            } else if ad is GoogleMobileAds.InterstitialAd {
                self.isInterstitialShowing = false
                self.dispatchSimpleErrorEvent("olxfree:interstitial-failed", unitId: self.interstitialActiveUnitId, code: nsErr.code, message: desc)
                self.preloadInterstitialAd(requestedUnitId: "")
            } else if ad is GoogleMobileAds.RewardedAd {
                self.isRewardedShowing = false
                self.dispatchRewardedFailed(unitId: self.rewardedActiveUnitId, code: nsErr.code, message: desc, noFill: false)
                self.preloadRewardedAd(requestedUnitId: "")
            }
            self.syncStateMirrorToWeb()
        }
    }
}

// MARK: - Yandex Fallback AppOpenAdDelegate

extension AdMobIosAdsManager: YandexMobileAds.AppOpenAdDelegate {
    nonisolated func appOpenAdDidShow(_ appOpenAd: YandexMobileAds.AppOpenAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(Double(self.nowMs()), forKey: Self.lastAppOpenShownPrefKey)
            self.dispatchFullScreenEvent("olxfree:appopen-shown", unitId: self.appOpenActiveUnitId, impId: self.appOpenActiveImpId, placement: self.appOpenActivePlacement, network: "yandex", adapterClassName: "YandexMobileAds.Fallback")
            self.syncStateMirrorToWeb()
        }
    }

    nonisolated func appOpenAdDidDismiss(_ appOpenAd: YandexMobileAds.AppOpenAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isAppOpenShowing = false
            self.yandexFallbackAppOpenAd = nil
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent("olxfree:appopen-dismissed", unitId: self.appOpenActiveUnitId, impId: self.appOpenActiveImpId, placement: self.appOpenActivePlacement, network: "yandex", adapterClassName: "YandexMobileAds.Fallback")
            self.preloadAppOpenAd()
        }
    }

    nonisolated func appOpenAd(_ appOpenAd: YandexMobileAds.AppOpenAd, didFailToShow error: Error) {
        let nsErr = error as NSError
        let desc = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isAppOpenShowing = false
            self.yandexFallbackAppOpenAd = nil
            self.syncStateMirrorToWeb()
            self.dispatchAppOpenFailed(unitId: self.appOpenActiveUnitId, placement: self.appOpenActivePlacement, code: nsErr.code, message: desc, noFill: false)
        }
    }

    nonisolated func appOpenAdDidClick(_ appOpenAd: YandexMobileAds.AppOpenAd) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sdkClicksCount += 1
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent("olxfree:appopen-click", unitId: self.appOpenActiveUnitId, impId: self.appOpenActiveImpId, placement: self.appOpenActivePlacement, network: "yandex", adapterClassName: "YandexMobileAds.Fallback")
        }
    }

    nonisolated func appOpenAd(_ appOpenAd: YandexMobileAds.AppOpenAd, didTrackImpression impressionData: ImpressionData?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sdkImpressionsCount += 1
            self.syncStateMirrorToWeb()
            self.dispatchFullScreenEvent("olxfree:appopen-impression", unitId: self.appOpenActiveUnitId, impId: self.appOpenActiveImpId, placement: self.appOpenActivePlacement, network: "yandex", adapterClassName: "YandexMobileAds.Fallback")
        }
    }
}
