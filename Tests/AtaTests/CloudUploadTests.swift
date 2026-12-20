@testable import Ata
import XCTest

/// The queue that sends meetings to an Ata account, against a fake server.
@MainActor
final class CloudUploadTests: XCTestCase {
    private var root: URL!
    private var api: FakeCloud!
    private var tokens: MemoryTokens!
    private var account: AtaAccount!
    private var defaults: UserDefaults!
    private var suite = ""
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var made: [URL] = []

    private var queueFile: URL { root.appendingPathComponent("cloud/queue.json") }

    override func setUp() async throws {
        FilesTests.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ata-upload-\(UUID().uuidString)", isDirectory: true)
        suite = "ata-upload-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        api = FakeCloud()
        tokens = MemoryTokens()
        account = AtaAccount(api: api, tokens: tokens, fileURL: root.appendingPathComponent("account.json"),
                             device: CloudDevice(name: "Test", platform: "mac"), metrics: defaults)
        await signIn()
        defaults.set(true, forKey: Pref.cloudSync)
    }

    override func tearDown() async throws {
        ([root] + made).forEach { try? FileManager.default.removeItem(at: $0) }
        made = []
        defaults.removePersistentDomain(forName: suite)
    }

    private func signIn() async {
        await account.startEmail("me@example.com")
        await account.verify(code: "123456")
        api.calls = []
    }

    private func make(signOutLimit: TimeInterval = 10) -> CloudUpload {
        let upload = CloudUpload(api: api, account: account, file: queueFile, defaults: defaults, spacing: 0,
                                 now: { [unowned self] in clock }, signOutLimit: signOutLimit)
        upload.activate()
        return upload
    }

    /// A transcribed meeting on disk. Its files carry the test clock's time.
    private func meeting(_ text: String = "Hello", category: String? = nil) throws -> Meeting {
        var m = try Meeting.new(app: "Zoom")
        made.append(m.dir)
        m.status = .done
        m.category = category.map { CategoryTag(value: $0, manual: true, at: clock) }
        Library.save(m)
        try write(text, to: m)
        return try XCTUnwrap(Library.load(m.id))
    }

    private func write(_ text: String, to m: Meeting) throws {
        try StoredTranscript(segments: [.init(start: 0, end: 1_000, text: text, speaker: "me")],
                             coarse: false, summary: nil, engine: "local", model: "m").save(to: m.storedTranscriptURL)
        for url in [m.metaURL, m.storedTranscriptURL] {
            try FileManager.default.setAttributes([.modificationDate: clock], ofItemAtPath: url.path)
        }
    }

    private func sync(_ upload: CloudUpload, _ meetings: [Meeting]) async {
        await upload.libraryChanged(meetings)?.value
        await upload.drain()
    }

    private func pending() throws -> [CloudQueueFile.Op] {
        try JSONDecoder().decode(CloudQueueFile.self, from: Data(contentsOf: queueFile)).pending
    }

    // MARK: What syncs

    func testTheScopeTable() throws {
        var work = Meeting(id: "a", startedAt: clock, app: nil, status: .done)
        work.category = CategoryTag(value: "work", manual: true, at: clock)
        let none = Meeting(id: "b", startedAt: clock, app: nil, status: .done)
        func includes(_ m: Meeting, _ scope: String, _ categories: [String] = []) -> Bool {
            CloudScope.includes(m, scope: scope, categories: categories)
        }
        XCTAssertTrue(includes(none, "all"))
        XCTAssertTrue(includes(work, "categories", ["work"]))
        XCTAssertFalse(includes(work, "categories", ["personal", ""]))
        XCTAssertTrue(includes(none, "categories", [""]))
        XCTAssertFalse(includes(work, "chosen"))
        XCTAssertFalse(includes(work, "something newer"))
        var chosen = none
        chosen.cloud = CloudTag(on: true, at: clock)
        XCTAssertTrue(includes(chosen, "chosen"))
        chosen.cloud = CloudTag(on: false, at: clock)
        XCTAssertFalse(includes(chosen, "all"))
        chosen.cloud = CloudTag(on: nil, at: clock)
        XCTAssertTrue(includes(chosen, "all"))
    }

    func testNothingIsSentUntilSyncIsTurnedOn() async throws {
        defaults.removeObject(forKey: Pref.cloudSync)
        let upload = make()
        let m = try meeting()
        await sync(upload, [m])
        upload.touch([m.id])
        await upload.backfill()?.value
        clock += 60
        await upload.drain()
        XCTAssertEqual(api.calls, [])
        XCTAssertNil(upload.status)
    }

    func testTheSharedQueueDoesNothingInThisBuild() {
        CloudUpload.shared.start()
        CloudUpload.shared.touch(["a"])
        CloudUpload.shared.deleted("a")
        XCTAssertNil(CloudUpload.shared.libraryChanged([]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: Paths.supportDir.appendingPathComponent("cloud").path))
    }

