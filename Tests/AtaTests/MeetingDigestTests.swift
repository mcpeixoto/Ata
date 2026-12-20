@testable import Ata
import XCTest

/// What "Ask Claude" and "Copy for ChatGPT" hand over, and the text they share
/// with `Ata --mcp`.
final class MeetingDigestTests: XCTestCase {
    private func digest(rows: Int = 2) -> MeetingDigest {
        MeetingDigest(
            title: "Budget review", stamp: "2026-03-02 10:00", durationMinutes: 10,
            participants: ["Alex", "Rita"], summary: "We agreed on the budget.", notes: "Call the bank",
            moments: "## Moments you marked\n\n- [00:10]", transcriptHeading: true,
            rows: (0..<rows).map { .init(time: "00:\($0)", line: "[00:\($0)] Rita: São 20 & tal") })
    }

    private func question(_ url: URL) throws -> String {
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.queryItems?.count, 1)
        XCTAssertEqual(parts.queryItems?.first?.name, "q")
        return try XCTUnwrap(parts.queryItems?.first?.value)
    }

    func testHeaderMatchesTheAgentFormat() {
        XCTAssertEqual(digest().header(), """
        # Budget review

        2026-03-02 10:00
        Duration: 10 min
        Participants: Alex, Rita

        ## Summary

        We agreed on the budget.

        ## Notes

        Call the bank

        ## Moments you marked

        - [00:10]

        ## Transcript
        """)
        XCTAssertTrue(digest(rows: 1).text().hasSuffix("## Transcript\n[00:0] Rita: São 20 & tal"))
        XCTAssertEqual(MeetingDigest(title: "T", stamp: "S").text(), "# T\n\nS")
        XCTAssertEqual(MeetingDigest.minutes(5), 1)
    }

    func testTheStampFollowsTheZoneItIsGivenAndTheMacs() {
        let noonUTC = Date(timeIntervalSince1970: 1_748_779_200) // 2025-06-01 12:00 UTC
        XCTAssertEqual(MeetingDigest.stamp(noonUTC, timeZone: TimeZone(identifier: "UTC")), "2025-06-01 12:00")
        XCTAssertEqual(MeetingDigest.stamp(noonUTC, timeZone: TimeZone(identifier: "Asia/Tokyo")), "2025-06-01 21:00")
        let saved = ProcessInfo.processInfo.environment["TZ"]
        defer {
            if let saved { setenv("TZ", saved, 1) } else { unsetenv("TZ") }
            NSTimeZone.resetSystemTimeZone()
        }
        setenv("TZ", "America/New_York", 1)
        XCTAssertEqual(MeetingDigest.stamp(noonUTC), "2025-06-01 08:00")
    }

        func testConnectedPromptCarriesOnlyTheID() throws {
        let prompt = MeetingPrompt.claude(digest: digest(), meetingID: "2026-03-02 10.00 Zoom", connected: true)
        XCTAssertNil(prompt.clipboard)
        let text = try question(prompt.url)
        XCTAssertTrue(text.contains("id 2026-03-02 10.00 Zoom (get_meeting)"), text)
        for secret in ["Budget", "Rita", "bank", "agreed"] { XCTAssertFalse(text.contains(secret), secret) }
    }

    func testAShortMeetingGoesWholeIntoTheURL() throws {
        let prompt = MeetingPrompt.claude(digest: digest(), meetingID: "m", connected: false)
        XCTAssertNil(prompt.clipboard)
        XCTAssertEqual(try question(prompt.url), MeetingPrompt.ask() + "\n\n" + digest().text())
    }

    func testALongMeetingPutsTheFullTextOnTheClipboardAndStaysUnderTheLimit() throws {
        let long = digest(rows: 2_000)
        let prompt = MeetingPrompt.claude(digest: long, meetingID: "m", connected: false)
        XCTAssertEqual(prompt.clipboard, long.text())
        XCTAssertLessThanOrEqual(prompt.url.absoluteString.count, MeetingPrompt.linkLimit)
        let text = try question(prompt.url)
        XCTAssertTrue(text.hasSuffix("- [00:10]"), "the whole header fits, without an empty transcript")
        XCTAssertFalse(text.contains("São 20"))

        // Notes longer than the link: cut inside them, on a whole character.
        var wordy = digest()
        wordy.notes = String(repeating: "reunião 👩‍💻 ", count: 5_000)
        let cut = MeetingPrompt.claude(digest: wordy, meetingID: "m", connected: false)
        XCTAssertEqual(cut.clipboard, wordy.text())
        XCTAssertLessThanOrEqual(cut.url.absoluteString.count, MeetingPrompt.linkLimit)
        XCTAssertGreaterThan(cut.url.absoluteString.count, MeetingPrompt.linkLimit - 100)
        let body = try question(cut.url).dropFirst((MeetingPrompt.ask() + "\n\n").count)
        XCTAssertTrue(wordy.text().hasPrefix(body))
    }

    func testTheURLIsPercentEncoded() throws {
        let url = MeetingPrompt.claude(digest: digest(), meetingID: "m", connected: false).url.absoluteString
        XCTAssertTrue(url.hasPrefix("claude://claude.ai/new?q="))
        let query = url.dropFirst("claude://claude.ai/new?q=".count)
        XCTAssertTrue(query.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "%") })
        XCTAssertTrue(query.contains("S%C3%A3o%2020%20%26%20tal"))
    }

    /// The one web address in reach of a meeting is the bare new-chat page.
    func testNoMeetingTextGoesIntoAWebAddress() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/Ata")
        XCTAssertFalse(try String(contentsOf: root.appending(path: "MeetingDigest.swift"), encoding: .utf8)
            .contains("https://"))
        let model = try String(contentsOf: root.appending(path: "MeetingModel.swift"), encoding: .utf8)
        XCTAssertEqual(model.components(separatedBy: "https://").count, 2)
        XCTAssertTrue(model.contains("URL(string: \"https://claude.ai/new\")!"))
    }
}
