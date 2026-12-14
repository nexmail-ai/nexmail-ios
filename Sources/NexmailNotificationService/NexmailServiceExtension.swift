#if os(iOS)
import UniformTypeIdentifiers
import UserNotifications

/// Shows the image of a push. Add a Notification Service Extension target and
/// make its class a subclass of this one, with nothing in it.
open class NexmailServiceExtension: UNNotificationServiceExtension {
    private static let largestImage = 10 * 1024 * 1024

    private let lock = NSLock()
    private var deliver: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?
    private var download: URLSessionDownloadTask?

    open override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let envelope = request.content.userInfo["nexmail"] as? [String: Any]
        guard let address = envelope?["imageUrl"] as? String,
              let url = URL(string: address), url.scheme?.lowercased() == "https",
              let copy = request.content.mutableCopy() as? UNMutableNotificationContent
        else { return contentHandler(request.content) }

        lock.lock()
        deliver = contentHandler
        content = copy
        lock.unlock()

        download = URLSession.shared.downloadTask(with: url) { [weak self] file, response, _ in
            self?.finish(with: file.flatMap { Self.attachment(file: $0, response: response) })
        }
        download?.resume()
    }

    /// iOS is about to give up: show the push without its image.
    open override func serviceExtensionTimeWillExpire() {
        download?.cancel()
        finish(with: nil)
    }

    private func finish(with image: UNNotificationAttachment?) {
        lock.lock()
        let (deliver, content) = (self.deliver, self.content)
        self.deliver = nil
        lock.unlock()
        guard let deliver, let content else { return }
        if let image { content.attachments = [image] }
        deliver(content)
    }

    private static func attachment(file: URL, response: URLResponse?) -> UNNotificationAttachment? {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let mime = http.mimeType, let type = UTType(mimeType: mime), type.conforms(to: .image),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= largestImage
        else { return nil }
        // iOS tells the type by the file's extension.
        let named = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(for: type)
        do {
            try FileManager.default.moveItem(at: file, to: named)
            return try UNNotificationAttachment(identifier: "image", url: named)
        } catch {
            return nil
        }
    }
}
#endif
