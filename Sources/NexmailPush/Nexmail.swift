#if os(iOS)
import UIKit
import UserNotifications

/// App push through nexmail.
///
/// Call `initialize` in `application(_:didFinishLaunchingWithOptions:)`, so a
/// tap that starts the app is not missed.
public enum Nexmail {
    /// Called on the main thread when something needs fixing: a wrong app key,
    /// a bad signature, a missing capability. Being offline is not reported.
    @MainActor public static var onError: ((NexmailError) -> Void)?

    private static let engine = Engine(store: FileStateStore.standard(), transport: HTTPTransport()) { error in
        Log.error("\(error)")
        Task { @MainActor in onError?(error) }
    }

    @MainActor private static var app: AppBridge?

    // MARK: Setup

    /// - Parameters:
    ///   - appKey: The app key from your push settings (nxa_...). It is public.
    ///   - clearsBadge: Whether opening the app clears the number on its icon.
    @MainActor
    public static func initialize(appKey: String, clearsBadge: Bool = true) {
        guard engine.start(appKey: appKey) else { return }
        start()
        app?.clearsBadge = clearsBadge
    }

    /// Only for an app that learns its app key after launch, as one in Flutter or
    /// React Native does: call it in `application(_:didFinishLaunchingWithOptions:)`,
    /// so a tap that starts the app waits for `initialize`.
    ///
    /// Calling it again takes taps back from a `UNUserNotificationCenter` delegate
    /// that was set since, which still gets every push that is not ours.
    ///
    /// - Parameter picksUpToken: Whether to read the push token from the app
    ///   delegate, so the app need not pass it to `didRegister(deviceToken:)`.
    @MainActor
    public static func attach(picksUpToken: Bool = false) {
        // Before the app asks iOS for its token.
        if picksUpToken { TokenCallbacks.add(to: UIApplication.shared.delegate) }
        if app != nil { app?.takeTaps() } else { start() }
    }

    @MainActor
    private static func start() {
        if app == nil { app = AppBridge(engine: engine) }
    }

    /// Pass on what `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` gets.
    public static func didRegister(deviceToken: Data) {
        engine.setToken(deviceToken.map { String(format: "%02x", $0) }.joined())
    }

    /// Pass on what `application(_:didFailToRegisterForRemoteNotificationsWithError:)` gets.
    @MainActor
    public static func didFailToRegister(error: Error) {
        Log.error("\(NexmailError.noPushToken)")
        onError?(.noPushToken)
    }

    // MARK: People

    /// Says who uses the app, by your own user ID. Call it after sign-in and at
    /// each start while someone is signed in.
    ///
    /// - Parameters:
    ///   - signature: Hex HMAC-SHA256 of the user ID, made on your server with the
    ///     app's signing secret. Never make it in the app.
    ///   - email: Their address, if nexmail should know it. The signature must then
    ///     be of the user ID, a newline and the email.
    public static func login(userId: String, signature: String?, email: String? = nil) {
        engine.login(userId: userId, signature: signature, email: email)
    }

    /// What you know about whoever uses the app. Properties merge into what is
    /// already there, and `NSNull()` removes one. Call it as often as you like: only
    /// a change is sent.
    public static func identify(
        firstName: String? = nil,
        lastName: String? = nil,
        properties: [String: Any] = [:]
    ) {
        engine.identify(firstName: firstName, lastName: lastName, properties: properties)
    }

    /// Records something the person did, which can start a flow. It is kept until it
    /// has been sent, and what is done before anyone signs in goes to whoever signs
    /// in next. Send orders from your server, where they cannot be made up.
    public static func track(_ name: String, properties: [String: Any] = [:], value: Double? = nil) {
        engine.track(name, properties: properties, value: value)
    }

    /// Call it when they sign out: their pushes stop coming to this phone.
    public static func logout() {
        engine.logout()
        Task { @MainActor in
            AppBridge.removeDelivered()
            app?.finishInBackground()
        }
    }

    // MARK: Notifications

    /// Asks to show notifications. iOS shows its question once; after that this
    /// returns what the person chose.
    @MainActor
    @discardableResult
    public static func requestPermission() async -> Bool {
        let granted = try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .badge, .sound])
        await app?.refresh()
        return granted ?? false
    }

    /// Runs on the main thread when a push is tapped. A tap that started the app
    /// waits until this is set. nil stops it.
    @MainActor
    public static func onOpened(_ handler: ((NexmailNotification) -> Void)?) {
        Taps.handler = handler
    }

    /// Only for an app that sets its own `UNUserNotificationCenter` delegate after
    /// `initialize`: call it from `didReceive`. False when the push is not ours. A
    /// tap given twice counts once.
    @MainActor
    @discardableResult
    public static func handle(_ response: UNNotificationResponse) -> Bool {
        guard let notification = NexmailNotification(userInfo: response.notification.request.content.userInfo)
        else { return false }
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return true }
        guard Taps.isNew(response.notification) else { return true }
        if let messageId = notification.messageId { engine.opened(messageId: messageId) }
        app?.finishInBackground()
        Taps.receive(notification)
        return true
    }
}

@MainActor
private enum Taps {
    private static var early: NexmailNotification?
    private static var last: (id: String, date: Date)?

    /// iOS can give the tap that started an app to both its scene and its delegate.
    static func isNew(_ notification: UNNotification) -> Bool {
        let this = (id: notification.request.identifier, date: notification.date)
        if let last, last == this { return false }
        last = this
        return true
    }

    static var handler: ((NexmailNotification) -> Void)? {
        didSet {
            guard let handler, let tap = early else { return }
            early = nil
            handler(tap)
        }
    }

    static func receive(_ notification: NexmailNotification) {
        if let handler { handler(notification) } else { early = notification }
    }
}
#endif
