import os

/// Never given a token, a user ID, a signature or a push's content.
enum Log {
    private static let logger = Logger(subsystem: "ai.nexmail.push", category: "NexmailPush")

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
    }
}
