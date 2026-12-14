import Foundation

/// A push sent through nexmail.
public struct NexmailNotification {
    /// nil for a push sent without one, such as a test.
    public let messageId: String?
    public let title: String?
    public let body: String?
    /// Where a tap should go, exactly as it was sent.
    public let url: String?
    /// The `data` it was sent with.
    public let data: [String: Any]

    /// nil when the push did not come from nexmail.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let envelope = userInfo["nexmail"] as? [String: Any] else { return nil }
        messageId = envelope["messageId"] as? String
        url = envelope["url"] as? String
        data = envelope["data"] as? [String: Any] ?? [:]
        let alert = (userInfo["aps"] as? [String: Any])?["alert"]
        title = (alert as? [String: Any])?["title"] as? String
        body = (alert as? [String: Any])?["body"] as? String ?? alert as? String
    }
}
