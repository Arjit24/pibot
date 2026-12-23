import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = PibotViewController()
        window.makeKeyAndVisible()
        self.window = window
        #if SELFTEST
        SelfTest.run(in: window)
        #endif
        return true
    }

    /// A file was sent to Pibot, for example with AirDrop.
    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        guard url.isFileURL, let pibot = window?.rootViewController as? PibotViewController else { return false }
        pibot.receive(url)
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        // Pibot stays on the screen, so the phone must not lock by itself.
        application.isIdleTimerDisabled = true
    }
}
