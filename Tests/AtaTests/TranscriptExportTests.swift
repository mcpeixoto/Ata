@testable import Ata
import XCTest

final class TranscriptExportTests: XCTestCase {
    private func cue(_ start: Int, _ end: Int, _ speaker: String = "Rita", _ text: String = "Olá") -> TranscriptExport.Cue {
        .init(startMs: start, endMs: end, speaker: speaker, text: text)
    }

    func testSrtTimeFormatsHoursAndMilliseconds() {
        XCTAssertEqual(TranscriptExport.srtTime(3_723_456), "01:02:03,456")
        XCTAssertEqual(TranscriptExport.srtTime(0), "00:00:00,000")
    }

    func testSrtNumbersFromOneAndSeparatesWithABlankLine() {
        XCTAssertEqual(TranscriptExport.srt([cue(10_000, 12_000), cue(12_500, 14_000, "Alex", "Bom dia")]), """
        1
        00:00:10,000 --> 00:00:12,000
        Rita: Olá

        2
        00:00:12,500 --> 00:00:14,000
        Alex: Bom dia


        """)
    }

    func testSrtStartsEachCueWithTheSpeaker() {
        let lines = TranscriptExport.srt([cue(0, 1_000, "Rita", " one\n\ntwo "), cue(1_000, 2_000, "Alex")])
            .components(separatedBy: "\n")
        XCTAssertEqual(lines[2], "Rita: one two", "a blank line inside a cue would end it")
        XCTAssertTrue(lines[6].hasPrefix("Alex: "))
    }

    func testSrtClampsAnOverlapAndAZeroLengthCue() {
        let overlap = TranscriptExport.srt([cue(1_000, 5_000), cue(3_000, 4_000)])
        XCTAssertTrue(overlap.contains("00:00:01,000 --> 00:00:03,000"), overlap)
        let empty = TranscriptExport.srt([cue(1_000, 1_000), cue(10_000, 9_000)])
        XCTAssertTrue(empty.contains("00:00:01,000 --> 00:00:03,000"), empty)
        XCTAssertTrue(empty.contains("00:00:10,000 --> 00:00:12,000"), empty)
        // Both starting at once: neither is cut to nothing.
        let together = TranscriptExport.srt([cue(1_000, 4_000), cue(1_000, 2_000), cue(3_000, 5_000)])
        XCTAssertTrue(together.contains("1\n00:00:01,000 --> 00:00:03,000"), together)
        XCTAssertTrue(together.contains("2\n00:00:01,000 --> 00:00:02,000"), together)
    }

    func testTxtHasTheTitleAndOneLinePerBlock() {
        XCTAssertEqual(TranscriptExport.txt(title: "Budget review", cues: [cue(10_000, 12_000), cue(3_600_000, 3_601_000, "Alex")]),
                       "Budget review\n\n[00:10] Rita: Olá\n[1:00:00] Alex: Olá\n")
    }

    func testEmptyCuesGiveAnEmptySrt() {
        XCTAssertEqual(TranscriptExport.srt([]), "")
    }

    /// PDF and Word are Pro. Text and subtitles are free.
    func testTextExportIsNotProGated() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/Ata/MeetingModel.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "func exportText()"))
        let end = try XCTUnwrap(source.range(of: "func exportPDF()"))
        let body = source[start.lowerBound..<end.lowerBound]
        XCTAssertTrue(body.contains("func exportSubtitles()"))
        XCTAssertTrue(body.contains("func saveText("))
        XCTAssertFalse(body.contains("ProGate"))
    }
}
