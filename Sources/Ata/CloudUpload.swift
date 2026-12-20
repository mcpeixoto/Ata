import Combine
import Foundation
import Network

/// Which meetings go to the Ata account.
enum CloudScope {
    static let all = "all", categories = "categories", chosen = "chosen"

    /// What was said about this one meeting wins over the setting.
    static func includes(_ m: Meeting, scope: String, categories: [String]) -> Bool {
        if let on = m.cloud?.on { return on }
        switch scope {
        case all: return true
        case Self.categories: return categories.contains(m.categoryValue?.rawValue ?? "")
        default: return false
        }
    }
}

/// Named voices and how many synced meetings each is in. Never a fingerprint.
struct CloudPeople: Codable, Equatable, Sendable {
    struct Person: Codable, Equatable, Sendable {
        var name: String
        var meetings: Int
        var lastSeenLocal: String

        enum CodingKeys: String, CodingKey {
            case name, meetings
            case lastSeenLocal = "last_seen_local"
        }
    }

    var schemaVersion = 1
    var people: [Person]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case people
    }

    /// Only people heard in a meeting that is in the account, in the order the People tab
    /// and the local agent server use. Somebody from a meeting kept out of sync is not named.
    static func build(voices: [Voice], synced: Set<String>) -> CloudPeople {
        var people: [Person] = voices.compactMap { voice in
            let name = CloudMeetingPayload.cut((voice.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                               to: CloudLimits.name)
            let heard = voice.meetingIDs.filter(synced.contains)
            guard !name.isEmpty, !voice.isExcluded, !heard.isEmpty else { return nil }
            let last = heard.count == voice.meetingIDs.count
                ? voice.lastSeen : heard.compactMap { Library.folderName($0).date }.max() ?? voice.firstSeen
            return Person(name: name, meetings: heard.count, lastSeenLocal: CloudTime.local(last))
        }
        people.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        people = Array(people.prefix(CloudLimits.people))
        while ((try? CloudMeetingPayload.encode(CloudPeople(people: people)).count) ?? 0) > CloudLimits.peopleBody {
            people.removeLast(max(1, people.count / 10))
        }
        return CloudPeople(people: people)
    }
}

/// What is left to send, and what the account already has. Meeting folder names and
/// hashes; no text. It survives a quit, so a deletion made offline still reaches the server.
struct CloudQueueFile: Codable, Equatable {
    struct Op: Codable, Equatable {
        enum Kind: String, Codable { case put, delete }
        var kind: Kind
        var id: String
        var attempts = 0
        var notBefore = Date.distantPast
        /// The server says it was deleted then, and the person has asked for it since.
        var after: Date?
        /// Tells this one from one queued for the same meeting while it was being sent.
        var token = UUID()
    }

    struct Sent: Codable, Equatable {
        var fingerprint: String
        var updatedAt: Date
    }

    /// Whose account all of this is about.
    var user: String
    /// The choice of meetings in force, and when it was made or asked for again.
    var choice = ""
    var askedAt = Date.distantPast
    var uploaded: [String: Sent] = [:]
    var signatures: [String: String] = [:]
    var pending: [Op] = []
    /// Refused for what is in them: not sent again until they change.
    var failed: Set<String> = []
    /// Taken out of the account from here, and free to go back if they are wanted again.
    var withdrawn: Set<String> = []
    var people: String?
    /// Deletions queued for other accounts that signed in here before, by user id. Sent only
    /// when that account signs in again, never to anyone else. Optional so that a queue
    /// file from before it existed still reads.
    var parked: [String: [Op]]?
}

/// Sends the text of meetings to the Ata account, one at a time, and only while someone is
/// signed in with sync on. Not iCloud: that is `CloudSync`, and neither needs the other.
///
/// A missing folder never deletes anything from the account: switching iCloud on or off
/// empties the list for a moment. Only a deletion made in Ata, or narrowing what syncs, does.
@MainActor
final class CloudUpload: ObservableObject {
    static let shared = CloudUpload()

    @Published private(set) var progress: (done: Int, total: Int)?
    /// The last try got no answer.
    @Published private(set) var waiting = false
    @Published private(set) var accountFull = false
    @Published private(set) var syncedCount = 0
    @Published private(set) var failedCount = 0

    private let api: AtaCloudAPI
    private let account: AtaAccount
    private let file: URL
    private let defaults: UserDefaults
    private let spacing: TimeInterval
    private let now: () -> Date
    private let signOutLimit: TimeInterval

