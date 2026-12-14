import Foundation

/// What the server is told about this install. The server keeps the stored
/// value for anything nil.
struct Registration: Codable, Equatable {
    var token: String?
    var apnsEnvironment: String?
    var permission: String?
    var appVersion: String?
    var osVersion: String?
    var deviceModel: String?
    var locale: String?
    var timezone: String?
}

/// Who should be signed in here. Only the latest wish is kept, so a login and
/// a logout made offline can never arrive in the wrong order.
struct Person: Codable, Equatable {
    /// nil: nobody.
    var userId: String?
    var signature: String?
    var email: String?
}

/// Something the app said about a person, or that they did. It stays with the
/// person it was made for; nil until somebody logs in.
struct Note: Codable, Equatable {
    enum Kind: Codable, Equatable {
        case traits(firstName: String?, lastName: String?)
        case event(name: String, value: Double?, time: Date)
    }

    var id = UUID().uuidString.lowercased()
    var userId: String?
    var kind: Kind
    /// A JSON object.
    var properties: String?

    var isEvent: Bool {
        if case .event = kind { return true }
        return false
    }

    /// Whether it says the same thing, whenever it was said.
    func repeats(_ other: Note) -> Bool {
        userId == other.userId && kind == other.kind && properties == other.properties
    }
}

struct InstallState: Codable, Equatable {
    var appKey: String
    var installId: String
    var registration = Registration()
    /// What the server last accepted, and when.
    var registered: Registration?
    var registeredAt: Date?
    /// The icon's badge, still to be told to the server.
    var pendingBadge: Int?
    /// Still to be told to the server.
    var pendingPerson: Person?
    var userId: String?
    var email: String?
    var loggedInAt: Date?
    /// What the person did and what the app said about them, still to be sent, oldest first.
    var notes: [Note] = []
    /// What the server last took about the person, so saying it at each start costs nothing.
    var identified: Note?
    var identifiedAt: Date?
    /// Message IDs of opens still to be reported, oldest first.
    var pendingOpens: [String] = []

    init(appKey: String) {
        self.appKey = appKey
        installId = UUID().uuidString.lowercased()
    }

    /// Who is using the app, whether or not the server knows yet.
    var person: String? {
        if let pendingPerson { return pendingPerson.userId }
        return userId
    }
}

enum Loaded {
    case none
    case state(InstallState)
    /// The phone has not been unlocked since it started, so the file is there
    /// but cannot be read. Starting over now would make a second install.
    case locked
}

protocol StateStore: Sendable {
    func load() -> Loaded
    func save(_ state: InstallState)
}

/// One file in the app's own storage. It stays out of backups: a backup put on
/// a second phone would give both the same install.
struct FileStateStore: StateStore {
    let url: URL

    static func standard() -> FileStateStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return FileStateStore(url: base.appendingPathComponent("ai.nexmail.push/state.json"))
    }

    func load() -> Loaded {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? Data(contentsOf: url) else { return .locked }
        guard let state = try? JSONDecoder().decode(InstallState.self, from: data) else { return .none }
        return .state(state)
    }

    func save(_ state: InstallState) {
        do {
            let folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var options: Data.WritingOptions = [.atomic]
            #if os(iOS)
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
            #endif
            try JSONEncoder().encode(state).write(to: url, options: options)
            // On the file each time: an atomic write replaces it.
            var file = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try file.setResourceValues(values)
        } catch {
            Log.error("Could not save the push state")
        }
    }
}
