import Foundation

/// Something to fix in the app or its setup. Being offline is not one: the SDK
/// tries again by itself.
public enum NexmailError: Error, Equatable {
    /// `initialize` was not given an app key (nxa_...).
    case invalidAppKey
    /// A secret API key (nxm_...) is in the app. Revoke it.
    case secretKeyInApp
    /// The user ID is empty, too long, not on one line, or has a space at either end.
    case invalidUserId
    /// The signature is missing, was not made with this app's signing secret, or
    /// does not cover the email.
    case invalidSignature
    /// Properties must be text, numbers, booleans, dates, lists and dictionaries
    /// of those, up to 8 KB together, and a value a finite number.
    case invalidProperties
    /// An event was not kept. `code` says why: a name nexmail or your store
    /// writes itself, or too many different names.
    case eventRefused(name: String, code: String)
    /// nexmail refused a request. `code` says why.
    case refused(code: String)
    /// iOS gave no push token, usually because the app lacks the Push
    /// Notifications capability.
    case noPushToken
}