    private var active = false
    /// Sends by itself. Tests call `drain` instead.
    private var automatic = false
    private var state: CloudQueueFile?
    private var savedState: CloudQueueFile?
    private var draining = false
    private var worker: Task<Void, Never>?
    private var alarm: Task<Void, Never>?
    private var monitor: NWPathMonitor?
    private var pausedUntil = Date.distantPast
    private var silences = 0
    private var peopleChanged = true

    init(api: AtaCloudAPI = AtaCloudHTTP(), account: AtaAccount? = nil,
         file: URL = Paths.supportDir.appendingPathComponent("cloud/queue.json"),
         defaults: UserDefaults = .standard,
         // The server takes 120 calls a minute per account, from all of its devices.
         spacing: TimeInterval = 0.8, now: @escaping () -> Date = Date.init,
         // How long signing out waits for the queued deletions, all of them together.
         signOutLimit: TimeInterval = 10) {
        self.api = api
        self.account = account ?? .shared
        self.file = file
        self.defaults = defaults
        self.spacing = spacing
        self.now = now
        self.signOutLimit = signOutLimit
    }

    // MARK: Starting and stopping

    /// Once, at launch. Does nothing in a build without `AtaCloudURL`.
    func start() {
        guard AtaCloud.isConfigured, !Snapshots.rendering, !Paths.overridden, !active else { return }
        account.applySaved()
        automatic = true
        activate()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.connectionCameBack() }
        }
        monitor.start(queue: .global(qos: .utility))
        self.monitor = monitor
    }

    func activate() {
        active = true
        state = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(CloudQueueFile.self, from: $0) }
        account.onChange = { [weak self] in self?.accountChanged($0) }
        account.beforeSignOut = { [weak self] in await self?.sendDeletesBeforeSignOut(token: $0) }
        if account.user != nil { adopt() }
        publish()
        kick()
    }

    /// The queue is one account's. Someone else's starts empty, with sync off until they
    /// turn it on themselves. The last account's deletions are parked under its id, and
    /// this account's own parked ones, if it was here before, come back.
    private func adopt() {
        guard let user = account.user, state?.user != user.id else { return }
        var parked = state?.parked ?? [:]
        if let old = state {
            defaults.set(false, forKey: Pref.cloudSync)
            let deletes = old.pending.filter { $0.kind == .delete }
            parked[old.user] = deletes.isEmpty ? nil : deletes
        }
        var fresh = CloudQueueFile(user: user.id)
        fresh.pending = (parked.removeValue(forKey: user.id) ?? []).map {
            var op = $0
            op.attempts = 0
            op.notBefore = .distantPast
            return op
        }
        fresh.parked = parked.isEmpty ? nil : parked
        state = fresh
        save()
    }

    private func accountChanged(_ change: AtaAccount.Change) {
        stop()
        switch change {
        case .signedIn:
            adopt()
            kick()
        case .expired:
            // The same person signing in again carries on from here.
            break
        case .signedOut:
            // What the account has is kept, so a meeting deleted here meanwhile can still
            // be deleted there if this person signs in again.
            defaults.set(false, forKey: Pref.cloudSync)
        case .deleted:
            defaults.set(false, forKey: Pref.cloudSync)
            reset()
        }
    }

    private func stop() {
        worker?.cancel()
        worker = nil
        alarm?.cancel()
        alarm = nil
        pausedUntil = .distantPast
        silences = 0
        waiting = false
        accountFull = false
        progress = nil
    }

    /// Forgets everything here about this account. Nothing is asked of the server. Other
    /// accounts' parked deletions stay, for when they sign in again.
    func reset() {
        stop()
        var parked = state?.parked ?? [:]
        if let gone = state?.user { parked[gone] = nil }
        savedState = nil
        if let user = account.user?.id ?? (parked.isEmpty ? nil : state?.user) {
            state = CloudQueueFile(user: user)
            state?.parked = parked.isEmpty ? nil : parked
        } else {
            state = nil
        }
        try? FileManager.default.removeItem(at: file)
        if !parked.isEmpty { save() }
        publish()
    }

    /// Signed in, with sync on.
    private var syncing: Bool { active && account.user != nil && state != nil && defaults.bool(forKey: Pref.cloudSync) }

    private var scope: (scope: String, categories: [String]) {
        (defaults.string(forKey: Pref.cloudScope) ?? CloudScope.all,
         defaults.stringArray(forKey: Pref.cloudCategories) ?? [])
    }

    private func included(_ m: Meeting) -> Bool {
        let s = scope
        return CloudScope.includes(m, scope: s.scope, categories: s.categories)
    }

    // MARK: What changed

    /// After every reload of the list. Looks at file dates off the main thread and queues
    /// what is new, changed, or no longer meant to be in the account.
    @discardableResult
    func libraryChanged(_ meetings: [Meeting]) -> Task<Void, Never>? {
        guard syncing, let user = state?.user else { return nil }
        return Task {
            let found = await Task.detached(priority: .utility) {
                meetings.filter { !$0.isPlaceholder }.map { ($0, CloudMeetingPayload.eligible($0) ? Self.signature($0) : nil) }
            }.value
            guard syncing, state?.user == user else { return }
            reconcile(found)
        }
    }

    private func reconcile(_ found: [(Meeting, String?)]) {
        let s = scope
        let choice = ([s.scope] + s.categories.sorted()).joined(separator: "|")
        if state?.choice != choice {
            state?.choice = choice
            state?.askedAt = now()
        }
        for (m, signature) in found {
            if !included(m) {
                withdraw(m.id)
            } else if let signature, state?.signatures[m.id] != signature {
                state?.signatures[m.id] = signature
                queue(.put, m.id)
            }
        }
        peopleChanged = true
        save()
        kick()
    }

    /// Something in these meetings was just edited here. Waits a little, because notes are
    /// saved while they are typed.
    func touch(_ ids: [String]) {
        guard syncing, !ids.isEmpty else { return }
        for id in Set(ids) { queue(.put, id, notBefore: now().addingTimeInterval(10)) }
        peopleChanged = true
        save()
        kick()
    }

    /// The person deleted this meeting in Ata. Kept even while signed out or with sync off:
    /// the text must not stay behind in the account. Signed in, the deletion always goes,
    /// also for a meeting another device sent; the server takes it for one it never had.
    func deleted(_ id: String) {
        guard active, state != nil else { return }
        if let user = account.user, state?.user == user.id {
            state?.signatures[id] = nil
            state?.failed.remove(id)
            if state?.pending.contains(where: { $0.id == id && $0.kind == .delete }) != true { queue(.delete, id) }
        } else {
            withdraw(id)
        }
        peopleChanged = true
        save()
        kick()
    }

    /// Everything that should sync, from the start: after signing in, or a new choice of
    /// what syncs. What the account already has is not sent again.
    @discardableResult
    func backfill() -> Task<Void, Never>? {
        guard syncing else { return nil }
        state?.askedAt = now()
        state?.signatures = [:]
        return Task {
            let all = await Task.detached(priority: .utility) { Library.loadAll() }.value
            await libraryChanged(all)?.value
        }
    }

    private func withdraw(_ id: String) {
        state?.signatures[id] = nil
        state?.failed.remove(id)
        // A queued upload may be on its way right now.
        guard state?.uploaded[id] != nil || state?.pending.contains(where: { $0.id == id }) == true else { return }
        if state?.pending.contains(where: { $0.id == id && $0.kind == .delete }) == true { return }
        queue(.delete, id)
    }

    private func queue(_ kind: CloudQueueFile.Op.Kind, _ id: String, notBefore: Date = .distantPast) {
        state?.failed.remove(id)
        state?.pending.removeAll { $0.id == id }
        state?.pending.append(.init(kind: kind, id: id, notBefore: notBefore))
    }

    /// The dates of the files the text comes from. transcript.md is never read, but a new
    /// name redraws it, so its date says when names changed.
    private nonisolated static func dates(_ m: Meeting) -> [Date?] {
        [m.metaURL, m.storedTranscriptURL, m.transcriptURL, m.speakersURL, m.notesURL].map {
            (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date
        }
    }

    nonisolated static func signature(_ m: Meeting) -> String {
        dates(m).map { $0.map { String($0.timeIntervalSince1970) } ?? "-" }.joined(separator: " ")
    }

    // MARK: Sending

    private func connectionCameBack() {
        guard waiting else { return }
        pausedUntil = .distantPast
        kick()
    }

    private func kick() {
        publish()
        guard automatic, active, account.user != nil, worker == nil else { return }
        worker = Task { [weak self] in
            await self?.drain()
            guard !Task.isCancelled else { return }
            self?.worker = nil
            self?.setAlarm()
        }
    }

    private func setAlarm() {
        alarm?.cancel()
        alarm = nil
        guard let next = waitingOps.map(\.notBefore).min() else { return }
        let seconds = max(1, max(next, pausedUntil).timeIntervalSince(now()))
        alarm = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.kick()
        }
    }

    /// Deletions go even with sync off; uploads don't.
    private var waitingOps: [CloudQueueFile.Op] {
        (state?.pending ?? []).filter { $0.kind == .delete || syncing }
    }

    /// Sends everything that is due.
    func drain() async {
        guard active, !draining else { return }
        draining = true
        defer {
            draining = false
            publish()
        }
        while !Task.isCancelled, pausedUntil <= now(), let user = account.user, state?.user == user.id {
            let due = waitingOps.filter { $0.notBefore <= now() }
            guard let op = due.first(where: { $0.kind == .delete }) ?? due.first else {
                await sendPeople()
                return
            }
            publish()
            // The keychain can refuse while the device is locked.
            guard let token = account.token() else { pause(60); return }
            if op.kind == .delete { await sendDelete(op, token: token) } else { await sendPut(op, token: token) }
        }
    }

    /// Just before signing out: sends the queued deletions while the token still works, for
    /// `signOutLimit` seconds at most. What isn't sent stays for this account's next sign-in.
    func sendDeletesBeforeSignOut(token: String) async {
        stop()
        guard active, let user = account.user, state?.user == user.id,
              state?.pending.contains(where: { $0.kind == .delete }) == true else { return }
        let limit = signOutLimit
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.sendDeletes(token: token, user: user.id) }
            group.addTask { try? await Task.sleep(for: .seconds(limit)) }
            await group.next()
            group.cancelAll()
        }
    }

    private func sendDeletes(token: String, user: String) async {
        while !Task.isCancelled, account.user?.id == user, state?.user == user,
              let op = state?.pending.first(where: { $0.kind == .delete }) {
            await sendDelete(op, token: token)
            // Not sent: offline, refused or cancelled. The rest would fare no better.
            if state?.pending.contains(where: { $0.token == op.token }) == true { return }
        }
    }

    private func sendDelete(_ op: CloudQueueFile.Op, token: String) async {
        guard let id = CloudMeetingPayload.sendableID(op.id) else { finish(op); return }
        do {
            try await api.deleteMeeting(id: id, token: token)
            answered()
            guard account.user != nil else { return }
            state?.uploaded[op.id] = nil
            state?.withdrawn.insert(op.id)
            finish(op)
        } catch {
            refused(op, error, token: token)
        }
        await breathe()
    }

    private func sendPut(_ op: CloudQueueFile.Op, token: String) async {
        let time = now()
        let built = await Task.detached(priority: .utility) { () -> (Meeting, CloudMeetingPayload.Result, Date)? in
            guard let m = Library.load(op.id) else { return nil }
            return (m, CloudMeetingPayload.build(m, now: time), Self.dates(m).compactMap { $0 }.max() ?? time)
        }.value
        // Replaced, signed out or switched off while the files were read.
        guard syncing, state?.pending.contains(op) == true else { return }
        guard let (m, result, filesDate) = built else { finish(op); return }
        if m.isPlaceholder { later(op, 600); return }
        guard included(m) else {
            withdraw(op.id)
            finish(op)
            return
        }
        var meeting: CloudMeeting
        switch result {
        case .notYet: later(op, 600); return
        case .nothing: finish(op); return
        case .ready(let c): meeting = c
        }

        let fingerprint = CloudMeetingPayload.fingerprint(meeting)
        let sent = state?.uploaded[op.id]
        if sent?.fingerprint == fingerprint { finish(op); return }

        // The date of the newest file, not of sending it: a device whose iCloud copy is
        // behind then loses to the one with the newer text. The server keeps the newest.
        var stamp = min(filesDate, time)
        for floor in [sent?.updatedAt, op.after].compactMap({ $0 }) where stamp <= floor {
            stamp = max(time, floor.addingTimeInterval(0.002))
        }
        meeting.updatedAt = CloudTime.iso(stamp)
        guard let body = try? CloudMeetingPayload.encode(meeting) else { fail(op); return }
        do {
            try await api.putMeeting(body, id: meeting.id, token: token)
            answered()
            guard account.user != nil else { return }
            accountFull = false
            state?.uploaded[op.id] = .init(fingerprint: fingerprint, updatedAt: stamp)
            state?.withdrawn.remove(op.id)
            peopleChanged = true
            finish(op)
        } catch CloudError.refused(409, "stale", let newer) {
            // Another device sent a later version. Ours goes again once it changes here.
            answered()
            state?.uploaded[op.id] = .init(fingerprint: fingerprint, updatedAt: newer.flatMap(CloudTime.date) ?? stamp)
            finish(op)
        } catch CloudError.refused(409, "deleted", let when) {
            answered()
            let deletedAt = when.flatMap(CloudTime.date) ?? time
            let wanted = deletedAt < (state?.askedAt ?? .distantPast) || state?.withdrawn.contains(op.id) == true
            if op.after == nil, wanted, let i = state?.pending.firstIndex(of: op) {
                state?.pending[i].after = deletedAt
                save()
            } else {
                // Deleted on another device. Its folder goes from here when iCloud says so.
                state?.uploaded[op.id] = nil
                finish(op)
            }
        } catch {
            refused(op, error, token: token)
        }
        await breathe()
    }

    private func sendPeople() async {
        guard syncing, peopleChanged, let state, let token = account.token() else { return }
        peopleChanged = false
        let synced = Set(state.uploaded.keys)
        let built = await Task.detached(priority: .utility) { () -> CloudPeople? in
            let library = VoiceLibrary(persist: false)
            // Part of the list would replace all of it.
            guard !library.loadFailed, library.unreadable.isEmpty else { return nil }
            return CloudPeople.build(voices: library.voices, synced: synced)
        }.value
        guard syncing, let built, !(built.people.isEmpty && state.people == nil) else { return }
        let fingerprint = CloudMeetingPayload.digest(built)
        guard fingerprint != state.people, let body = try? CloudMeetingPayload.encode(built) else { return }
        do {
            try await api.putPeople(body, token: token)
            answered()
        } catch CloudError.refused(let status, _, _) where status == 400 || status == 413 {
            // It would be refused again. The next change to the list tries.
        } catch CloudError.refused(401, _, _) {
            account.sessionExpired(token: token)
            return
        } catch {
            // With the next meeting, or the next launch.
            peopleChanged = true
            return
        }
        guard account.user != nil else { return }
        self.state?.people = fingerprint
        save()
    }

    // MARK: Answers

    private func answered() {
        silences = 0
        waiting = false
    }

    private func refused(_ op: CloudQueueFile.Op, _ error: Error, token: String) {
        guard !(error is CancellationError), account.user != nil else { return }
        guard case CloudError.refused(let status, let code, _) = error else {
            waiting = true
            silences += 1
            pause(Self.backoff(silences - 1))
            return
        }
        answered()
        switch (status, code) {
        case (401, _):
            account.sessionExpired(token: token)
        case (429, _):
            pause(60)
        case (413, "quota_exceeded"):
            accountFull = true
            later(op, 6 * 3600)
        case (400, _), (413, _), (422, _):
            fail(op)
        default:
            later(op, Self.backoff(op.attempts))
        }
    }

    static func backoff(_ attempts: Int) -> TimeInterval { min(60 * pow(2, Double(min(attempts, 10))), 3600) }

    private func pause(_ seconds: TimeInterval) { pausedUntil = now().addingTimeInterval(seconds) }

    private func later(_ op: CloudQueueFile.Op, _ seconds: TimeInterval) {
        guard let i = state?.pending.firstIndex(where: { $0.token == op.token }) else { return }
        state?.pending[i].attempts += 1
        state?.pending[i].notBefore = now().addingTimeInterval(seconds)
        save()
    }

    private func fail(_ op: CloudQueueFile.Op) {
        if op.kind == .put { state?.failed.insert(op.id) }
        finish(op)
    }

    /// Done with `op`, but not with one queued for the same meeting since.
    private func finish(_ op: CloudQueueFile.Op) {
        state?.pending.removeAll { $0.token == op.token }
        save()
    }

    private func breathe() async {
        guard spacing > 0 else { return }
        try? await Task.sleep(for: .seconds(spacing))
    }

    // MARK: State

    private func save() {
        guard let state, state != savedState else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            savedState = state
        } catch {
            NSLog("Ata: could not save the upload queue: \(error.localizedDescription)")
        }
    }

    private func publish() {
        syncedCount = state?.uploaded.count ?? 0
        failedCount = state?.failed.count ?? 0
        let left = syncing ? (state?.pending.filter { $0.kind == .put }.map(\.id) ?? []) : []
        if left.isEmpty {
            progress = nil
        } else {
            let done = state?.uploaded.keys.filter { !left.contains($0) }.count ?? 0
            progress = (done, done + left.count)
        }
    }

    /// One line for Settings. Nil with nothing to say.
    var status: String? {
        guard syncing else { return nil }
        if accountFull { return L("Your Ata account is full. New meetings are not synced.") }
        if let progress {
            return waiting ? L("Waiting for a connection…")
                : L("Syncing %d of %d meetings…", min(progress.done + 1, progress.total), progress.total)
        }
        if failedCount == 1 { return L("1 meeting could not be synced. Ata will try again when it changes.") }
        if failedCount > 1 { return L("%d meetings could not be synced. Ata will try again when they change.", failedCount) }
        return syncedCount == 1 ? L("1 meeting synced") : L("%d meetings synced", syncedCount)
    }
}
