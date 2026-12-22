import SwiftUI

@main
struct PrompterApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    var body: some Scene {
        WindowGroup { ContentView().preferredColorScheme(.dark) }
    }
}

/// Lets iOS wake the app to finish Google Drive uploads after it was closed.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Drive.shared.showProgress()   // reconnect to uploads still running and show how far they are
        return true
    }
    func application(_ app: UIApplication, handleEventsForBackgroundURLSession id: String, completionHandler: @escaping () -> Void) {
        Drive.shared.finishEvents = completionHandler
        _ = Drive.shared.session
    }
}
