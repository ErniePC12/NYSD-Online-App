import SwiftUI

// The app entry point; SwiftUI creates ContentView inside the main window.
@main struct MyApp: App {
    @UIApplicationDelegateAdaptor(MyAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
