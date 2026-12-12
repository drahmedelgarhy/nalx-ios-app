import Network
import QuickLook
import SafariServices
import StoreKit
import UIKit
import UserNotifications
import WebKit

final class NalxWebViewController: UIViewController,
    WKNavigationDelegate,
    WKUIDelegate,
    WKScriptMessageHandler,
    QLPreviewControllerDataSource
{
    private static let bridgeHandlerName = "nalxNative"
    private static let allowedHosts: Set<String> = [
        "nalx.app",
        "www.nalx.app",
        "127.0.0.1",
        "localhost",
    ]

    private var webView: WKWebView!
    private var refreshControl: UIRefreshControl!
    private var loadingObservation: NSKeyValueObservation?
    private var authManager: NativeAuthManager!
    private let adsManager = YandexIosAdsManager()
    private let firebaseConfig = NalxFirebasePlistConfig.loadFromBundle()
    private let pathMonitor = NWPathMonitor()
    private var isNetworkReachable = true
    private var previewFileURL: URL?
    private var pendingDeepLinkURL: URL?
    private var initialLoadCompleted = false
    private var hasScheduledReviewPrompt = false

    private static let reviewLaunchCountKey = "nalx.ios.review.launchCount"
    private static let reviewLastPromptedVersionKey = "nalx.ios.review.lastPromptedVersion"

    private lazy var offlineOverlay: UIView = buildOfflineOverlay()

    private var baseAppURL: URL {
        // Support launch argument / environment override during Xcode 26 simulator testing
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-NALXAppURL"), idx + 1 < args.count,
           let overrideURL = URL(string: args[idx + 1]) {
            return overrideURL
        }
        if let envURL = ProcessInfo.processInfo.environment["NALX_APP_URL"],
           let parsed = URL(string: envURL) {
            return parsed
        }
        if let plistURL = Bundle.main.object(forInfoDictionaryKey: "NALXAppURL") as? String,
           let parsed = URL(string: plistURL) {
            return parsed
        }
        return URL(string: "https://nalx.app")!
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 12/255, green: 21/255, blue: 36/255, alpha: 1)
                : .systemBackground
        }

        setupWebView()
        setupRefreshControl()
        setupObservers()
        setupNetworkMonitor()

        authManager = NativeAuthManager(window: view.window)
        adsManager.attach(hostViewController: self, webView: webView)
        recordAppLaunchForReviewEligibility()

        let targetURL = pendingDeepLinkURL ?? baseAppURL
        pendingDeepLinkURL = nil
        webView.load(URLRequest(url: targetURL, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 30))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        authManager?.updateWindow(view.window)
        syncSafeAreaInsetsToWebView()
        adsManager.startConsentAndSdkBootstrap()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncSafeAreaInsetsToWebView()
    }

    deinit {
        loadingObservation?.invalidate()
        pathMonitor.cancel()
        NotificationCenter.default.removeObserver(self)
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.bridgeHandlerName)
    }

    // MARK: - Public Deep Link & Push Hooks

    func openDeepLink(_ url: URL) {
        guard isViewLoaded, webView != nil else {
            pendingDeepLinkURL = url
            return
        }
        if let host = url.host?.lowercased(), Self.allowedHosts.contains(host) {
            webView.load(URLRequest(url: url))
            return
        }
        if url.scheme?.lowercased() == "nalx" {
            let path = url.path.isEmpty ? "/" : url.path
            var comps = URLComponents(url: baseAppURL, resolvingAgainstBaseURL: false)
            comps?.path = path
            comps?.query = url.query
            if let resolved = comps?.url {
                webView.load(URLRequest(url: resolved))
            }
        }
    }

    func forwardApnsDeviceToken(_ hexToken: String) {
        let escaped = hexToken.replacingOccurrences(of: "'", with: "")
        let js = """
        window.__NALX_APNS_TOKEN__ = '\(escaped)';
        window.dispatchEvent(new CustomEvent('nalx:apns-token', { detail: { token: '\(escaped)' } }));
        """
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - WKWebView Setup (ios.contentInset = "never" + .atDocumentStart Injection)

    private func setupWebView() {
        let contentController = WKUserContentController()
        contentController.add(self, name: Self.bridgeHandlerName)

        let bootstrapScript = WKUserScript(
            source: buildDocumentStartScript(),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        contentController.addUserScript(bootstrapScript)

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        config.applicationNameForUserAgent = "NALXiOSApp/\(appVersion)"

        webView = WKWebView(frame: .zero, configuration: config)
        webView.accessibilityIdentifier = "nalxWebView"
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        // CRITICAL: Equivalent to Capacitor `ios.contentInset = "never"` so UIKit never double-pads WKWebView
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.contentInset = .zero
        webView.scrollView.scrollIndicatorInsets = .zero
        webView.scrollView.keyboardDismissMode = .interactive

        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        // Native offline overlay sits above WebView only when disconnected
        offlineOverlay.translatesAutoresizingMaskIntoConstraints = false
        offlineOverlay.isHidden = true
        view.addSubview(offlineOverlay)
        NSLayoutConstraint.activate([
            offlineOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            offlineOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            offlineOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            offlineOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func setupRefreshControl() {
        refreshControl = UIRefreshControl()
        refreshControl.tintColor = UIColor(red: 11/255, green: 42/255, blue: 85/255, alpha: 1)
        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl
    }

    @objc private func handlePullToRefresh() {
        triggerHaptic("light")
        webView.reload()
    }

    private func setupObservers() {
        // Sync real UIKit safeAreaInsets immediately whenever WKWebView finishes loading a document
        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] _, change in
            guard let self = self else { return }
            if change.newValue == false {
                DispatchQueue.main.async {
                    self.refreshControl.endRefreshing()
                    self.syncSafeAreaInsetsToWebView()
                }
            }
        }

        // Prevent iOS WKWebView scrollView inset drift when software keyboard shows or hides
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardTransition),
            name: UIResponder.keyboardWillShowNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardTransition),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    @objc private func handleKeyboardTransition(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.webView.scrollView.contentInset = .zero
            self.webView.scrollView.scrollIndicatorInsets = .zero
            self.syncSafeAreaInsetsToWebView()
        }
    }

    private func setupNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let reachable = path.status == .satisfied
            DispatchQueue.main.async {
                guard let self = self else { return }
                let wasOffline = !self.isNetworkReachable
                self.isNetworkReachable = reachable
                if reachable && wasOffline && !self.offlineOverlay.isHidden {
                    self.offlineOverlay.isHidden = true
                    self.webView.reload()
                }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.nalx.ios.network"))
    }

    // MARK: - Safe Area Synchronization & Document-Start JS Bridge

    static func buildSafeAreaSyncJS(insets: UIEdgeInsets) -> String {
        let t = max(0, Int(insets.top.rounded()))
        let b = max(0, Int(insets.bottom.rounded()))
        let l = max(0, Int(insets.left.rounded()))
        let r = max(0, Int(insets.right.rounded()))
        return """
        (function(){
          var root = document.documentElement;
          if (!root) return;
          root.style.setProperty('--safe-area-inset-top', '\(t)px');
          root.style.setProperty('--safe-area-inset-bottom', '\(b)px');
          root.style.setProperty('--safe-area-inset-left', '\(l)px');
          root.style.setProperty('--safe-area-inset-right', '\(r)px');
          root.classList.add('nalx-native-app', 'nalx-ios-app');
        })();
        """
    }

    private func syncSafeAreaInsetsToWebView() {
        let insets = view.safeAreaInsets
        let js = Self.buildSafeAreaSyncJS(insets: insets)
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    private func buildDocumentStartScript() -> String {
        let firebaseJson = firebaseConfig.toJSONString()
        let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.1.0"
        let buildNumber = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
        let adsBridgeScript = adsManager.buildDocumentStartBridgeScript(
            handlerName: Self.bridgeHandlerName,
            appVersion: appVersion,
            buildNumber: buildNumber
        )
        return """
        (function(){
          if (document.documentElement) {
            document.documentElement.classList.add('nalx-native-app', 'nalx-ios-app');
          }
          window.__NALX_FIREBASE_CONFIG__ = \(firebaseJson);
          window.__NALX_IOS_APP_VERSION__ = '\(appVersion)';
          window.__NALX_IOS_BUILD_NUMBER__ = '\(buildNumber)';

          var pending = {};
          var seq = 0;

          function callNativeAsync(action, payload) {
            return new Promise(function(resolve, reject) {
              var id = 'req_' + (++seq) + '_' + Date.now();
              pending[id] = { resolve: resolve, reject: reject };
              try {
                window.webkit.messageHandlers.\(Self.bridgeHandlerName).postMessage(
                  Object.assign({ action: action, callbackId: id }, payload || {})
                );
              } catch (err) {
                delete pending[id];
                reject(err);
              }
            });
          }

          window.__NALX_NATIVE_RESOLVE__ = function(callbackId, ok, dataOrError) {
            var entry = pending[callbackId];
            if (!entry) return;
            delete pending[callbackId];
            if (ok) {
              entry.resolve(dataOrError);
            } else {
              var err = new Error((dataOrError && dataOrError.message) || String(dataOrError || 'Native call failed'));
              if (dataOrError && dataOrError.code) err.code = dataOrError.code;
              entry.reject(err);
            }
          };

          window.NALXNativeBridge = {
            platform: 'ios',
            distributionStore: 'apple_app_store',
            getDistributionStore: function() { return 'apple_app_store'; },
            getVersionName: function() { return '\(appVersion)'; },
            getBuildNumber: function() { return '\(buildNumber)'; },
            haptic: function(style) {
              try {
                window.webkit.messageHandlers.\(Self.bridgeHandlerName).postMessage({ action: 'haptic', style: style || 'light' });
              } catch (e) {}
            },
            signInWithApple: function() {
              return callNativeAsync('signInWithApple');
            },
            signInWithGoogle: function() {
              return callNativeAsync('signInWithGoogle');
            },
            requestPushPermission: function() {
              return callNativeAsync('requestPushPermission');
            },
            openBase64File: function(base64Data, fileName, mimeType) {
              try {
                window.webkit.messageHandlers.\(Self.bridgeHandlerName).postMessage({
                  action: 'openBase64File',
                  base64Data: base64Data,
                  fileName: fileName || 'document.pdf',
                  mimeType: mimeType || 'application/pdf'
                });
                return true;
              } catch (e) { return false; }
            },
            requestAppReview: function() {
              try {
                window.webkit.messageHandlers.\(Self.bridgeHandlerName).postMessage({
                  action: 'requestAppReview'
                });
                return true;
              } catch (e) { return false; }
            }
          };

          \(adsBridgeScript)
        })();
        """
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.bridgeHandlerName,
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else {
            return
        }
        let callbackId = body["callbackId"] as? String

        switch action {
        case "haptic":
            triggerHaptic((body["style"] as? String) ?? "light")

        case "share":
            let title = (body["title"] as? String) ?? "NALX"
            let text = (body["text"] as? String) ?? ""
            let urlStr = (body["url"] as? String) ?? ""
            presentNativeShare(title: title, text: text, urlString: urlStr)

        case "openBase64File":
            if let base64 = body["base64Data"] as? String {
                let fileName = (body["fileName"] as? String) ?? "document.pdf"
                presentQuickLook(base64Data: base64, fileName: fileName)
            }

        case "requestPushPermission":
            requestApnsPermission(callbackId: callbackId)

        case "requestAppReview":
            requestNativeAppStoreReview(forceUserInitiated: true)

        case "signInWithApple":
            adsManager.armSuppressNextAppOpen()
            authManager.updateWindow(view.window)
            authManager.signInWithApple { [weak self] result in
                self?.resolveJsPromise(callbackId: callbackId, result: result)
            }

        case "signInWithGoogle":
            adsManager.armSuppressNextAppOpen()
            authManager.updateWindow(view.window)
            authManager.signInWithGoogle(config: firebaseConfig) { [weak self] result in
                self?.resolveJsPromise(callbackId: callbackId, result: result)
            }

        default:
            if action.hasPrefix("ad") {
                adsManager.handleWebMessage(action: action, body: body)
            }
        }
    }

    private func resolveJsPromise<T: Encodable>(callbackId: String?, result: Result<T, Error>) {
        guard let callbackId = callbackId else { return }
        switch result {
        case .success(let payload):
            let json: String
            if let data = try? JSONEncoder().encode(payload), let str = String(data: data, encoding: .utf8) {
                json = str
            } else {
                json = "{}"
            }
            let js = "window.__NALX_NATIVE_RESOLVE__(\(Self.jsQuoted(callbackId)), true, \(json));"
            DispatchQueue.main.async { [weak self] in
                self?.webView?.evaluateJavaScript(js, completionHandler: nil)
            }
        case .failure(let error):
            let code = (error as? NativeAuthError).map { err -> String in
                if case .cancelled = err { return "ERR_CANCELED" }
                return "ERR_AUTH"
            } ?? "ERR_AUTH"
            let errPayload: [String: String] = [
                "code": code,
                "message": error.localizedDescription,
            ]
            let json = (try? JSONSerialization.data(withJSONObject: errPayload))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"message\":\"Auth failed\"}"
            let js = "window.__NALX_NATIVE_RESOLVE__(\(Self.jsQuoted(callbackId)), false, \(json));"
            DispatchQueue.main.async { [weak self] in
                self?.webView?.evaluateJavaScript(js, completionHandler: nil)
            }
        }
    }

    private static func jsQuoted(_ str: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [str]),
              let arr = String(data: data, encoding: .utf8),
              arr.count >= 2 else {
            return "\"\""
        }
        return String(arr.dropFirst().dropLast())
    }

    // MARK: - Native UIKit Capabilities (Guideline 4.2 Value-Add)

    private func triggerHaptic(_ style: String) {
        DispatchQueue.main.async {
            switch style {
            case "success":
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case "warning":
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            case "error":
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            case "heavy":
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            case "medium":
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            default:
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }

    private func presentNativeShare(title: String, text: String, urlString: String) {
        var items: [Any] = []
        if !text.isEmpty { items.append(text) }
        else if !title.isEmpty { items.append(title) }
        if let url = URL(string: urlString), !urlString.isEmpty { items.append(url) }
        guard !items.isEmpty else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.adsManager.armSuppressNextAppOpen()
            let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
            if let popover = vc.popoverPresentationController {
                popover.sourceView = self.view
                popover.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
            self.present(vc, animated: true)
        }
    }

    private func presentQuickLook(base64Data: String, fileName: String) {
        let cleanBase64 = base64Data.components(separatedBy: ",").last ?? base64Data
        guard let data = Data(base64Encoded: cleanBase64, options: .ignoreUnknownCharacters) else { return }

        let safeName = fileName.replacingOccurrences(of: "/", with: "_")
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
        do {
            try data.write(to: tmpURL, options: .atomic)
            self.previewFileURL = tmpURL
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.adsManager.armSuppressNextAppOpen()
                let ql = QLPreviewController()
                ql.dataSource = self
                self.present(ql, animated: true)
            }
        } catch {
            // Ignore malformed blob writes cleanly
        }
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        previewFileURL == nil ? 0 : 1
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        (previewFileURL ?? FileManager.default.temporaryDirectory) as NSURL
    }

    private func requestApnsPermission(callbackId: String?) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { [weak self] granted, err in
            if granted {
                DispatchQueue.main.async {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
            if let err = err {
                self?.resolveJsPromise(callbackId: callbackId, result: Result<[String: Bool], Error>.failure(err))
            } else {
                self?.resolveJsPromise(callbackId: callbackId, result: Result<[String: Bool], Error>.success(["granted": granted]))
            }
        }
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        adsManager.destroyAllInlineSlotsForNavigation()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        initialLoadCompleted = true
        offlineOverlay.isHidden = true
        refreshControl.endRefreshing()
        syncSafeAreaInsetsToWebView()
        adsManager.syncStateMirrorToWeb()
        adsManager.notifyConsentReadyToWeb()
        scheduleEligibleAppStoreReviewPrompt()
    }

    // MARK: - Native App Store In-App Review (StoreKit)

    private func recordAppLaunchForReviewEligibility() {
        let defaults = UserDefaults.standard
        let nextCount = defaults.integer(forKey: Self.reviewLaunchCountKey) + 1
        defaults.set(nextCount, forKey: Self.reviewLaunchCountKey)
    }

    private func scheduleEligibleAppStoreReviewPrompt() {
        guard !hasScheduledReviewPrompt else { return }
        hasScheduledReviewPrompt = true

        let defaults = UserDefaults.standard
        let launches = defaults.integer(forKey: Self.reviewLaunchCountKey)
        let currentVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.1.0"
        let lastPrompted = defaults.string(forKey: Self.reviewLastPromptedVersionKey)

        // Conservative Apple-compliant threshold: >= 3 launches, never during first session, max once per version
        guard launches >= 3, lastPrompted != currentVersion else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + 35.0) { [weak self] in
            self?.requestNativeAppStoreReview(forceUserInitiated: false)
        }
    }

    private func requestNativeAppStoreReview(forceUserInitiated: Bool) {
        guard UIApplication.shared.applicationState == .active else { return }
        guard presentedViewController == nil else { return }
        guard let windowScene = view.window?.windowScene else { return }

        let currentVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.1.0"
        if !forceUserInitiated {
            let defaults = UserDefaults.standard
            guard defaults.string(forKey: Self.reviewLastPromptedVersionKey) != currentVersion else { return }
            defaults.set(currentVersion, forKey: Self.reviewLastPromptedVersionKey)
        }

        AppStore.requestReview(in: windowScene)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        refreshControl.endRefreshing()
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        offlineOverlay.isHidden = false
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        let scheme = (url.scheme ?? "").lowercased()

        // Allow native system schemes (Call, Email, WhatsApp, SMS)
        if ["tel", "mailto", "whatsapp", "sms"].contains(scheme) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }

        if scheme == "about" || scheme == "data" || scheme == "blob" || scheme == "file" {
            decisionHandler(.allow)
            return
        }

        let host = (url.host ?? "").lowercased()
        if Self.allowedHosts.contains(host) || host.hasSuffix(".nalx.app") {
            decisionHandler(.allow)
            return
        }

        // Keep WhatsApp web links opening WhatsApp app cleanly
        if host == "wa.me" || host == "api.whatsapp.com" {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }

        // Open external links in SFSafariViewController on user tap (only main frame navigations)
        if navigationAction.navigationType == .linkActivated && (scheme == "http" || scheme == "https") {
            let safari = SFSafariViewController(url: url)
            present(safari, animated: true)
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            let host = (url.host ?? "").lowercased()
            if Self.allowedHosts.contains(host) {
                webView.load(navigationAction.request)
            } else if url.scheme == "http" || url.scheme == "https" {
                let safari = SFSafariViewController(url: url)
                present(safari, animated: true)
            } else {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
        }
        return nil
    }

    // MARK: - Native Offline Screen

    private func buildOfflineOverlay() -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor(red: 2/255, green: 27/255, blue: 121/255, alpha: 1)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView(image: UIImage(systemName: "wifi.slash"))
        icon.tintColor = UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: 1)
        icon.contentMode = .scaleAspectFit
        icon.heightAnchor.constraint(equalToConstant: 54).isActive = true
        icon.widthAnchor.constraint(equalToConstant: 54).isActive = true

        let titleLabel = UILabel()
        titleLabel.text = "لا يوجد اتصال بالإنترنت"
        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center

        let subLabel = UILabel()
        subLabel.text = "تحقق من اتصال الشبكة ثم أعد المحاولة لتصفح سوق نالكس.\nCheck your connection and retry."
        subLabel.font = .systemFont(ofSize: 15, weight: .medium)
        subLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        subLabel.numberOfLines = 0
        subLabel.textAlignment = .center

        var btnConfig = UIButton.Configuration.filled()
        btnConfig.title = "إعادة المحاولة / Retry"
        btnConfig.baseBackgroundColor = .white
        btnConfig.baseForegroundColor = UIColor(red: 2/255, green: 27/255, blue: 121/255, alpha: 1)
        btnConfig.cornerStyle = .capsule
        btnConfig.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 28, bottom: 12, trailing: 28)

        let retryBtn = UIButton(configuration: btnConfig)
        retryBtn.addTarget(self, action: #selector(handleOfflineRetry), for: .touchUpInside)

        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(subLabel)
        stack.addArrangedSubview(retryBtn)

        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
        ])

        return container
    }

    @objc private func handleOfflineRetry() {
        triggerHaptic("medium")
        offlineOverlay.isHidden = true
        if initialLoadCompleted {
            webView.reload()
        } else {
            webView.load(URLRequest(url: baseAppURL))
        }
    }
}
