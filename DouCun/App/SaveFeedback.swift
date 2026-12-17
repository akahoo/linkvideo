#if !DOUCUN_COMPAT
import ActivityKit
#endif
import UIKit
import UserNotifications

@MainActor
final class SaveFeedback {
    static let shared = SaveFeedback()
    private var item = ""
    private var stage = ""
    private var lastUpdate = -Double.infinity
    private var enabled = false
    private var lastRate = ""
    private var lastFraction: Double?
    private var delayed: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var wantsActivity: Bool { UserDefaults.standard.object(forKey: "liveProgress") as? Bool ?? true }

    func begin() {
        enabled = true
        item = ""
        lastUpdate = -.infinity
        change(.parsing)
    }

    func change(_ value: SaveStage, item: String? = nil) {
        guard enabled else { return }
        if let item { self.item = item }
        stage = value.rawValue
        idle?.cancel()
        lastRate = ""
        lastFraction = nil
        if value == .downloading || value == .preparing || value == .writing || value == .parsing {
            publish()
        }
    }

    func rate(_ speed: String, fraction: Double?) {
        guard enabled else { return }
        lastRate = speed
        lastFraction = fraction
        publish()
        idle?.cancel()
        idle = Task {
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            lastRate = ""
            publish()
        }
    }

    func publish() {
#if !DOUCUN_COMPAT
        guard enabled, wantsActivity, #available(iOS 16.1, *) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastUpdate < 1 {
            if delayed == nil {
                let wait = UInt64((1 - (now - lastUpdate)) * 1_000_000_000)
                delayed = Task {
                    do { try await Task.sleep(nanoseconds: wait) } catch { return }
                    delayed = nil
                    publish()
                }
            }
            return
        }
        lastUpdate = now
        LiveProgress.shared.send(.init(stage: stage, item: item, speed: lastRate, fraction: lastFraction))
#endif
    }

    func finish(_ outcome: SaveStage, saved: Int, failed: Int) {
        enabled = false
        delayed?.cancel(); delayed = nil
        idle?.cancel()
#if !DOUCUN_COMPAT
        if #available(iOS 16.1, *) {
            LiveProgress.shared.end()
        }
#endif
        guard let message = SaveAlertPolicy.message(saved: saved, failed: failed,
                finished: outcome == .completed || outcome == .failed,
                enabled: UserDefaults.standard.object(forKey: "completionAlerts") as? Bool ?? true) else { return }
        let content = UNMutableNotificationContent()
        content.title = outcome == .completed ? "保存完成" : "保存结果需要查看"
        content.body = message
        content.sound = .default
        UNUserNotificationCenter.current().add(.init(identifier: UUID().uuidString, content: content, trigger: nil)) { _ in }
    }

    static func requestAlerts() async -> Bool {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            guard UIApplication.shared.applicationState == .active else { return false }
            return (try? await center.requestAuthorization(options: [.alert, .sound])) == true
        }
        return await center.notificationSettings().authorizationStatus != .denied
    }
}

#if !DOUCUN_COMPAT
@available(iOS 16.1, *)
@MainActor private final class LiveProgress {
    static let shared = LiveProgress()
    private var activity = Activity<DownloadActivity>.activities.first
    private var update: Task<Void, Never>?

    func send(_ state: DownloadActivity.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if activity == nil && UIApplication.shared.applicationState == .active {
            if #available(iOS 16.2, *) {
                activity = try? Activity.request(attributes: DownloadActivity(),
                    content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(8)))
            } else {
                activity = try? Activity.request(attributes: DownloadActivity(), contentState: state)
            }
            return
        }
        guard let activity else { return }
        update?.cancel()
        update = Task {
            guard !Task.isCancelled else { return }
            if #available(iOS 16.2, *) {
                await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(8)))
            } else { await activity.update(using: state) }
        }
    }

    func end() {
        update?.cancel()
        guard let old = activity else { return }
        activity = nil
        Task {
            if #available(iOS 16.2, *) { await old.end(nil, dismissalPolicy: .immediate) }
            else { await old.end(dismissalPolicy: .immediate) }
        }
    }
}

#endif
