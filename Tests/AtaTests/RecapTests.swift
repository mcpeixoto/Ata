import XCTest
@testable import Ata

/// "Send recap": what leaves is the summary's own words, and the signature only when it is on.
final class RecapTests: XCTestCase {
    func testARecapCarriesTheOverviewAndTheKeyPoints() {
        let summary = SummaryNotes.markdown(overview: "Launch moves to Friday.", points: ["QA needs two days", "Rita finishes the copy"],
                                            skippedPart: false)
        XCTAssertEqual(Recap.body(summary: summary, title: "Weekly"),
                       "Weekly\n\nLaunch moves to Friday.\n\nKey points:\n- QA needs two days\n- Rita finishes the copy")
    }

    func testASummaryWithNothingToSendGivesNoRecap() {
        XCTAssertEqual(Recap.body(summary: "", title: "Weekly"), "")
        XCTAssertEqual(Recap.body(summary: "Free text with no headings.", title: "Weekly"), "")
    }

    func testTheSignatureIsOnlyThereWhenItIsOn() {
        XCTAssertEqual(Recap.message("Hello\n", signed: false), "Hello")
        let signed = Recap.message("Hello\n", signed: true)
        XCTAssertTrue(signed.hasPrefix("Hello\n\n"), signed)
        XCTAssertTrue(signed.hasSuffix("https://ata.peixotolabs.com/app/?c=recap"), signed)
    }
}
