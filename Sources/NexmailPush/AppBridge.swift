#if os(iOS)
import UIKit
@preconcurrency import UserNotifications

/// Between iOS and the engine: the push token, the permission, the badge and taps.
@MainActor
final class AppBridge: NSObject {
    private let engine: Engine
    /// nil until the app has said.
    var clearsBadge: Bool? {
        didSet { if UIApplication.shared.applicationState == .active { clearBadge() } }
    }
    /// The delegate that was there first still gets every push that is not ours.
    private weak var previous: UNUserNotificationCenterDelegate?

    init(engine: Engine) {
        self.engine = engine
        super.init()
        takeTaps()
        let notices = NotificationCenter.default
        notices.addObserver(self, selector: #selector(becameActive),
                            name: UIApplication.didBecomeActiveNotification, object: nil)
        notices.addObserver(self, selector: #selector(enteredBackground),
                            name: UIApplication.didEnterBackgroundNotification, object: nil)
        notices.addObserver(self, selector: #selector(unlocked),
                            name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        // iOS gives a token whether or not notifications are allowed yet.
        UIApplication.shared.registerForRemoteNotifications()
        Task { await refresh() }
    }

    func takeTaps() {
        let center = UNUserNotificationCenter.current()
        guard center.delegate !== self else { return }
        previous = center.delegate
        center.delegate = self
    }

    @objc private func becameActive() {
        clearBadge()
        engine.resume()
        Task { await refresh() }
    }

    @objc private func enteredBackground() {
        engine.flush()
        finishInBackground()
    }

    @objc private func unlocked() {
        engine.resume()
    }

    /// Tells the engine what this phone is like now. It sends only a change.
    func refresh() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        engine.update(describing: Registration(
            apnsEnvironment: Device.apnsEnvironment,
            permission: Device.permission(settings.authorizationStatus),
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            osVersion: UIDevice.current.systemVersion,
            deviceModel: Device.model,
            locale: Locale.preferredLanguages.first,
            timezone: TimeZone.current.identifier
        ))
    }

    /// Asks iOS for the seconds it takes to finish, so a logout or an open is
    /// not left waiting for the next start.
    func finishInBackground() {
        let application = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard task != .invalid else { return }
            application.endBackgroundTask(task)
            task = .invalid
        }
        task = application.beginBackgroundTask(withName: "nexmail push") { end() }
        Task {
            await engine.settle()
            end()
        }
    }

    private func clearBadge() {
        guard clearsBadge == true, UIApplication.shared.applicationIconBadgeNumber > 0 else { return }
        if #available(iOS 16.0, *) {
            UNUserNotificationCenter.current().setBadgeCount(0)
        } else {
            UIApplication.shared.applicationIconBadgeNumber = 0
        }
        engine.badgeCleared()
    }

    /// The last person's pushes should not stay on the lock screen.
    static func removeDelivered() {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let ours = delivered.filter { $0.request.content.userInfo["nexmail"] != nil }
            center.removeDeliveredNotifications(withIdentifiers: ours.map(\.request.identifier))
        }
    }
}

// iOS calls all of these on the main thread.
extension AppBridge: @preconcurrency UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let ours = NexmailNotification(userInfo: notification.request.content.userInfo) != nil
        let selector = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:))
        if !ours, let previous, previous.responds(to: selector) {
            previous.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: completionHandler)
        } else {
            completionHandler(ours ? [.banner, .list, .sound, .badge] : [])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let selector = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:))
        if !Nexmail.handle(response), let previous, previous.responds(to: selector) {
            previous.userNotificationCenter?(center, didReceive: response, withCompletionHandler: completionHandler)
        } else {
            completionHandler()
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
        previous?.userNotificationCenter?(center, openSettingsFor: notification)
    }
}

private enum Device {
    static func permission(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .authorized, .ephemeral: return "granted"
        case .provisional: return "provisional"
        case .denied: return "denied"
        default: return "not_determined"
        }
    }

    /// For example iPhone16,2.
    static let model: String = {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    /// A build from Xcode gets tokens for Apple's development servers.
    static let apnsEnvironment: String = {
        #if targetEnvironment(simulator)
        return "development"
        #else
        // App Store and TestFlight builds carry no profile.
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url)
        else { return "production" }
        return Provisioning.apnsEnvironment(profile: data)
        #endif
    }()
}
#endif
