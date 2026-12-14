import Foundation

/// The app's properties as the JSON they are kept and sent as.
enum Properties {
    static let largest = 8 * 1024

    /// nil when JSON cannot hold them or they are too large.
    static func json(_ properties: [String: Any]) -> String? {
        guard let plain = plain(properties), JSONSerialization.isValidJSONObject(plain),
              let data = try? JSONSerialization.data(withJSONObject: plain, options: [.sortedKeys]),
              data.count <= largest
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func object(_ json: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(json.utf8))
    }

    static func iso(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private static func plain(_ value: Any) -> Any? {
        switch value {
        case let date as Date:
            return iso(date)
        case let list as [Any]:
            let items = list.compactMap(plain)
            return items.count == list.count ? items : nil
        case let object as [String: Any]:
            let items = object.compactMapValues(plain)
            return items.count == object.count ? items : nil
        case is String, is NSNumber, is NSNull:
            return value
        default:
            return nil
        }
    }
}
