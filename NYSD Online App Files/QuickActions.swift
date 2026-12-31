import Combine
import UIKit

// Identifies a Home Screen shortcut and the tab it opens.
enum QuickAction: String {
    case localRules = "com.ernie.NYSDOnlineApp.localRules"
    case rulingsOfInterest = "com.ernie.NYSDOnlineApp.rulingsOfInterest"
    case judges = "com.ernie.NYSDOnlineApp.judges"
    case notices = "com.ernie.NYSDOnlineApp.notices"

    var destination: AppTab {
        switch self {
        case .localRules: .localRules
        case .rulingsOfInterest: .rulingsOfInterest
        case .judges: .judges
        case .notices: .notices
        }
    }
}

enum AppTab: Hashable {
    case home
    case localRules
    case rulingsOfInterest
    case judges
    case notices
    case news
    case search
}

@MainActor
final class MyAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = QuickActionSceneDelegate.self
        }
        return configuration
    }

}

@MainActor
final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    @Published var pendingQuickAction: QuickAction?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let shortcutItem = connectionOptions.shortcutItem {
            pendingQuickAction = QuickAction(rawValue: shortcutItem.type)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem
    ) async -> Bool {
        guard let action = QuickAction(rawValue: shortcutItem.type) else { return false }
        pendingQuickAction = action
        return true
    }
}
