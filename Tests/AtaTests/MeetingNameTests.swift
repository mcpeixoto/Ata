@testable import Ata
import XCTest

/// A meeting's own name: typed, or written from its summary.
final class MeetingNameTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func meeting(app: String? = "Zoom", name: NameTag? = nil) -> Meeting {
        var m = Meeting(id: "2027-01-15 08.00.00 \(UUID().uuidString)", startedAt: start, endedAt: nil,
                        duration: 1_800, app: app, status: .done, error: nil)
        m.name = name
        return m
    }

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ata-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("ATA_MEETINGS_DIR", root.appendingPathComponent("meetings").path, 1)
        setenv("ATA_SUPPORT_DIR", root.appendingPathComponent("support").path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("ATA_MEETINGS_DIR")
        unsetenv("ATA_SUPPORT_DIR")
        try FileManager.default.removeItem(at: root)
    }

    func testAnOwnNameWinsAndTheAppMovesToTheLineBelow() {
        let plain = meeting()
        XCTAssertEqual(plain.title, "Zoom")
        XCTAssertFalse(plain.subtitle.contains("Zoom"), "the title already says it")

        let named = meeting(name: NameTag(text: "Kitchen quote", manual: false, at: start))
        XCTAssertEqual(named.title, "Kitchen quote")
        XCTAssertTrue(named.subtitle.hasPrefix("Zoom · "))
        XCTAssertTrue(named.matches("zoom"), "searching by app still finds it")
        XCTAssertTrue(named.matches("kitchen"))
    }

    func testANameTakenAwayGoesBackToTheAppAndIsNotWrittenAgain() {
        let m = meeting(name: NameTag(text: "", manual: true, at: start))
        XCTAssertEqual(m.title, "Zoom")
        XCTAssertFalse(m.wantsWrittenName)
    }

    func testOnlyAMeetingWithNothingBetterGetsAWrittenName() throws {
        XCTAssertTrue(meeting().wantsWrittenName)
        var sample = meeting()
        sample.isSample = true
        XCTAssertFalse(sample.wantsWrittenName)
        var fromCalendar = meeting()
        fromCalendar.event = try XCTUnwrap(MeetingEvent(title: "Weekly sync", startsAt: start,
                                                        endsAt: start.addingTimeInterval(1_800)))
        XCTAssertFalse(fromCalendar.wantsWrittenName)
        XCTAssertEqual(fromCalendar.title, "Weekly sync")
    }

    func testAMeetingFromBeforeNamesStillReads() throws {
        let json = Data(#"{"id":"a","startedAt":0,"status":"done","app":"Teams"}"#.utf8)
        let m = try JSONDecoder().decode(Meeting.self, from: json)
        XCTAssertNil(m.name)
        XCTAssertEqual(m.title, "Teams")
    }

    func testWhatIsTypedBecomesOneTidyLine() {
        XCTAssertEqual(MeetingNaming.typed("  Q1 \n budget  "), "Q1 budget")
        XCTAssertEqual(MeetingNaming.typed(" \n "), "")
        XCTAssertEqual(MeetingNaming.typed(String(repeating: "a", count: 300)).count, MeetingNaming.maxLength)
    }

    /// The replies are ones Apple's model really gave.
    func testAModelReplyIsCutDownToATitle() {
        XCTAssertEqual(MeetingNaming.written(fromReply: "Title: Kitchen Renovation and Plumber's Quote"),
                       "Kitchen Renovation and Plumber's Quote")
        XCTAssertEqual(MeetingNaming.written(fromReply: "**Jantar no sábado**\n\n- Jantar no sábado às 20h"),
                       "Jantar no sábado")
        XCTAssertEqual(MeetingNaming.written(fromReply: "Título: Orçamento 2027."), "Orçamento 2027")
        XCTAssertEqual(MeetingNaming.written(fromReply: "Subject: Launch Date Confirmation"), "Launch Date Confirmation")
        XCTAssertEqual(MeetingNaming.written(fromReply: "Assunto: Atrasos na entrega"), "Atrasos na entrega")
        XCTAssertNil(MeetingNaming.written(fromReply: ""))
        XCTAssertNil(MeetingNaming.written(fromReply: "Onboarding copy finished, QA gets two days with build. Rita finishes copy."),
                     "a sentence is not a title")
    }

    func testTheOverviewIsReadWithoutItsLabel() {
        let summary = SummaryNotes.markdown(overview: "They talked about the budget.", points: ["Cut 10%."], skippedPart: false)
        XCTAssertEqual(MeetingNaming.overview(of: summary), "They talked about the budget.")
        let pointsOnly = SummaryNotes.markdown(overview: "", points: ["Cut 10%."], skippedPart: false)
        XCTAssertNil(MeetingNaming.overview(of: pointsOnly))
    }

    func testRenamingSurvivesACopyHeldSinceBefore() throws {
        let before = meeting()
        XCTAssertTrue(Library.save(before))

        XCTAssertEqual(MeetingNaming.rename(before.id, to: "Kitchen quote", now: start)?.title, "Kitchen quote")
        Library.save(before) // a transcript finishing with the meeting as it was
        XCTAssertEqual(Library.load(before.id)?.title, "Kitchen quote")
    }

    func testAWrittenNameNeverReplacesTheUsers() throws {
        let m = meeting()
        XCTAssertTrue(Library.save(m))

        let written = NameTag(text: "Written", manual: false, at: start.addingTimeInterval(60))
        XCTAssertNotNil(MeetingNaming.rename(m.id, to: "Mine", now: start))
        XCTAssertFalse(MeetingNaming.adopt(written, for: m.id))
        XCTAssertEqual(Library.load(m.id)?.title, "Mine")

        XCTAssertNotNil(MeetingNaming.rename(m.id, to: "", now: start.addingTimeInterval(1)))
        XCTAssertFalse(MeetingNaming.adopt(written, for: m.id), "taking the name away is a choice too")
        XCTAssertEqual(Library.load(m.id)?.title, "Zoom")
    }

    /// On one line an iPhone cut "Launch date and onboarding copy" short, in the one
    /// place that has room to show a name whole.
    func testTheMeetingWindowGivesANameTwoLines() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/Ata/MeetingView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("Text(meeting.title).ataLargeTitle().lineLimit(2)"))
    }

    /// Apple's own model, asked for real. Opt-in: a CI machine has none.
    func testARealSummaryGetsAUsableName() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ATA_AUDIO_TESTS"] == "1" && AppleModel.isAvailable,
                          "needs Apple Intelligence; run with ATA_AUDIO_TESTS=1")
        for overview in ["The team agreed to launch on Friday, once the onboarding copy is finished and QA has had two days with it.",
                         "Maya and Tom talked about the kitchen renovation and the plumber's quote.",
                         "Tratou-se dos atrasos na entrega e do novo calendário da loja online."] {
            let summary = SummaryNotes.markdown(overview: overview, points: ["One point."], skippedPart: false)
            let written = await MeetingNaming.tag(for: meeting(), summary: summary)
            let tag = try XCTUnwrap(written, overview)
            print("NAMED:", tag.text)
            XCTAssertFalse(tag.manual)
            XCTAssertFalse(tag.text.contains(":"), "a label was left in: \(tag.text)")
            XCTAssertLessThanOrEqual(tag.text.count, 60)
        }
    }
}
