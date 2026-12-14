// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "nexmail-ios",
    // macOS is here only so the tests run without a simulator.
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "NexmailPush", targets: ["NexmailPush"]),
        .library(name: "NexmailNotificationService", targets: ["NexmailNotificationService"]),
    ],
    targets: [
        .target(name: "NexmailPush", resources: [.copy("PrivacyInfo.xcprivacy")]),
        .target(name: "NexmailNotificationService"),
        .testTarget(name: "NexmailPushTests", dependencies: ["NexmailPush"]),
    ],
    swiftLanguageModes: [.v5]
)
