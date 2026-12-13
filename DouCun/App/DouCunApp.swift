import SwiftUI

@main
struct DouCunApp: App {
    @UIApplicationDelegateAdaptor(DouCunAppDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
