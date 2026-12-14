import Foundation

let sdkVersion = "0.1.0"

/// Keeps the server in step with this install. Callers change the stored state,
/// at once and in order; one loop then sends whatever the server lacks, and
/// tries again until it has it.
final class Engine: @unchecked Sendable {
    static let refreshEvery: TimeInterval = 24 * 60 * 60
    static let opensKept = 50
    static let notesKept = 500
    /// What the server takes at once.
    static let eventsTogether = 25
    /// The first event goes at once; those soon after it go together.
    static let eventsEvery: TimeInterval = 5
    static let longestWait: TimeInterval = 300

    private let store: StateStore
    private let transport: Transport
    private let now: @Sendable () -> Date
    private let report: @Sendable (NexmailError) -> Void

    private let lock = NSLock()
    // All below are read and written under the lock.
    private var appKey: String?
    private var state: InstallState?
    /// Changes made before the state could be read.
    private var waiting: [(inout InstallState) -> Void] = []
    private var loop: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var failures = 0
    private var notBefore: Date?
    /// The server refused the app itself; only a new start or foreground asks again.
    private var halted = false
    /// What people do waits on its own, so it never holds up a login or a logout.
    private var notesAfter: Date?
    private var notesFailures = 0

    init(
        store: StateStore,
        transport: Transport,
        now: @escaping @Sendable () -> Date = { Date() },
        report: @escaping @Sendable (NexmailError) -> Void
    ) {
        self.store = store
        self.transport = transport
        self.now = now
        self.report = report
    }

    // MARK: What the app asks for

    @discardableResult
    func start(appKey given: String) -> Bool {
        let key = given.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.hasPrefix("nxm_") {
            report(.secretKeyInApp)
            return false
        }
        guard key.range(of: "^nxa_[A-Za-z0-9]{32}$", options: .regularExpression) != nil else {
            report(.invalidAppKey)
            return false
        }
        lock.withLock {
            if appKey != key { state = nil }
            appKey = key
        }
        resume()
        return true
    }

    /// On start, and each time the app comes to the front.
    func resume() {
        lock.withLock {
            halted = false
            if notesFailures == 0 { notesAfter = nil }
            open()
        }
        kick()
    }

    /// Everything but the token, which comes on its own.
    func update(describing phone: Registration) {
        edit { state in
            let token = state.registration.token
            state.registration = phone
            state.registration.token = token
        }
    }

    func setToken(_ token: String) {
        edit { $0.registration.token = token }
    }

    func badgeCleared() {
        edit { $0.pendingBadge = 0 }
    }

    func login(userId: String, signature: String?, email: String? = nil) {
        guard !userId.isEmpty, userId.unicodeScalars.count <= 255,
              !userId.unicodeScalars.contains(where: { $0 == "\0" || $0 == "\n" }),
              userId.trimmingCharacters(in: .whitespacesAndNewlines) == userId
        else { return report(.invalidUserId) }
        let now = self.now()
        edit { state in
            // What was done before signing in was done by whoever signs in.
            for i in state.notes.indices where state.notes[i].userId == nil { state.notes[i].userId = userId }
            // Apps call login at every start; once a day is enough.
            if state.pendingPerson == nil, state.userId == userId, state.email == email,
               let at = state.loggedInAt, Self.fresh(at, now) { return }
            state.pendingPerson = Person(userId: userId, signature: signature, email: email)
        }
    }

    func identify(firstName: String?, lastName: String?, properties: [String: Any]) {
        guard let json = Properties.json(properties) else { return report(.invalidProperties) }
        let now = self.now()
        edit { state in
            let note = Note(
                userId: state.person,
                kind: .traits(firstName: firstName, lastName: lastName),
                properties: properties.isEmpty ? nil : json
            )
            // Apps say this at every start too.
            if let last = state.notes.last(where: { !$0.isEvent }) {
                if last.repeats(note) { return }
            } else if let last = state.identified, last.repeats(note), let at = state.identifiedAt,
                      Self.fresh(at, now) {
                return
            }
            Self.keep(note, &state)
        }
    }

