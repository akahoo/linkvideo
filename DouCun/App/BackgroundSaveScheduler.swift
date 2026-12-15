import UIKit
import UserNotifications
import BackgroundTasks

@MainActor
final class AppServices {
    static let shared = AppServices()
    let store = VideoStore()
    let browser = BrowserModel()
}

@MainActor
final class BackgroundSaveScheduler {
    static let shared = BackgroundSaveScheduler()
    static let identifier = "com.personal.LinkVideo.process"
    static let refresh = "com.personal.LinkVideo.refresh"
    private var registered = Set<String>()

    func register() {
        for id in [Self.identifier, Self.refresh] where !registered.contains(id) {
            if BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main, launchHandler: { task in
                Task { @MainActor in
                    let services = AppServices.shared
                    guard services.store.hasWorkForBackground, !services.store.busy else {
                        task.setTaskCompleted(success: true)
                        return
                    }
                    task.expirationHandler = {
                        Task { @MainActor in services.store.expireScheduledBackground() }
                    }
                    services.store.runScheduledBackground(using: services.browser) { success in
                        task.expirationHandler = nil
                        task.setTaskCompleted(success: success)
                    }
                }
            }) { registered.insert(id) }
        }
    }

    func clear() {
        for id in registered { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id) }
    }

    func scheduleIfNeeded(store: VideoStore) {
        guard store.hasWorkForBackground else { return }
        let process = BGProcessingTaskRequest(identifier: Self.identifier)
        process.requiresNetworkConnectivity = true
        process.requiresExternalPower = false
        process.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        let refresh = BGAppRefreshTaskRequest(identifier: Self.refresh)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 900)
        var scheduled = false
        for request in [process as BGTaskRequest, refresh] where registered.contains(request.identifier) {
            do {
                try BGTaskScheduler.shared.submit(request)
                scheduled = true
            } catch { continue }
        }
        if !scheduled { store.noteBackgroundSchedulingUnavailable() }
    }
}

final class DouCunAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BackgroundSaveScheduler.shared.register()
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == SystemTransfers.identifier else { completionHandler(); return }
        _ = AppServices.shared.store
        SystemTransfers.shared.reconnect(completion: completionHandler)
    }
}
