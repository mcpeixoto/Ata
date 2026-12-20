@testable import Ata
import XCTest

/// What an Ata account is sent about a meeting: its text, and nothing else.
final class CloudMeetingPayloadTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000.25)
    private let rita = UUID()
    private var made: [URL] = []

    override func setUp() {
        super.setUp()
        FilesTests.setUp()
    }

    override func tearDown() {
        made.forEach { try? FileManager.default.removeItem(at: $0) }
        made = []
        super.tearDown()
    }

    // MARK: Fixtures

    private func voice(_ id: UUID, _ name: String?, excluded: Bool = false) -> Voice {
        var v = Voice(id: id, name: name, centroid: [0.1, 0.2], observations: 1, meetingIDs: ["a"],
                      sample: "\(id.uuidString).wav", firstSeen: now, lastSeen: now)
        v.number = 1
        v.excluded = excluded ? true : nil
        return v
    }

    private func library(_ voices: [Voice]) throws -> VoiceLibrary {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ata-payload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        made.append(dir)
        for v in voices {
            try VoiceLibrary.encoder().encode(v).write(to: dir.appendingPathComponent("\(v.id.uuidString).json"))
        }
        return VoiceLibrary(directory: dir, persist: false)
    }

    private func meeting(_ id: String = "2026-12-01 10.00.00 Zoom") -> Meeting {
        var m = Meeting(id: id, startedAt: Date(timeIntervalSince1970: 1_780_000_000), endedAt: nil,
                        duration: 600, app: "Zoom", status: .done, error: nil)
        m.category = CategoryTag(value: "work", manual: true, at: now)
        m.bookmarks = [Bookmark(ms: 11_000, note: "check the budget")]
        return m
    }

    private func line(_ start: Int, _ speaker: String, _ text: String, end: Int? = nil) -> StoredTranscript.Line {
        .init(start: start, end: end ?? start + 2_000, text: text, speaker: speaker,
              words: [.init(start: start, end: start + 500, text: "timedword")])
    }

    private func stored(_ lines: [StoredTranscript.Line], coarse: Bool = false) -> StoredTranscript {
        StoredTranscript(segments: lines, coarse: coarse, summary: " We agreed. ", engine: "local", model: "m")
    }

    private var voices: MeetingVoices {
        MeetingVoices(speakers: [MeetingSpeaker(label: "S1", embedding: [0.1, 0.2], seconds: 4, voiceID: rita)],
                      turns: [SpeakerTurn(start: 10_000, end: 12_000, label: "S1")])
    }

    private func payload(_ m: Meeting? = nil, _ t: StoredTranscript? = nil, excluded: Bool = false,
                         notes: String = "Send the minutes.") throws -> CloudMeeting {
        CloudMeetingPayload.build(
            meeting: m ?? meeting(),
            stored: t ?? stored([line(0, "me", "Hello"), line(10_000, "S1", "The budget is approved")]),
            voices: voices, library: try library([voice(rita, "Rita", excluded: excluded)]),
            notes: notes, myName: "Alex", now: now)
    }

    private func json(_ c: CloudMeeting) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: CloudMeetingPayload.encode(c)) as? [String: Any])
    }

    // MARK: Text only

    func testThePayloadCarriesNoAudioAndNoFingerprints() throws {
        let m = meeting()
        let c = try payload(m)
        let text = String(decoding: try CloudMeetingPayload.encode(c), as: UTF8.self)
        for banned in ["embedding", "centroid", "voiceID", "voice_id", "words", "timedword", "waveform", "sample",
                       ".wav", ".m4a", ".mp3", rita.uuidString, m.dir.path, NSHomeDirectory()] {
            XCTAssertFalse(text.contains(banned), banned)
        }
        let body = try json(c)
        XCTAssertEqual(Set(body.keys), ["schema_version", "id", "title", "started_at", "started_local", "duration_s",
                                        "app", "category", "participants", "has_transcript", "summary", "notes",
                                        "moments", "transcript", "updated_at"])
        for line in try XCTUnwrap(body["transcript"] as? [[String: Any]]) {
            XCTAssertEqual(Set(line.keys), ["t", "speaker", "text"])
        }
        for moment in try XCTUnwrap(body["moments"] as? [[String: Any]]) {
            XCTAssertEqual(Set(moment.keys), ["t", "line", "note"])
        }
    }

    func testTheMeetingReadsAsTheServerExpects() throws {
        let c = try payload()
        XCTAssertEqual(c.schemaVersion, 1)
        XCTAssertEqual(c.id, "2026-12-01 10.00.00 Zoom")
        XCTAssertEqual(c.title, "Zoom")
        XCTAssertEqual(c.startedAt, "2026-05-28T20:26:40.000Z")
        XCTAssertNotNil(c.startedLocal.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$"#, options: .regularExpression))
        XCTAssertEqual(c.category, "work")
        XCTAssertEqual(c.participants, ["Alex", "Rita"])
        XCTAssertTrue(c.hasTranscript)
        XCTAssertEqual(c.summary, "We agreed.")
        XCTAssertEqual(c.notes, "Send the minutes.")
        XCTAssertEqual(c.transcript, [.init(t: "00:00", speaker: "Alex", text: "Hello"),
                                      .init(t: "00:10", speaker: "Rita", text: "The budget is approved")])
        XCTAssertEqual(c.moments, [.init(t: "00:11", line: "Rita: The budget is approved", note: "check the budget")])
        XCTAssertEqual(c.updatedAt, "2026-09-21T14:13:20.250Z")
    }

    func testAVoiceLeftOutOfTranscriptsIsNotSent() throws {
        let c = try payload(excluded: true)
        XCTAssertFalse(String(decoding: try CloudMeetingPayload.encode(c), as: UTF8.self).contains("budget is approved"))
        XCTAssertFalse(c.participants.contains("Rita"))
    }

    func testATranscriptWithoutLineTimesQuotesNothingForAMoment() throws {
        let c = try payload(nil, stored([line(0, "me", "All of it")], coarse: true))
        XCTAssertNil(c.moments.first?.line)
    }

    // MARK: Which meetings

    func testTheExampleAndUnfinishedMeetingsAreNotEligible() {
        XCTAssertTrue(CloudMeetingPayload.eligible(meeting()))
        var sample = meeting(); sample.isSample = true
        XCTAssertFalse(CloudMeetingPayload.eligible(sample))
        XCTAssertFalse(CloudMeetingPayload.eligible(meeting(SampleMeeting.folderID)))
        var placeholder = meeting(); placeholder.cloudPlaceholder = true
        XCTAssertFalse(CloudMeetingPayload.eligible(placeholder))
        for status in [Meeting.Status.recording, .pending, .transcribing, .failed] {
            var m = meeting(); m.status = status
            XCTAssertFalse(CloudMeetingPayload.eligible(m), status.rawValue)
        }
        XCTAssertFalse(CloudMeetingPayload.eligible(meeting(String(repeating: "a", count: 201))))
        XCTAssertFalse(CloudMeetingPayload.eligible(meeting("a\nb")))
    }

    func testAnAccentedFolderNameHasOneSpelling() {
        XCTAssertEqual(CloudMeetingPayload.sendableID("Reunia\u{303}o")?.unicodeScalars.count, 7)
    }

    func testWithoutStoredTranscriptNothingIsBuiltFromTheMarkdown() throws {
        let m = try Meeting.new(app: "Zoom")
        made.append(m.dir)
        var done = m
        done.status = .done
        Library.save(done)
        try "# Zoom\n\n**[00:00] Rita:** Secret".write(to: m.transcriptURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(CloudMeetingPayload.build(done), .nothing)

        try stored([line(0, "me", "Hello")]).save(to: m.storedTranscriptURL)
        try MeetingNotes.save("Mine", for: m)
        guard case .ready(let c) = CloudMeetingPayload.build(done, myName: "Alex") else { return XCTFail() }
        XCTAssertEqual(c.transcript.map(\.text), ["Hello"])
        XCTAssertEqual(c.notes, "Mine")

        // Which voices were left out is in this file. Unreadable, nothing is sent.
        try "{".write(to: m.speakersURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(CloudMeetingPayload.build(done), .nothing)
    }

    // MARK: Fingerprint

    func testTheFingerprintFollowsTheTextAndNotTheTime() throws {
        let a = try payload()
        var later = a
        later.updatedAt = "2027-01-01T00:00:00.000Z"
        XCTAssertEqual(CloudMeetingPayload.fingerprint(a), CloudMeetingPayload.fingerprint(later))
        XCTAssertNotEqual(CloudMeetingPayload.fingerprint(a), CloudMeetingPayload.fingerprint(try payload(notes: "Other")))
    }

    // MARK: Limits

    func testALongMonologueIsSplitAndKeepsEveryWord() throws {
        let words = (0..<12_000).map { "w\($0)" }.joined(separator: " ")
        let c = try payload(nil, stored([line(0, "me", words, end: 3_600_000)]))
        XCTAssertGreaterThan(c.transcript.count, 1)
        XCTAssertTrue(c.transcript.allSatisfy { $0.text.utf16.count <= CloudLimits.lineText && $0.speaker == "Alex" })
        XCTAssertEqual(c.transcript.map(\.text).joined(separator: " "), words)
        XCTAssertEqual(c.transcript.first?.t, "00:00")
        XCTAssertEqual(c.transcript.map(\.t), c.transcript.map(\.t).sorted())
        XCTAssertNotEqual(c.transcript.last?.t, "00:00")
    }

    func testATextWithoutSpacesIsSplitBetweenCharacters() throws {
        let text = String(repeating: "👩‍👩‍👧", count: 5_000)
        let c = try payload(nil, stored([line(0, "me", text)]))
        XCTAssertEqual(c.transcript.map(\.text).joined(), text)
        XCTAssertTrue(c.transcript.allSatisfy { $0.text.utf16.count <= CloudLimits.lineText })
    }

    func testEveryFieldIsCutToWhatTheServerTakes() throws {
        var m = meeting()
        m.app = String(repeating: "é", count: 400)
        m.bookmarks = (0..<700).map { Bookmark(ms: $0 * 1_000, note: "\0" + String(repeating: "n", count: 30_000)) }
        var t = stored((0..<30_000).map { line($0 * 3_000, $0 % 2 == 0 ? "me" : "S\($0 % 400)", "word \"quoted\" \\ \t \($0)") })
        t.summary = String(repeating: "s", count: 70_000)
        let c = try payload(m, t, notes: String(repeating: "ç", count: 250_000))
        XCTAssertEqual(c.title.utf16.count, CloudLimits.title)
        XCTAssertEqual(c.app?.utf16.count, CloudLimits.app)
        XCTAssertEqual(c.summary.utf16.count, CloudLimits.summary)
        XCTAssertLessThanOrEqual(c.notes.utf16.count, CloudLimits.notes)
        XCTAssertEqual(c.participants.count, CloudLimits.participants)
        XCTAssertLessThanOrEqual(c.moments.count, CloudLimits.moments)
        XCTAssertLessThanOrEqual(c.transcript.count, CloudLimits.lines)
        XCTAssertFalse(c.transcript.isEmpty)
        XCTAssertFalse(c.moments.contains { $0.note?.contains("\0") == true })
        let body = try CloudMeetingPayload.encode(c)
        XCTAssertLessThanOrEqual(body.count, CloudLimits.body)
        XCTAssertGreaterThan(body.count, CloudLimits.body - 1_000, "no more is cut than has to be")
        XCTAssertLessThanOrEqual(try CloudMeetingPayload.encode(c.transcript).count, CloudLimits.transcriptBytes)
    }

    func testATranscriptIsCutAtExactlyTheBytesTheServerCounts() throws {
        let t = stored((0..<19_000).map { line($0 * 3_000, $0 % 2 == 0 ? "me" : "S1", String(repeating: "\"ã\n", count: 20)) })
        let c = try payload(nil, t, notes: "")
        let size = try CloudMeetingPayload.encode(c.transcript).count
        XCTAssertLessThanOrEqual(size, CloudLimits.transcriptBytes)
        XCTAssertGreaterThan(size, CloudLimits.transcriptBytes - 500)
    }

    func testOddNumbersDoNotStopTheMeeting() throws {
        var m = meeting()
        m.duration = .nan
        m.bookmarks = [Bookmark(ms: -5)]
        let c = try payload(m)
        XCTAssertNil(c.duration)
        XCTAssertEqual(c.moments.first?.t, "00:00")
    }

    /// The Worker's own limits, when this checkout has the Worker.
    func testTheLimitsAreTheServers() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("server/cloud/src/schema/cloud-meeting.ts")
        guard let source = try? String(contentsOf: url, encoding: .utf8) else { throw XCTSkip("no server/cloud here") }
        let limits = [
            "bodyBytes": CloudLimits.body, "peopleBytes": CloudLimits.peopleBody, "id": CloudLimits.id,
            "title": CloudLimits.title, "app": CloudLimits.app, "participants": CloudLimits.participants,
            "name": CloudLimits.name, "summary": CloudLimits.summary, "notes": CloudLimits.notes,
            "moments": CloudLimits.moments, "momentLine": CloudLimits.momentLine, "momentNote": CloudLimits.momentNote,
            "transcriptLines": CloudLimits.lines, "transcriptText": CloudLimits.lineText,
            "transcriptBytes": CloudLimits.transcriptBytes, "people": CloudLimits.people,
        ]
        let digits = source.replacingOccurrences(of: "_", with: "")
        for (name, value) in limits { XCTAssertTrue(digits.contains("  \(name): \(value),"), name) }
    }
}