    func track(_ name: String, properties: [String: Any], value: Double?) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return report(.eventRefused(name: name, code: "invalid_metric")) }
        guard let json = Properties.json(properties), value?.isFinite ?? true
        else { return report(.invalidProperties) }
        let event = Note.Kind.event(name: name, value: value, time: now())
        edit { state in
            Self.keep(Note(userId: state.person, kind: event, properties: properties.isEmpty ? nil : json), &state)
        }
    }

    private static func keep(_ note: Note, _ state: inout InstallState) {
        state.notes = Array((state.notes + [note]).suffix(notesKept))
    }

    func logout() {
        edit { state in
            if state.pendingPerson == nil, state.userId == nil { return }
            state.pendingPerson = Person(userId: nil, signature: nil)
        }
    }

    /// The app is leaving the screen: send now what was waiting for company.
    func flush() {
        lock.withLock { if notesFailures == 0 { notesAfter = nil } }
        kick()
    }

    func opened(messageId: String) {
        edit { state in
            guard !state.pendingOpens.contains(messageId) else { return }
            state.pendingOpens = Array((state.pendingOpens + [messageId]).suffix(Self.opensKept))
        }
    }

    /// Returns once everything that can be sent now has been.
    func settle() async {
        while let running = lock.withLock({ loop }) { await running.value }
    }

    // MARK: State

    private func edit(_ change: @escaping (inout InstallState) -> Void) {
        lock.withLock {
            open()
            if state == nil {
                waiting.append(change)
            } else {
                mutate(change)
            }
        }
        kick()
    }

    /// Under the lock. Reads the state once it can be read, then applies what waited.
    private func open() {
        guard let appKey, state == nil else { return }
        switch store.load() {
        case .locked:
            return
        case .state(let saved) where saved.appKey == appKey:
            state = saved
        case .state, .none:
            state = InstallState(appKey: appKey)
        }
        let changes = waiting
        waiting = []
        mutate { state in changes.forEach { $0(&state) } }
    }

    /// Under the lock.
    private func mutate(_ change: (inout InstallState) -> Void) {
        guard var next = state else { return }
        change(&next)
        guard next != state || next.registeredAt == nil else { return }
        state = next
        store.save(next)
    }

    private static func fresh(_ date: Date, _ now: Date) -> Bool {
        // A date ahead of the clock is a clock that was wrong.
        (0..<refreshEvery).contains(now.timeIntervalSince(date))
    }

    // MARK: Sending

    private enum Step {
        case register(Registration, badge: Int?)
        case person(Person)
        case opened(String)
        case notes([Note])

        var notes: [Note] {
            if case .notes(let notes) = self { return notes }
            return []
        }
    }

    private func next() -> (InstallState, Step)? {
        lock.withLock {
            guard !halted, let state else { return nil }
            let known = state.registeredAt.map { Self.fresh($0, now()) } ?? false
            if !known || state.registration != state.registered || state.pendingBadge != nil {
                return (state, .register(state.registration, badge: state.pendingBadge))
            }
            let notes = due(state)
            if let person = state.pendingPerson {
                // What the last person did goes out while they are still signed in.
                if person.userId != state.userId, let notes { return (state, .notes(notes)) }
                return (state, .person(person))
            }
            if let open = state.pendingOpens.first { return (state, .opened(open)) }
            return notes.map { (state, .notes($0)) }
        }
    }

    /// Under the lock. The next notes of the person signed in, when it is time
    /// for them: one of traits, or events together.
    private func due(_ state: InstallState) -> [Note]? {
        guard let userId = state.userId else { return nil }
        let theirs = state.notes.filter { $0.userId == userId }
        guard let first = theirs.first else { return nil }
        let inHurry = notesFailures == 0
            && (state.pendingPerson != nil || !first.isEvent || theirs.count >= Self.eventsTogether)
        guard inHurry || notesAfter.map({ now() >= $0 }) ?? true else { return nil }
        return first.isEvent ? Array(theirs.prefix { $0.isEvent }.prefix(Self.eventsTogether)) : [first]
    }

    private func kick() {
        lock.withLock {
            guard loop == nil, state != nil, notBefore.map({ now() >= $0 }) ?? true else { return }
            loop = Task { [weak self] in await self?.run() }
        }
    }

    private func run() async {
        var registeredAgain = false
        while let (state, step) = next() {
            let answer = await send(step, state)
            switch answer {
            case .ok(let refused):
                for case let (code?, .event(name, _, _)) in step.notes.map({ (refused[$0.id], $0.kind) }) {
                    report(.eventRefused(name: name, code: code))
                }
                lock.withLock {
                    failures = 0
                    notBefore = nil
                    mutate { self.accept(step, &$0) }
                }
            case .later(let after) where !step.notes.isEmpty:
                // Only these wait: a logout must not.
                lock.withLock {
                    notesFailures += 1
                    holdNotes(max(after ?? 0, Self.backoff(notesFailures)))
                }
            case .later(let after):
                wait(after)
                // The rest waits for the retry, or for the app's next change.
                return lock.withLock { loop = nil }
            case .refused(code: "not_registered") where !registeredAgain:
                // The server no longer has this install.
                registeredAgain = true
                lock.withLock {
                    mutate {
                        $0.registeredAt = nil
                        $0.loggedInAt = nil
                    }
                }
            case .refused(code: "not_logged_in") where !step.notes.isEmpty:
                // They are sent once the app logs the person in again.
                lock.withLock {
                    mutate {
                        $0.userId = nil
                        $0.loggedInAt = nil
                    }
                }
            case .refused(let code):
                refuse(step, code)
            }
        }
        finish()
    }

    private func finish() {
        lock.withLock { loop = nil }
        // A change made after the last look still gets its turn.
        if next() != nil { kick() }
    }

    private func send(_ step: Step, _ state: InstallState) async -> Answer {
        var body: [String: Any] = ["installId": state.installId]
        let path: String
        switch step {
        case .register(let registration, let badge):
            path = "register"
            body["platform"] = "ios"
            body["sdkVersion"] = sdkVersion
            body["token"] = registration.token
            body["apnsEnvironment"] = registration.apnsEnvironment
            body["permission"] = registration.permission
            body["appVersion"] = registration.appVersion
            body["osVersion"] = registration.osVersion
            body["deviceModel"] = registration.deviceModel
            body["locale"] = registration.locale
            body["timezone"] = registration.timezone
            body["badge"] = badge
        case .person(let person):
            path = person.userId == nil ? "logout" : "login"
            body["userId"] = person.userId
            body["signature"] = person.signature
            body["email"] = person.email
        case .opened(let messageId):
            path = "opened"
            body["messageId"] = messageId
        case .notes(let notes):
            body["userId"] = state.userId
            path = describe(notes, &body)
        }
        return await transport.post(path, appKey: state.appKey, body: body)
    }

    private func describe(_ notes: [Note], _ body: inout [String: Any]) -> String {
        if case .traits(let firstName, let lastName)? = notes.first?.kind {
            body["firstName"] = firstName
            body["lastName"] = lastName
            body["properties"] = notes[0].properties.flatMap(Properties.object)
            return "identify"
        }
        body["sentAt"] = Properties.iso(now())
        body["events"] = notes.compactMap { note -> [String: Any]? in
            guard case .event(let name, let value, let time) = note.kind else { return nil }
            var event: [String: Any] = ["id": note.id, "name": name, "time": Properties.iso(time)]
            event["value"] = value
            event["properties"] = note.properties.flatMap(Properties.object)
            return event
        }
        return "events"
    }

    private func accept(_ step: Step, _ state: inout InstallState) {
        switch step {
        case .register(let registration, let badge):
            state.registered = registration
            state.registeredAt = now()
            if state.pendingBadge == badge { state.pendingBadge = nil }
        case .person(let person):
            // Kept when the app asked for something else in the meantime.
            if state.pendingPerson == person { state.pendingPerson = nil }
            state.userId = person.userId
            state.email = person.email
            state.loggedInAt = person.userId == nil ? nil : now()
        case .opened(let messageId):
            state.pendingOpens.removeAll { $0 == messageId }
        case .notes(let notes):
            Self.forget(notes, &state)
            notesFailures = 0
            if notes[0].isEvent {
                holdNotes(Self.eventsEvery)
            } else {
                state.identified = notes[0]
                state.identifiedAt = now()
            }
        }
    }

    private static func forget(_ notes: [Note], _ state: inout InstallState) {
        let ids = Set(notes.map(\.id))
        state.notes.removeAll { ids.contains($0.id) }
    }

    private func refuse(_ step: Step, _ code: String) {
        lock.withLock {
            switch step {
            case _ where code == "unauthorized" || code == "secret_key_in_app":
                halted = true
            case .register:
                halted = true
            case .person(let person):
                mutate { state in
                    guard state.pendingPerson == person else { return }
                    // Someone else is using the phone now, so the last person's
                    // pushes must stop even though this login failed.
                    let leaves = person.userId != nil && state.userId != nil && state.userId != person.userId
                    state.pendingPerson = leaves ? Person(userId: nil, signature: nil) : nil
                }
            case .opened(let messageId):
                mutate { $0.pendingOpens.removeAll { $0 == messageId } }
            case .notes(let notes):
                mutate { Self.forget(notes, &$0) }
            }
        }
        switch code {
        case "unauthorized": report(.invalidAppKey)
        case "secret_key_in_app": report(.secretKeyInApp)
        case "invalid_signature": report(.invalidSignature)
        default: report(.refused(code: code))
        }
    }

    /// Doubles from 2 seconds to 5 minutes, or as long as the server asked for.
    private func wait(_ after: TimeInterval?) {
        lock.withLock {
            failures += 1
            let delay = max(after ?? 0, Self.backoff(failures))
            // Held to only when the server asked: a new change may try at once.
            notBefore = after.map { now().addingTimeInterval($0) }
            retry?.cancel()
            retry = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(min(delay, 3600) * 1_000_000_000))
                if !Task.isCancelled { self?.kick() }
            }
        }
    }

    private static func backoff(_ failures: Int) -> TimeInterval {
        min(pow(2, Double(min(failures, 10))), longestWait) * Double.random(in: 0.75...1.25)
    }

    /// Under the lock.
    private func holdNotes(_ seconds: TimeInterval) {
        let delay = min(seconds, 3600)
        notesAfter = now().addingTimeInterval(delay)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((delay + 0.1) * 1_000_000_000))
            self?.kick()
        }
    }
}