    func testAMeetingIsSentOnceAndAgainWhenItChanges() async throws {
        let upload = make()
        let m = try meeting()
        await sync(upload, [m])
        XCTAssertEqual(api.puts.map(\.id), [m.id])
        XCTAssertEqual(api.puts.first?.meeting.updatedAt, CloudTime.iso(clock), "the files' date")
        XCTAssertEqual(upload.syncedCount, 1)

        // Saved again with the same text, then with another.
        clock += 100
        try write("Hello", to: m)
        await sync(upload, [m])
        XCTAssertEqual(api.puts.count, 1)
        clock += 100
        try write("Goodbye", to: m)
        await sync(upload, [m])
        XCTAssertEqual(api.puts.last?.meeting.transcript.first?.text, "Goodbye")
        XCTAssertEqual(api.puts.count, 2)
    }

    func testTheExampleIsNeverQueued() async throws {
        let upload = make()
        var m = try meeting()
        m.isSample = true
        Library.save(m)
        await sync(upload, [m])
        upload.touch([m.id])
        clock += 60
        await upload.drain()
        XCTAssertEqual(api.calls, [])
    }

    // MARK: Deleting

    func testAMissingFolderDeletesNothing() async throws {
        let upload = make()
        let m = try meeting()
        await sync(upload, [m])
        try FileManager.default.removeItem(at: m.dir)
        await sync(upload, [])
        upload.touch([m.id])
        clock += 60
        await upload.drain()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("delete") }, [])
        XCTAssertEqual(upload.syncedCount, 1)
    }

    func testADeletionInAtaIsAlwaysSentWhileSignedIn() async throws {
        let upload = make()
        let m = try meeting()
        // Sent from another device, or before this one kept a queue: still deleted there.
        upload.deleted("2026-01-01 10.00 Zoom")
        await upload.drain()
        XCTAssertEqual(api.calls, ["delete 2026-01-01 10.00 Zoom"])

        await sync(upload, [m])
        defaults.set(false, forKey: Pref.cloudSync)
        upload.deleted(m.id)
        await upload.drain()
        XCTAssertEqual(api.calls.last, "delete \(m.id)", "also with sync off")
        XCTAssertEqual(upload.syncedCount, 0)
    }

    func testADeletionWhileTheMeetingIsBeingSentStillGoes() async throws {
        let upload = make()
        let m = try meeting()
        api.during = { [api] in
            api?.during = nil
            upload.deleted(m.id)
        }
        await sync(upload, [m])
        XCTAssertEqual(api.calls.filter { $0 != "people" }, ["put \(m.id)", "delete \(m.id)"])
        XCTAssertEqual(upload.syncedCount, 0)
    }

    func testNarrowingWhatSyncsRemovesItAndWideningBringsItBack() async throws {
        let upload = make()
        let work = try meeting(category: "work"), personal = try meeting(category: "personal")
        await sync(upload, [work, personal])
        XCTAssertEqual(upload.syncedCount, 2)

        clock += 60
        defaults.set(CloudScope.categories, forKey: Pref.cloudScope)
        defaults.set(["work"], forKey: Pref.cloudCategories)
        await sync(upload, [work, personal])
        XCTAssertEqual(api.calls.last, "delete \(personal.id)")
        XCTAssertEqual(upload.syncedCount, 1)

        // The server remembers the deletion, which is later than the meeting's files.
        let deletedAt = clock
        clock += 60
        defaults.set(CloudScope.all, forKey: Pref.cloudScope)
        api.answers = [CloudError.refused(status: 409, code: "deleted", updatedAt: CloudTime.iso(deletedAt))]
        await sync(upload, [work, personal])
        XCTAssertEqual(api.puts.last?.id, personal.id)
        XCTAssertGreaterThan(try XCTUnwrap(api.puts.last?.meeting.updatedAt), CloudTime.iso(deletedAt))
        XCTAssertEqual(upload.syncedCount, 2)
    }

    func testAMeetingDeletedOnAnotherDeviceIsNotBroughtBack() async throws {
        let upload = make()
        let m = try meeting()
        api.answers = [CloudError.refused(status: 409, code: "deleted", updatedAt: CloudTime.iso(clock + 5))]
        await sync(upload, [m])
        await sync(upload, [m])
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("put") }.count, 1)
        XCTAssertEqual(upload.syncedCount, 0)
        XCTAssertEqual(try pending(), [])
    }

    // MARK: Answers

    func testAServerErrorWaitsLongerEachTime() async throws {
        let upload = make()
        let m = try meeting()
        api.answers = [CloudError.refused(status: 500, code: "internal_error"), CloudError.refused(status: 500, code: "internal_error")]
        await sync(upload, [m])
        XCTAssertEqual(try pending().first?.notBefore.timeIntervalSince(clock), 60)
        await upload.drain()
        XCTAssertEqual(api.calls.count, 1, "not before its time")
        clock += 61
        await upload.drain()
        XCTAssertEqual(try pending().first?.notBefore.timeIntervalSince(clock), 120)
        clock += 121
        await upload.drain()
        XCTAssertEqual(upload.syncedCount, 1)
        XCTAssertEqual(CloudUpload.backoff(50), 3600)
    }

    func testWithoutAConnectionTheWholeQueueWaits() async throws {
        let upload = make()
        let a = try meeting(), b = try meeting()
        api.answers = [CloudError.unreachable]
        await sync(upload, [a, b])
        XCTAssertEqual(api.calls.count, 1)
        XCTAssertTrue(upload.waiting)
        XCTAssertEqual(upload.progress?.total, 2)
        clock += 61
        await upload.drain()
        XCTAssertEqual(upload.syncedCount, 2)
        XCTAssertFalse(upload.waiting)
        XCTAssertNil(upload.progress)
    }

    func testARefusedMeetingIsNotSentAgainUntilItChanges() async throws {
        let upload = make()
        let m = try meeting()
        api.answers = [CloudError.refused(status: 413, code: "payload_too_large")]
        await sync(upload, [m])
        clock += 86_400
        await sync(upload, [m])
        XCTAssertEqual(api.calls.count, 1)
        XCTAssertEqual(upload.failedCount, 1)
        try write("Shorter", to: m)
        await sync(upload, [m])
        XCTAssertEqual(upload.failedCount, 0)
        XCTAssertEqual(upload.syncedCount, 1)
    }

    func testAFullAccountTriesLater() async throws {
        let upload = make()
        let m = try meeting()
        api.answers = [CloudError.refused(status: 413, code: "quota_exceeded")]
        await sync(upload, [m])
        XCTAssertTrue(upload.accountFull)
        XCTAssertEqual(upload.failedCount, 0)
        clock += 6 * 3600 + 1
        await upload.drain()
        XCTAssertFalse(upload.accountFull)
        XCTAssertEqual(upload.syncedCount, 1)
    }

    func testANewerVersionOnTheServerIsLeftThere() async throws {
        let upload = make()
        let m = try meeting()
        let newer = clock + 500
        api.answers = [CloudError.refused(status: 409, code: "stale", updatedAt: CloudTime.iso(newer))]
        await sync(upload, [m])
        XCTAssertEqual(try pending(), [])
        // An edit here after that has to be newer than what the server has.
        clock += 10
        try write("Edited", to: m)
        await sync(upload, [m])
        XCTAssertGreaterThan(try XCTUnwrap(api.puts.last?.meeting.updatedAt), CloudTime.iso(newer))
    }

    // MARK: Sessions

    func testAnEndedSessionStopsAndTheSamePersonCarriesOn() async throws {
        let upload = make()
        let a = try meeting(), b = try meeting()
        await sync(upload, [a])
        api.answers = [CloudError.refused(status: 401, code: "unauthorized")]
        await sync(upload, [a, b])
        XCTAssertNil(account.user)
        XCTAssertEqual(account.notice, .sessionEnded)
        let calls = api.calls.count
        upload.deleted(a.id)
        await sync(upload, [a, b])
        XCTAssertEqual(api.calls.count, calls)

        await signIn()
        await upload.drain()
        XCTAssertEqual(api.calls.filter { $0 != "people" }, ["delete \(a.id)", "put \(b.id)"])
    }

    func testSigningOutStopsEverything() async throws {
        let upload = make()
        let a = try meeting(), b = try meeting()
        await sync(upload, [a])
        await account.signOut()
        api.calls = []
        XCTAssertFalse(defaults.bool(forKey: Pref.cloudSync))
        await sync(upload, [a, b])
        upload.touch([a.id])
        XCTAssertEqual(api.calls, [])

        // Somebody else on the same device starts from nothing, with sync off.
        api.userID = "u2"
        defaults.set(true, forKey: Pref.cloudSync)
        await signIn()
        XCTAssertFalse(defaults.bool(forKey: Pref.cloudSync))
        XCTAssertEqual(upload.syncedCount, 0)
        // Their own deletion goes to their own account.
        upload.deleted(a.id)
        await upload.drain()
        XCTAssertEqual(api.calls, ["delete \(a.id)"])
        XCTAssertEqual(api.deleteTokens, ["ata_dt_u2"])
    }

    func testSigningOutSendsTheQueuedDeletionsFirst() async throws {
        let upload = make()
        let m = try meeting()
        await sync(upload, [m])
        upload.deleted(m.id)
        api.calls = []
        await account.signOut()
        XCTAssertEqual(api.calls, ["delete \(m.id)", "logout ata_dt_u1"])
        XCTAssertEqual(try pending(), [])
    }

    func testSigningOutWaitsForTheDeletionsOnlySoLong() async throws {
        let upload = make(signOutLimit: 0.3)
        let m = try meeting()
        await sync(upload, [m])
        upload.deleted(m.id)
        // Only the deletion hangs; the logout after it answers at once.
        api.during = { [api] in
            api?.during = nil
            try? await Task.sleep(for: .seconds(30))
            if Task.isCancelled { api?.answers = [CancellationError()] }
        }
        let started = Date()
        await account.signOut()
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        XCTAssertNil(account.user)
        XCTAssertEqual(try pending().map(\.id), [m.id], "kept for the next sign-in")
    }

    func testAnAccountsDeletionsWaitForItAndGoNowhereElse() async throws {
        let upload = make()
        let m = try meeting()
        await sync(upload, [m])
        upload.deleted(m.id)
        // Offline while signing out: the deletion can't go now.
        api.answers = [CloudError.unreachable]
        await account.signOut()
        api.calls = []

        api.userID = "u2"
        await signIn()
        defaults.set(true, forKey: Pref.cloudSync)
        await upload.drain()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("delete") }, [], "never to another account")
        await account.signOut()

        api.userID = "u1"
        await signIn()
        await upload.drain()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("delete") }, ["delete \(m.id)"])
        XCTAssertEqual(api.deleteTokens, ["ata_dt_u1"])

        // And a queue that went through all of that still reads after a quit.
        XCTAssertNoThrow(try JSONDecoder().decode(CloudQueueFile.self, from: Data(contentsOf: queueFile)))
    }

    func testAQueueFromBeforeParkingStillReads() throws {
        let old = #"{"user":"u1","choice":"","askedAt":0,"uploaded":{},"signatures":{},"pending":[],"failed":[],"withdrawn":[]}"#
        let decoded = try JSONDecoder().decode(CloudQueueFile.self, from: Data(old.utf8))
        XCTAssertNil(decoded.parked)
    }

    func testTheQueueSurvivesAQuitAndAResetRemovesIt() async throws {
        let m = try meeting()
        let first = make()
        await first.libraryChanged([m])?.value
        XCTAssertEqual(try pending().map(\.id), [m.id])
        let text = try String(contentsOf: queueFile, encoding: .utf8)
        XCTAssertFalse(text.contains("Hello"))

        let second = make()
        await second.drain()
        XCTAssertEqual(api.puts.map(\.id), [m.id])
        second.reset()
        XCTAssertFalse(FileManager.default.fileExists(atPath: queueFile.path))
        XCTAssertEqual(second.syncedCount, 0)
    }

    // MARK: People

    func testPeopleAreNamesFromSyncedMeetingsOnly() throws {
        func voice(_ name: String?, _ meetings: [String], excluded: Bool = false) -> Voice {
            var v = Voice(id: UUID(), name: name, centroid: [0.1], observations: 1, meetingIDs: meetings,
                          sample: "x.m4a", firstSeen: clock, lastSeen: clock)
            v.excluded = excluded ? true : nil
            return v
        }
        let one = "2026-12-01 10.00.00 Zoom", two = "2026-12-02 11.30.00 Doctor"
        let list = CloudPeople.build(voices: [
            voice("Zé", [one]), voice("ana", [one, two]), voice("Private", [two]), voice(nil, [one]),
            voice("Left out", [one], excluded: true),
        ], synced: [one])
        XCTAssertEqual(list.people.map(\.name), ["ana", "Zé"])
        XCTAssertEqual(list.people.first, .init(name: "ana", meetings: 1, lastSeenLocal: "2026-12-01 10:00"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: CloudMeetingPayload.encode(list)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["schema_version", "people"])
        for person in try XCTUnwrap(body["people"] as? [[String: Any]]) {
            XCTAssertEqual(Set(person.keys), ["name", "meetings", "last_seen_local"])
        }
        let many = CloudPeople.build(voices: (0..<1_200).map { voice("\($0) " + String(repeating: "漢", count: 200), [one]) },
                                     synced: [one])
        XCTAssertLessThanOrEqual(many.people.count, CloudLimits.people)
        XCTAssertLessThanOrEqual(try CloudMeetingPayload.encode(many).count, CloudLimits.peopleBody)
    }

    // MARK: One meeting's own choice

    func testAnOldCopyDoesNotUndoTheChoice() throws {
        let m = try meeting()
        var chosen = m
        chosen.cloud = CloudTag(on: false, at: clock)
        Library.save(chosen)
        Library.save(m)
        XCTAssertEqual(Library.load(m.id)?.cloud?.on, false)
    }
}
