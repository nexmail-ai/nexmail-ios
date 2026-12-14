import Foundation

enum Answer: Equatable {
    /// With why each event that was not taken was refused, by its ID.
    case ok(refused: [String: String] = [:])
    /// No connection, a busy server, or one that is down.
    case later(after: TimeInterval?)
    /// Asking again gives the same answer.
    case refused(code: String)
}

protocol Transport: Sendable {
    func post(_ path: String, appKey: String, body: [String: Any]) async -> Answer
}

struct HTTPTransport: Transport {
    static let production = URL(string: "https://api.nexmail.ai/api/v1/push/sdk/")!

    let base: URL
    let session: URLSession

    init(base: URL = HTTPTransport.production) {
        self.base = base
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func post(_ path: String, appKey: String, body: [String: Any]) async -> Answer {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue(appKey, forHTTPHeaderField: "X-Nexmail-App-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse
        else { return .later(after: nil) }
        return Self.answer(
            status: http.statusCode,
            retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
            body: data
        )
    }

    static func answer(status: Int, retryAfter: String?, body: Data) -> Answer {
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        switch status {
        case 200..<300:
            // Without our shape it is someone else's answer, such as a proxy's.
            guard let data = json?["data"] as? [String: Any] else { return .later(after: nil) }
            let refused = (data["rejected"] as? [[String: Any]] ?? []).compactMap { event in
                (event["id"] as? String).map { ($0, event["reason"] as? String ?? "refused") }
            }
            return .ok(refused: Dictionary(refused, uniquingKeysWith: { first, _ in first }))
        case 408, 429, 500...:
            return .later(after: retryAfter.flatMap(TimeInterval.init))
        default:
            guard let code = (json?["error"] as? [String: Any])?["code"] as? String else {
                return .later(after: nil)
            }
            return .refused(code: code)
        }
    }
}

/// The API never redirects, and the app key should go nowhere else.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
