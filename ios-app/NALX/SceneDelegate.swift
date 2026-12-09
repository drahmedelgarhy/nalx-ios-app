import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)
        let rootVC = NalxWebViewController()
        window.rootViewController = rootVC
        self.window = window
        window.makeKeyAndVisible()

        if let activity = connectionOptions.userActivities.first,
           activity.activityType == NSUserActivityTypeBrowsingWeb,
           let url = activity.webpageURL {
            rootVC.openDeepLink(url)
        } else if let urlContext = connectionOptions.urlContexts.first {
            rootVC.openDeepLink(urlContext.url)
        }
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        if userActivity.activityType == NSUserActivityTypeBrowsingWeb,
           let url = userActivity.webpageURL,
           let rootVC = window?.rootViewController as? NalxWebViewController {
            rootVC.openDeepLink(url)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let url = URLContexts.first?.url,
           let rootVC = window?.rootViewController as? NalxWebViewController {
            rootVC.openDeepLink(url)
        }
    }
}
