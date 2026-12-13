import UIKit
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
    private var registered = false

    func register() {
        guard !registered else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: nil) { task in
            Task { @MainActor in
                guard let processing = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
                let services = AppServices.shared
                processing.expirationHandler = {
                    Task { @MainActor in services.store.expireScheduledBackground() }
                }
                services.store.runScheduledBackground(using: services.browser) { success in
                    processing.expirationHandler = nil
                    processing.setTaskCompleted(success: success)
                }
            }
        }
    }

    func scheduleIfNeeded(store: VideoStore) {
        guard registered, store.hasWorkForBackground else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        let request = BGProcessingTaskRequest(identifier: Self.identifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { store.noteBackgroundSchedulingUnavailable() }
    }
}

final class DouCunAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackgroundSaveScheduler.shared.register()
        return true
    }
}
