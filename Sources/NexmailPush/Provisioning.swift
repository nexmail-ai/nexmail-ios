import Foundation

enum Provisioning {
    /// The profile is a signed envelope around a plist, which is plain text.
    static func apnsEnvironment(profile: Data) -> String {
        let text = String(decoding: profile, as: UTF8.self)
        let development = "<key>aps-environment</key>\\s*<string>development</string>"
        return text.range(of: development, options: .regularExpression) == nil ? "production" : "development"
    }
}
