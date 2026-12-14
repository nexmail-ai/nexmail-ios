#if os(iOS)
import ObjectiveC
import UIKit

/// iOS gives the push token only to the app delegate. This listens in on the two
/// methods it uses, and adds them when the delegate has none. What the delegate
/// already does with them still runs.
@MainActor
enum TokenCallbacks {
    private static var added = false

    static func add(to delegate: UIApplicationDelegate?) {
        guard !added, let delegate = delegate as? NSObject else { return }
        added = true
        listen(delegate, #selector(UIApplicationDelegate.application(_:didRegisterForRemoteNotificationsWithDeviceToken:))) {
            if let token = $0 as? Data { Nexmail.didRegister(deviceToken: token) }
        }
        listen(delegate, #selector(UIApplicationDelegate.application(_:didFailToRegisterForRemoteNotificationsWithError:))) { error in
            guard let error = error as? Error else { return }
            MainActor.assumeIsolated { Nexmail.didFailToRegister(error: error) }
        }
    }

    /// Both methods take the application and one object, and return nothing.
    private typealias Method = @convention(c) (NSObject, Selector, UIApplication, AnyObject) -> Void

    private static func listen(_ delegate: NSObject, _ selector: Selector, _ ours: @escaping (AnyObject) -> Void) {
        guard let type = object_getClass(delegate) else { return }
        let existing = class_getInstanceMethod(type, selector)
            .map { unsafeBitCast(method_getImplementation($0), to: Method.self) }
        // SwiftUI's own delegate hands what it does not have to the app's.
        let forwards = existing == nil && delegate.responds(to: selector)
        let block: @convention(block) (NSObject, UIApplication, AnyObject) -> Void = { delegate, application, value in
            ours(value)
            if let existing {
                existing(delegate, selector, application, value)
            } else if forwards, let target = delegate.forwardingTarget(for: selector) as? NSObject {
                _ = target.perform(selector, with: application, with: value)
            }
        }
        // On this class only: a method it inherits stays as it is for others.
        class_replaceMethod(type, selector, imp_implementationWithBlock(block), "v@:@@")
    }
}
#endif
